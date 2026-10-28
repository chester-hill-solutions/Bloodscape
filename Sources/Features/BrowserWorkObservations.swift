import BaseKit
import EngineBridge
import Foundation

extension BrowserController {
    /// A person action: read only existing referenced tabs. It grants no agent access and sends nothing.
    public func checkWorkResult(_ item: WorkItem, expectedText: String = "") async {
        guard let canonical = workspace.workItems.first(where: { $0.id == item.id }) else { return }
        let model = workObservations
        let ticket = model.begin(work: canonical, expectedText: expectedText,
                                 validWorkIDs: Set(workspace.workItems.map(\.id)))
        guard canonical.hasSameClaim(as: item) else {
            model.finish(ticket, state: .workChanged, message: "The work changed. Review the current claim and check again.")
            return
        }
        guard expectedText.utf8.count <= WorkObservationModel.phraseByteLimit else {
            model.finish(ticket, state: .invalidCriterion, message: "Use an exact phrase of at most 1,024 UTF-8 bytes.")
            return
        }
        guard !canonical.isPrivate else {
            model.finish(ticket, state: .unavailable, message: "Private work is excluded from browser checks.")
            return
        }
        var pages: [WorkPageObservation] = []
        var fences: [SidebarItemID: WorkObservationPageFence] = [:]
        for id in canonical.tabIDs.prefix(WorkObservationModel.pageLimit) {
            guard model.isCurrent(ticket) else { return }
            guard !Task.isCancelled else {
                model.finish(ticket, state: .cancelled, message: "The check was cancelled. No current result was retained.")
                return
            }
            guard workspace.workItems.first(where: { $0.id == canonical.id })?.hasSameClaim(as: canonical) == true else {
                model.finish(ticket, state: .workChanged, message: "The work changed during this check. Check the current claim again.")
                return
            }
            guard let profile = observationProfile(for: id) else {
                pages.append(unavailableObservation(id, state: .unavailable)); continue
            }
            guard !profile.isIncognito || profile.isAgentProfile else {
                pages.append(unavailableObservation(id, state: .privatePage)); continue
            }
            guard let tab = tab(for: id), let fence = observationFence(for: id, tab: tab),
                  fence.url.utf8.count <= 8_192 else {
                pages.append(unavailableObservation(id, state: .unavailable)); continue
            }
            let report = await tab.requestPageText(maxBytes: WorkObservationModel.excerptByteLimit, timeout: .seconds(2))
            guard model.isCurrent(ticket) else { return }
            guard !Task.isCancelled else {
                model.finish(ticket, state: .cancelled, message: "The check was cancelled. No current result was retained.")
                return
            }
            guard workspace.workItems.first(where: { $0.id == canonical.id })?.hasSameClaim(as: canonical) == true else {
                model.finish(ticket, state: .workChanged, message: "The work changed during this check. Check the current claim again.")
                return
            }
            guard let currentProfile = observationProfile(for: id) else {
                pages.append(unavailableObservation(id, state: .unavailable)); continue
            }
            guard !currentProfile.isIncognito || currentProfile.isAgentProfile else {
                pages.append(unavailableObservation(id, state: .privatePage)); continue
            }
            guard let current = self.tab(for: id), observationFence(for: id, tab: current) == fence else {
                pages.append(unavailableObservation(id, state: .pageChanged)); continue
            }
            guard let report else {
                pages.append(unavailableObservation(id, state: .unavailable)); continue
            }
            let excerpt = WorkObservationModel.prefix(report.text, bytes: WorkObservationModel.excerptByteLimit)
            let truncated = report.isTruncated || report.text.utf8.count > WorkObservationModel.excerptByteLimit
            let match: WorkPageObservation.Match = expectedText.isEmpty ? .notRequested
                : excerpt.range(of: expectedText, options: .literal) != nil ? .found
                : truncated ? .unknown : .notFound
            pages.append(WorkPageObservation(id: id,
                title: WorkObservationModel.prefix(current.state.title.isEmpty ? "Referenced page" : current.state.title, bytes: 256),
                url: fence.url, capturedAt: model.now(), text: excerpt, isTruncated: truncated,
                state: .captured, match: match))
            fences[id] = fence
        }
        let captured = pages.contains { $0.state == .captured }
        model.finish(ticket, state: captured ? .captured : .unavailable, pages: pages, fences: fences,
            message: canonical.tabIDs.isEmpty ? "This result has no referenced tabs to check."
                : "A phrase match reports literal page text at check time. Review the page for the actual outcome.")
    }

    /// A passive projection; navigation can mark a capture historical, never current proof.
    public func workObservation(for item: WorkItem) -> WorkObservationPresentation? {
        guard let entry = workObservations.entry(for: item.id),
              let canonical = workspace.workItems.first(where: { $0.id == item.id }) else { return nil }
        var result = entry.report
        guard canonical.hasSameClaim(as: item), canonical.hasSameClaim(as: entry.ticket.work) else {
            result.state = .workChanged
            result.pages = []
            result.message = "The work changed. Earlier observations do not describe this revision. Check again."
            return result
        }
        guard !canonical.isPrivate else {
            result.state = .unavailable; result.pages = []
            result.message = "Private work is excluded from browser checks."
            return result
        }
        result.pages = result.pages.map { page in
            guard let profile = observationProfile(for: page.id) else {
                return unavailableObservation(page.id, state: .unavailable)
            }
            guard !profile.isIncognito || profile.isAgentProfile else {
                return unavailableObservation(page.id, state: .privatePage)
            }
            guard let fence = entry.fences[page.id] else { return page }
            guard let tab = tab(for: page.id), observationFence(for: page.id, tab: tab) == fence else {
                var historical = page; historical.state = .pageChanged
                return historical
            }
            return page
        }
        return result
    }

    private func observationProfile(for id: SidebarItemID) -> Profile? {
        guard let item = workspace.item(id), case .tab = item.content,
              let space = workspace.spaceContaining(item: id) else { return nil }
        return workspace.profile(space.profileID)
    }

    private func observationFence(for id: SidebarItemID, tab: any EngineTab) -> WorkObservationPageFence? {
        // Observe controller state even when the engine's URL wins: its document counter is not
        // itself an Observation property, while navigation delegates always update this live state.
        let livePage = live(id)
        guard let profile = observationProfile(for: id), tab.profileID == profile.id,
              let url = tab.state.url ?? livePage.url ?? item(id)?.url else { return nil }
        return WorkObservationPageFence(tab: ObjectIdentifier(tab), document: tab.documentVersion,
                                        profileID: profile.id, url: url.absoluteString)
    }

    private func unavailableObservation(_ id: SidebarItemID, state: WorkPageObservation.State) -> WorkPageObservation {
        WorkPageObservation(id: id, title: state == .privatePage ? "Private page" : "Referenced page",
            url: nil, capturedAt: nil, text: "", isTruncated: false, state: state, match: .unknown)
    }
}
