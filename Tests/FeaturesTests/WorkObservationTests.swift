import BaseKit
import EngineBridge
import Foundation
import Observation
import Testing

@testable import Features

@MainActor
@Suite("Browser result observations are bounded person-only snapshots")
struct WorkObservationTests {
    @MainActor private final class ChangeFlag { var value = false }
    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var tabs: [SidebarItem]
        var work: WorkItem
        var first: FakeEngineTab?
    }

    private func harness(text: String? = "Submitted: native result 🦀", tabCount: Int = 1,
                         privatePage: Bool = false, privateWork: Bool = false,
                         missingProfile: Bool = false, loadFirst: Bool = true) -> Harness {
        let profile = Profile(name: "Reading", isIncognito: privatePage)
        let tabs = (0..<tabCount).map { i in
            SidebarItem(content: .tab(.init(url: URL(string: "https://page.example/result/\(i)"))))
        }
        let space = Space(title: "Reading", profileID: profile.id, unpinned: tabs,
            content: tabs.first.map { [ContentPane(itemID: $0.id)] } ?? [])
        let window = Window(spaces: [space], activeSpaceID: space.id)
        let work = WorkItem(authorSessionID: "disconnected-author", title: "An agent claim", summary: "Submitted",
                            tabIDs: tabs.map(\.id), state: .readyForReview, isPrivate: privateWork)
        let engine = FakeEngine()
        let controller = BrowserController(engine: engine,
            workspace: Workspace(profiles: missingProfile ? [] : [profile], windows: [window], workItems: [work]),
            windowID: window.id)
        let first = loadFirst && !missingProfile ? tabs.first.flatMap { controller.ensureTab(for: $0.id) as? FakeEngineTab } : nil
        first?.pageText = text
        first?.state.title = "Result page"
        return Harness(controller: controller, engine: engine, tabs: tabs, work: work, first: first)
    }

    /// Simulate a policy boundary without inventing a live profile-edit API or bypassing private
    /// controller state. An existing runtime capture is reprojected against the same canonical work
    /// and references under a changed profile policy. Privacy must win before historical rendering.
    private func reprojectEarlierCapture(_ source: Harness, under workspace: Workspace) throws -> WorkObservationPresentation? {
        let entry = try #require(source.controller.workObservations.entry(for: source.work.id))
        let controller = BrowserController(engine: FakeEngine(), workspace: workspace, windowID: source.controller.windowID)
        let ticket = controller.workObservations.begin(work: source.work,
            expectedText: entry.report.expectedText, validWorkIDs: [source.work.id])
        controller.workObservations.finish(ticket, state: entry.report.state,
            pages: entry.report.pages, fences: entry.fences, message: entry.report.message)
        return controller.workObservation(for: source.work)
    }

    @Test("a literal page observation stays separate from the agent claim and all durable/agent data")
    func capturedEvidenceIsRuntimeOnlyAndPassive() async throws {
        let h = harness()
        let c = h.controller
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let before = try encoder.encode(c.workspace)
        let agentBefore = c.agentListWork(sessionID: h.work.authorSessionID)
        let pane = c.activePane?.id
        let focus = c.personTurns.composerFocusRequest
        c.omniboxText = "Unfinished address"
        await c.checkWorkResult(h.work, expectedText: "Submitted: native result 🦀")
        let report = try #require(c.workObservation(for: h.work))
        #expect(report.state == .captured && report.expectedText == "Submitted: native result 🦀")
        #expect(report.pages.first?.match == .found && report.pages.first?.capturedAt != nil)
        #expect(report.pages.first?.text == "Submitted: native result 🦀")
        #expect(report.pages.first?.url == "https://page.example/result/0")
        #expect(c.agentListWork(sessionID: h.work.authorSessionID) == agentBefore)
        #expect(try encoder.encode(c.workspace) == before)
        #expect(c.activePane?.id == pane && c.omniboxText == "Unfinished address")
        #expect(!c.personTurns.isPresented && !c.isCooperationPresented && !c.isWorkInboxPresented)
        #expect(c.personTurns.composerFocusRequest == focus && c.cooperation.sharedTabs.isEmpty)
    }

    @Test("a missing phrase in a partial capture is unknown rather than a negative result")
    func partialCaptureCannotDisprovePhrase() async throws {
        let h = harness(text: "A bounded prefix")
        h.first?.pageTextRead = { .init(text: "A bounded prefix", isTruncated: true) }
        await h.controller.checkWorkResult(h.work, expectedText: "Confirmation elsewhere")
        let page = try #require(h.controller.workObservation(for: h.work)?.pages.first)
        #expect(page.state == .captured && page.match == .unknown && page.isTruncated)
        h.first?.pageTextRead = { .init(text: "A complete page", isTruncated: false) }
        await h.controller.checkWorkResult(h.work, expectedText: "Confirmation elsewhere")
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.match == .notFound)
    }

    @Test("approval and marking done retain the exact captured observation")
    func reviewDoesNotChangeClaimEvidence() async throws {
        let h = harness()
        await h.controller.checkWorkResult(h.work, expectedText: "Submitted")
        let original = try #require(h.controller.workObservation(for: h.work))
        h.controller.reviewWork(h.work, decision: .approve, comment: "Reviewed")
        let approved = try #require(h.controller.workspace.workItems.first)
        #expect(h.controller.workObservation(for: approved) == original)
        h.controller.reviewWork(approved, decision: .markDone, comment: "")
        let done = try #require(h.controller.workspace.workItems.first)
        #expect(h.controller.workObservation(for: done) == original)
    }

    @Test("literal Unicode matching does not normalize or trim the person's exact phrase")
    func exactPhraseIsNotSilentlyChanged() async {
        let h = harness(text: "cafe\u{301} 🦀")
        await h.controller.checkWorkResult(h.work, expectedText: "café")
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.match == .notFound)
        await h.controller.checkWorkResult(h.work, expectedText: " cafe\u{301}")
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.match == .notFound)
        await h.controller.checkWorkResult(h.work, expectedText: "cafe\u{301} 🦀")
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.match == .found)
    }

    @Test("empty rendered content is a capture while a timeout is unavailable")
    func emptyPageAndMissingReportAreDifferent() async {
        let h = harness(text: "")
        await h.controller.checkWorkResult(h.work)
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.state == .captured)
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.match == .notRequested)
        h.first?.pageText = nil
        await h.controller.checkWorkResult(h.work, expectedText: "Done")
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.state == .unavailable)
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.match == .unknown)
    }

    @Test("forged or stale work never supplies alternative page references or captures")
    func canonicalClaimIsRequired() async throws {
        let h = harness()
        let forged = WorkItem(id: h.work.id, authorSessionID: h.work.authorSessionID,
            title: "Substituted claim", tabIDs: [.mint()], state: h.work.state)
        await h.controller.checkWorkResult(forged, expectedText: "Submitted")
        #expect(h.first?.requestedPageTextBudgets.isEmpty == true)
        #expect(h.controller.workObservation(for: h.work)?.state == .workChanged)
        h.controller.reviewWork(h.work, decision: .requestChanges, comment: "Revise the claim")
        _ = try h.controller.agentSubmitWork(sessionID: h.work.authorSessionID, id: h.work.id,
            title: "A new submission", summary: "Updated", tabIDs: [])
        await h.controller.checkWorkResult(h.work, expectedText: "Submitted")
        #expect(h.first?.requestedPageTextBudgets.isEmpty == true)
        #expect(h.controller.workObservation(for: h.work)?.state == .workChanged)
    }

    @Test("a claim revision during a delayed read discards its arriving page text")
    func changedWorkCannotInheritRead() async throws {
        let h = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        h.first?.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await h.controller.checkWorkResult(h.work, expectedText: "Person-only text") }
        while pending == nil { await Task.yield() }
        h.controller.reviewWork(h.work, decision: .requestChanges, comment: "Change this claim")
        _ = try h.controller.agentSubmitWork(sessionID: h.work.authorSessionID, id: h.work.id,
            title: "A new submission", summary: "Updated", tabIDs: [])
        pending?.resume(returning: .init(text: "Person-only text", isTruncated: false))
        await read.value
        let current = try #require(h.controller.workspace.workItems.first)
        let result = try #require(h.controller.workObservation(for: current))
        #expect(result.state == .workChanged && result.pages.isEmpty)
    }

    @Test("approval during a delayed check preserves the arriving observation")
    func approvalDuringReadKeepsEvidence() async throws {
        let h = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        h.first?.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await h.controller.checkWorkResult(h.work, expectedText: "Submitted") }
        while pending == nil { await Task.yield() }
        h.controller.reviewWork(h.work, decision: .approve, comment: "Reviewed")
        pending?.resume(returning: .init(text: "Submitted", isTruncated: false))
        await read.value
        let current = try #require(h.controller.workspace.workItems.first)
        let result = try #require(h.controller.workObservation(for: current))
        #expect(result.state == .captured && result.pages.first?.match == .found)
    }

    @Test("cancelled reads never retain returned page content")
    func cancellationDropsCapture() async {
        let h = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        h.first?.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await h.controller.checkWorkResult(h.work) }
        while pending == nil { await Task.yield() }
        read.cancel()
        pending?.resume(returning: .init(text: "Late content", isTruncated: false))
        await read.value
        #expect(h.controller.workObservation(for: h.work)?.state == .cancelled)
        #expect(h.controller.workObservation(for: h.work)?.pages.isEmpty == true)
    }

    @Test("an older overlapping check cannot overwrite a newer phrase and result")
    func newestCheckWins() async throws {
        let h = harness()
        var pending: [CheckedContinuation<EnginePageText?, Never>] = []
        h.first?.pageTextRead = { await withCheckedContinuation { pending.append($0) } }
        let first = Task { await h.controller.checkWorkResult(h.work, expectedText: "first") }
        while pending.count < 1 { await Task.yield() }
        let second = Task { await h.controller.checkWorkResult(h.work, expectedText: "second") }
        while pending.count < 2 { await Task.yield() }
        pending[1].resume(returning: .init(text: "second", isTruncated: false))
        await second.value
        pending[0].resume(returning: .init(text: "first", isTruncated: false))
        await first.value
        let report = try #require(h.controller.workObservation(for: h.work))
        #expect(report.expectedText == "second" && report.pages.first?.text == "second")
        #expect(report.pages.first?.match == .found)
    }

    @Test("same-URL document replacement during a read is unavailable, not a captured match")
    func documentIdentityFencesRead() async {
        let h = harness()
        h.first?.pageTextRead = {
            h.first?.documentVersion += 1
            return .init(text: "Submitted", isTruncated: false)
        }
        await h.controller.checkWorkResult(h.work, expectedText: "Submitted")
        let page = h.controller.workObservation(for: h.work)?.pages.first
        #expect(page?.state == .pageChanged && page?.text.isEmpty == true && page?.capturedAt == nil)
    }

    @Test("later document navigation leaves an explicitly historical capture")
    func captureBecomesHistorical() async throws {
        let h = harness()
        await h.controller.checkWorkResult(h.work, expectedText: "Submitted")
        h.first?.documentVersion += 1
        let page = try #require(h.controller.workObservation(for: h.work)?.pages.first)
        #expect(page.state == .pageChanged && page.capturedAt != nil && !page.text.isEmpty)
        #expect(page.match == .found)
    }

    @Test("archive and undo cannot rebind a pending read to a replacement tab with the same document counter")
    func replacedEngineCannotInheritRead() async throws {
        let h = harness()
        let original = try #require(h.first)
        let id = try #require(h.tabs.first?.id)
        h.controller.openTab(url: URL(string: "https://page.example/other"))
        var pending: CheckedContinuation<EnginePageText?, Never>?
        original.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await h.controller.checkWorkResult(h.work, expectedText: "Submitted") }
        while pending == nil { await Task.yield() }
        h.controller.perform(CommandID("cmd.archiveTab"), target: id)
        h.controller.perform(CommandID("cmd.undo"))
        let replacement = try #require(h.controller.ensureTab(for: id))
        #expect(replacement !== original && replacement.documentVersion == original.documentVersion)
        pending?.resume(returning: .init(text: "Submitted", isTruncated: false))
        await read.value
        let page = h.controller.workObservation(for: h.work)?.pages.first
        #expect(page?.state == .pageChanged && page?.capturedAt == nil && page?.text.isEmpty == true)
    }

    @Test("navigation delegates invalidate observation tracking even when engine URL stays identical")
    func observableNavigationRefreshesHistoricalLabel() async throws {
        let h = harness()
        await h.controller.checkWorkResult(h.work)
        let tab = try #require(h.first)
        let changed = ChangeFlag()
        withObservationTracking { _ = h.controller.workObservation(for: h.work) } onChange: {
            MainActor.assumeIsolated { changed.value = true }
        }
        tab.documentVersion += 1
        var loading = tab.state
        loading.isLoading = true
        h.controller.engineTab(tab, didUpdate: loading)
        #expect(changed.value)
        #expect(h.controller.workObservation(for: h.work)?.pages.first?.state == .pageChanged)
    }

    @Test("private work, private pages and unresolved profiles are never read")
    func privateAndUnresolvedPagesAreSkipped() async {
        let privateWork = harness(privateWork: true)
        await privateWork.controller.checkWorkResult(privateWork.work)
        #expect(privateWork.first?.requestedPageTextBudgets.isEmpty == true)
        let privatePage = harness(privatePage: true)
        await privatePage.controller.checkWorkResult(privatePage.work)
        #expect(privatePage.first?.requestedPageTextBudgets.isEmpty == true)
        #expect(privatePage.controller.workObservation(for: privatePage.work)?.pages.first?.state == .privatePage)
        let unresolved = harness(missingProfile: true)
        await unresolved.controller.checkWorkResult(unresolved.work)
        #expect(unresolved.engine.createdTabs.isEmpty)
        #expect(unresolved.controller.workObservation(for: unresolved.work)?.pages.first?.state == .unavailable)
    }

    @Test("private profile policy suppresses an earlier captured excerpt before historical rendering")
    func earlierCaptureIsHiddenUnderPrivatePolicy() async throws {
        let h = harness(text: "Earlier nonprivate page text")
        await h.controller.checkWorkResult(h.work, expectedText: "Earlier nonprivate")
        let original = try #require(h.controller.workObservation(for: h.work)?.pages.first)
        #expect(original.state == .captured && original.match == .found && !original.text.isEmpty)
        var policy = h.controller.workspace
        let profileID = try #require(policy.spaceContaining(item: original.id)?.profileID)
        let index = try #require(policy.profiles.firstIndex { $0.id == profileID })
        policy.profiles[index].isIncognito = true
        let projection = try reprojectEarlierCapture(h, under: policy)
        let result = try #require(projection?.pages.first)
        #expect(result.state == .privatePage && result.match == .unknown)
        #expect(result.text.isEmpty && result.url == nil && result.capturedAt == nil)
        #expect(result.title == "Private page")
    }

    @Test("an unresolved profile suppresses an earlier capture instead of exposing historical text")
    func earlierCaptureIsHiddenUnderUnresolvedPolicy() async throws {
        let h = harness(text: "Earlier page text that should be suppressed")
        await h.controller.checkWorkResult(h.work, expectedText: "Earlier page")
        let original = try #require(h.controller.workObservation(for: h.work)?.pages.first)
        #expect(original.state == .captured && original.match == .found && original.url != nil)
        var policy = h.controller.workspace
        let profileID = try #require(policy.spaceContaining(item: original.id)?.profileID)
        policy.profiles.removeAll { $0.id == profileID }
        let projection = try reprojectEarlierCapture(h, under: policy)
        let result = try #require(projection?.pages.first)
        #expect(result.state == .unavailable && result.match == .unknown)
        #expect(result.text.isEmpty && result.url == nil && result.capturedAt == nil)
        #expect(result.title == "Referenced page")
    }

    @Test("checking references never creates missing browsers and limits capture to five tabs")
    func referencesAreBoundedAndNeverOpened() async throws {
        let h = harness(tabCount: 7)
        let before = h.engine.createdTabs.count
        await h.controller.checkWorkResult(h.work)
        let report = try #require(h.controller.workObservation(for: h.work))
        #expect(report.pages.count == 5 && report.referencedPageCount == 7 && report.omittedPageCount == 2)
        #expect(report.pages.filter { $0.state == .captured }.count == 1)
        #expect(h.engine.createdTabs.count == before)
        #expect(h.first?.requestedPageTextBudgets == [8_192])
    }

    @Test("oversized engine reports and Unicode metadata are bounded again at the controller")
    func untrustedReportIsBounded() async throws {
        let h = harness()
        let oversized = String(repeating: "🦀", count: 2_049)
        h.first?.state.title = String(repeating: "🦀", count: 100)
        h.first?.pageTextRead = { .init(text: oversized, isTruncated: false) }
        await h.controller.checkWorkResult(h.work, expectedText: "outside")
        let page = try #require(h.controller.workObservation(for: h.work)?.pages.first)
        #expect(page.text.utf8.count == 8_192 && page.title.utf8.count == 256)
        #expect(page.isTruncated && page.match == .unknown)
        await h.controller.checkWorkResult(h.work, expectedText: String(repeating: "🦀", count: 257))
        let invalid = try #require(h.controller.workObservation(for: h.work))
        #expect(invalid.state == .invalidCriterion && invalid.expectedText.utf8.count <= 1_024)
        #expect(invalid.pages.isEmpty && h.first?.requestedPageTextBudgets.count == 1)
    }

    @Test("runtime cache evicts old checks, ignores evicted completions and prunes deleted work")
    func runtimeCacheIsBounded() {
        let model = WorkObservationModel()
        let work = (0..<21).map { WorkItem(authorSessionID: "agent", title: "Result \($0)") }
        let all = Set(work.map(\.id))
        var oldest: WorkObservationModel.Ticket?
        for item in work {
            let ticket = model.begin(work: item, expectedText: "", validWorkIDs: all)
            if oldest == nil { oldest = ticket }
        }
        #expect(model.retainedCount == 20)
        if let oldest {
            #expect(!model.isCurrent(oldest))
            model.finish(oldest, state: .captured, message: "Late evicted completion")
            #expect(model.entry(for: oldest.work.id) == nil)
        }
        _ = model.begin(work: work[20], expectedText: "", validWorkIDs: [work[20].id])
        #expect(model.retainedCount == 1)
    }
}
