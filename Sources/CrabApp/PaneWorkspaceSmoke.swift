#if DEBUG
import AppKit
import BaseKit
import Carbon.HIToolbox
import EngineBridge
import Features
import Foundation

/// Opt-in integration verification against synthetic pages in a disposable profile.
/// Exercises the real controller and rendered CEF views; it does not simulate a native drag.
@MainActor
enum PaneWorkspaceSmoke {
    private static var started = false
    private enum CursorQAMode: String { case click, type, corner }

    static func startIfRequested(controller: BrowserController, supportDirectory: URL) {
        let environment = ProcessInfo.processInfo.environment
        guard let rawURL = environment["CRAB_PANE_SMOKE_URL"], !started else { return }
        if let rawCursorMode = environment["CRAB_PANE_CURSOR_QA"] {
            guard environment["CRAB_PANE_NATIVE_QA"] == "1", CursorQAMode(rawValue: rawCursorMode) != nil else {
                log("refused: cursor QA requires native QA and a fixed click, type or corner mode")
                return
            }
        }
        if let focusQA = environment["CRAB_PANE_FOCUS_QA"] {
            guard focusQA == "1", environment["CRAB_PANE_NATIVE_QA"] == "1" else {
                log("refused: startup pane focus is available only in the disposable native QA fixture")
                return
            }
        }
        guard environment["CRAB_COOP_SMOKE_URL"] == nil,
              let url = URL(string: rawURL), url.scheme == "http", url.host() == "127.0.0.1",
              url.port != nil, url.path == "/pane", url.query == nil, url.fragment == nil,
              url.user == nil, url.password == nil,
              let rawSupport = environment["CRAB_SUPPORT_DIR"], rawSupport.hasPrefix("/") else {
            log("refused: use one probe, a loopback /pane fixture and an absolute disposable profile")
            return
        }
        let support = supportDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let requested = URL(fileURLWithPath: rawSupport).standardizedFileURL.resolvingSymlinksInPath()
        let roots = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/private/tmp", isDirectory: true)]
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path + "/" }
        guard requested.path == support.path, roots.contains(where: { support.path.hasPrefix($0) }) else {
            log("refused: effective support directory is outside disposable temporary roots")
            return
        }
        started = true
        log("starting in \(support.path)")
        Task { @MainActor in await Probe(controller: controller, support: support, url: url).run() }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data(("pane workspace smoke: " + message + "\n").utf8))
    }

    private struct Step: Codable { var name: String; var status: String; var detail: String }
    private struct Checkpoint: Codable {
        var spaceID: SpaceID
        var layout: PaneLayout
        var panes: [ContentPane]
        var activePaneID: PaneID?
        var itemURLs: [String: String]
    }
    private struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor
    private final class Probe {
        let controller: BrowserController
        let support: URL
        let url: URL
        var steps: [Step] = []
        var stage = "browser startup" { didSet { PaneWorkspaceSmoke.log("stage: " + stage) } }

        init(controller: BrowserController, support: URL, url: URL) {
            self.controller = controller; self.support = support; self.url = url
        }

        func run() async {
            do {
                if ProcessInfo.processInfo.environment["CRAB_PANE_NATIVE_QA"] == "1" {
                    try await nativeQA()
                } else if ProcessInfo.processInfo.environment["CRAB_PANE_SMOKE_PHASE"] == "read" {
                    try await restoredLayout()
                } else {
                    try await exercise()
                }
                passed("complete", "Real CEF pane workspace verification completed; requesting natural quit.")
            } catch {
                steps.append(Step(name: stage, status: "failed", detail: String(describing: error)))
                PaneWorkspaceSmoke.log("FAILED \(stage): \(error)")
                // Preserve the actual CEF geometry at the failing seam before normal teardown.
                try? await writeNativeState(fileName: "pane-workspace-failure-state.json")
            }
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(steps).write(to: support.appendingPathComponent("pane-workspace-smoke.json"), options: .atomic)
            } catch { PaneWorkspaceSmoke.log("could not save results: \(error)") }
            NSApp.terminate(nil)
        }

        private func exercise() async throws {
            let fixture = try await preparePages()
            let ids = fixture.ids
            let tabs = fixture.tabs
            let drafts = fixture.drafts
            let a = ids[0], b = ids[1], c = ids[2]
            guard let spaceID = controller.activeSpace?.id else { throw Failure("No fixture space") }

            guard let paneA = pane(for: a), let paneB = pane(for: b), let paneC = pane(for: c),
                  let profile = controller.workspace.agentProfileID else { throw Failure("Missing pane identities/profile") }
            controller.setPaneWidth(.wide1024, for: paneB.id)
            // One continuous width, beside the presets, so the restart check below carries a custom
            // width through a real process quit. On A's pane: its page viewport is the one pane no
            // cross-pane geometry assertion below compares, so a 900-point override cannot skew them.
            controller.setPaneWidth(.contain, customWidth: 900, for: paneA.id)
            controller.activate(pane: paneA.id)
            controller.agentDidOpenSession(.init(id: "pane-smoke", name: "Pane fixture", profileID: profile))
            controller.shareTab(a, with: "pane-smoke", goal: "Observe preservation during a person layout edit")
            try check(controller.cooperation.sharedTabs[a] != nil, "The preservation control was not shared")
            controller.omniboxText = "unfinished address draft 🦀"
            controller.personTurns.composer = "Unsent question during rearrangement"
            let active = controller.activePane?.id
            let sharing = controller.cooperation.sharedTabs
            let generation = controller.cooperation.generation
            let focusRequest = controller.omniboxFocusRequest
            let keyWindow = NSApp.keyWindow
            let responder = keyWindow?.firstResponder
            let baselines = try ids.map { id -> LiveBaseline in
                guard let tab = tabs[id] else { throw Failure("Missing baseline browser") }
                return LiveBaseline(itemID: id, tab: tab, view: tab.view, document: tab.documentVersion)
            }

            stage = "mixed layout: large left pane and stacked right pair"
            try check(controller.placePaneItem(c, relativeTo: paneB.id, position: .bottom), "Moving C below B was refused")
            guard let mixed = controller.activeSpace?.effectivePaneLayout else { throw Failure("No mixed layout") }
            try assertMixed(mixed, left: paneA.id, top: paneB.id, bottom: paneC.id)
            try await until("native frames match mixed layout") { self.isMixedGeometry(tabs: tabs, a: a, b: b, c: c) }
            let leftFrame = frame(tabs[a])
            passed("mixed layout reaches native views", "A is left of B/C; the right pair is vertically stacked in the rendered window.")

            stage = "independent group orientation"
            try check(controller.togglePaneGroup(paneID: paneB.id), "Rotating B's group was refused")
            guard let rotated = controller.activeSpace?.effectivePaneLayout else { throw Failure("No rotated layout") }
            try check(rotated != mixed && rotated.arrangement == .row, "The local rotation changed no layout or rotated the root")
            try await until("native frames match local rotation") {
                guard let bf = self.frame(tabs[b]), let cf = self.frame(tabs[c]) else { return false }
                // Compare page tops, not bottoms: B's fixed 1024-point viewport reserves a
                // horizontal scroller (15 points on this Mac), while C fills its whole slot.
                return bf.minX + 10 < cf.minX && abs(bf.maxY - cf.maxY) < 3
            }
            try check(approximatelyEqual(leftFrame, frame(tabs[a])), "Rotating the right group moved the left pane")
            guard let rotatedB = frame(tabs[b]), let rotatedC = frame(tabs[c]) else {
                throw Failure("A rotated native page disappeared")
            }
            try check(rotatedB.minX + 10 < rotatedC.minX && abs(rotatedB.maxY - rotatedC.maxY) < 3,
                      "Rotated pages did not occupy distinct horizontal positions with aligned page tops")
            controller.perform(CommandID("cmd.undo"))
            try check(controller.activeSpace?.effectivePaneLayout == mixed, "Undo did not restore local orientation")
            controller.perform(CommandID("cmd.redo"))
            try check(controller.activeSpace?.effectivePaneLayout == rotated, "Redo did not restore local orientation")
            controller.perform(CommandID("cmd.undo"))
            passed("independent orientation undo and redo", "Only the right group rotated; the left page stayed put and undo/redo retained exact trees.")

            stage = "group resize and undo"
            guard case .split(_, _, let rootFraction, _, .split(let rightID, _, _, _, _)) = mixed else {
                throw Failure("Mixed layout has no right split")
            }
            try check(controller.resizePaneSplit(id: rightID, fraction: 0.62), "Resizing the right group was refused")
            guard let resized = controller.activeSpace?.effectivePaneLayout else { throw Failure("No resized layout") }
            if case .split(_, _, let fraction, _, _) = resized {
                try check(fraction == rootFraction, "A local resize changed the root divider")
            }
            controller.perform(CommandID("cmd.undo"))
            try check(controller.activeSpace?.effectivePaneLayout == mixed, "Undo did not restore the group size")
            controller.perform(CommandID("cmd.redo"))
            try check(controller.activeSpace?.effectivePaneLayout == resized, "Redo did not restore the group size")
            passed("local group resize", "The local ratio is undoable while the outer split ratio stays fixed.")

            stage = "pane swap and edge movement"
            try check(controller.placePaneItem(a, relativeTo: paneC.id, position: .center), "Swapping A/C was refused")
            try check(controller.activeSpace?.effectivePaneLayout?.paneIDs == [paneC.id, paneB.id, paneA.id], "Center drop did not swap positions")
            controller.perform(CommandID("cmd.undo"))
            try check(controller.activeSpace?.effectivePaneLayout == resized, "Undo did not restore swapped panes")
            try check(controller.placePaneItem(c, relativeTo: paneA.id, position: .left), "Moving C to the left was refused")
            let moved = controller.activeSpace?.effectivePaneLayout
            try check(moved?.paneIDs.first == paneC.id, "The moved pane was not first")
            controller.perform(CommandID("cmd.undo"))
            try check(controller.activeSpace?.effectivePaneLayout == resized, "Undo did not restore the nested group")
            controller.perform(CommandID("cmd.redo"))
            try check(controller.activeSpace?.effectivePaneLayout == moved, "Redo did not restore pane movement")
            controller.perform(CommandID("cmd.undo"))
            passed("swap and edge movement preserve identities", "Center swaps and edge moves keep each pane exactly once, including undo/redo and collapsed source groups.")

            stage = "reject stale self and cross-space drops"
            let before = controller.activeSpace
            try check(!controller.placePaneItem(c, relativeTo: paneC.id, position: .left), "A self drop was accepted")
            try check(!controller.placePaneItem(c, relativeTo: PaneID(rawValue: "pn_stale_fixture"), position: .left), "A stale target was accepted")
            try check(!controller.placePaneItem(SidebarItemID(rawValue: "si_stale_fixture"), relativeTo: paneB.id, position: .right), "An unknown source was accepted")
            if let foreign = controller.workspace.windows.flatMap(\.spaces).first(where: { $0.id != spaceID }) {
                let oldIDs = Set(foreign.allItems.map(\.id))
                controller.openTab(url: pageURL("foreign"), spaceID: foreign.id)
                if let foreignItem = controller.workspace.space(foreign.id)?.allItems.first(where: { !oldIDs.contains($0.id) }) {
                    try check(!controller.placePaneItem(foreignItem.id, relativeTo: paneB.id, position: .top), "A cross-space source was accepted")
                } else { throw Failure("Could not create a cross-space negative control") }
            } else { throw Failure("No foreign space for a negative control") }
            try check(controller.activeSpace == before, "An invalid drop changed the active workspace")
            passed("invalid drops leave workspace intact", "Self, stale, unknown and cross-space sources are rejected without a layout edit.")

            stage = "live state and authority preservation"
            try await until("rendered mixed layout after undo") { self.isMixedGeometry(tabs: tabs, a: a, b: b, c: c) }
            for (index, baseline) in baselines.enumerated() {
                guard let current = controller.tab(for: baseline.itemID) else { throw Failure("A moved browser disappeared") }
                try check(current === baseline.tab && current.id == baseline.tab.id && current.view === baseline.view,
                          "A layout edit replaced the browser or native view")
                try check(current.documentVersion == baseline.document, "A layout edit navigated/reloaded a page")
                _ = try await page(current, containing: "Draft: " + drafts[index])
            }
            try check(controller.activePane?.id == active, "A layout edit changed the active pane")
            try check(controller.omniboxText == "unfinished address draft 🦀" && controller.omniboxFocusRequest == focusRequest,
                      "A layout edit replaced unfinished address text or requested focus")
            try check(controller.personTurns.composer == "Unsent question during rearrangement", "A layout edit replaced the question draft")
            try check(controller.cooperation.sharedTabs == sharing && controller.cooperation.generation == generation,
                      "A layout edit changed sharing or authority")
            try check(NSApp.keyWindow === keyWindow && keyWindow?.firstResponder === responder,
                      "A layout edit changed native keyboard focus")
            passed("live forms focus and sharing survive", "The same three browser/view/document identities, unfinished forms, editor drafts and authority survive all layout operations.")

            try await exerciseFocusAndEqualize(fixture, baselines: baselines)

            stage = "saved layout checkpoint"
            guard let space = controller.activeSpace, let layout = space.effectivePaneLayout else { throw Failure("No layout to save") }
            let stored = try WorkspaceStore(url: support.appendingPathComponent("workspace.json")).load()
            try check(stored.space(space.id)?.effectivePaneLayout == layout, "Layout edits did not reach the workspace store")
            let checkpoint = Checkpoint(spaceID: space.id, layout: layout, panes: space.content,
                activePaneID: space.activePaneID, itemURLs: Dictionary(uniqueKeysWithValues: ids.compactMap { id in
                    controller.item(id)?.url.map { (id.rawValue, $0.absoluteString) }
                }))
            try JSONEncoder().encode(checkpoint).write(to: support.appendingPathComponent("pane-workspace-checkpoint.json"), options: .atomic)
            passed("layout saved before actual quit", "Nested layout, divider ratios, active pane and viewport choices are on disk before process exit.")
            try check(controller.togglePaneFocus(paneID: paneA.id), "Could not enter transient focus before quit")
            try await until("transient focused view before quit") {
                self.controller.isPaneFocusMode && self.controller.expandedPaneID == paneA.id
                    && tabs[b]?.view.isHiddenOrHasHiddenAncestor == true
                    && tabs[c]?.view.isHiddenOrHasHiddenAncestor == true
            }
            try check(controller.paneLayout == checkpoint.layout, "Transient focus replaced the saved layout")
            passed("focus mode remains transient at quit", "The process quits with one expanded pane while the saved nested tree and proportions remain intact.")
        }

        private func exerciseFocusAndEqualize(_ fixture: Fixture, baselines: [LiveBaseline]) async throws {
            let a = fixture.ids[0], b = fixture.ids[1], c = fixture.ids[2]
            let paneA = try requirePane(a), paneB = try requirePane(b), paneC = try requirePane(c)
            guard let configured = controller.paneLayout,
                  case .split(let outerID, .row, _, .pane(let left),
                    .split(let rightID, .column, _, .pane(let top), .pane(let bottom))) = configured,
                  left == paneA.id, top == paneB.id, bottom == paneC.id else {
                throw Failure("Focus/equalize requires the configured asymmetric mixed layout")
            }
            stage = "equalize arranged panes"
            let expected = PaneLayout.split(id: outerID, arrangement: .row, fraction: 1.0 / 3.0,
                first: .pane(paneA.id), second: .split(id: rightID, arrangement: .column, fraction: 0.5,
                    first: .pane(paneB.id), second: .pane(paneC.id)))
            try check(controller.equalizePanes(), "Equalize was refused for the asymmetric layout")
            try check(controller.paneLayout == expected, "Equalize changed topology or failed to assign equal leaf proportions")
            try check(!controller.equalizePanes(), "An already equal arrangement recorded another edit")
            controller.perform(CommandID("cmd.undo"))
            try check(controller.paneLayout == configured, "One Undo did not restore all asymmetric ratios")
            controller.perform(CommandID("cmd.redo"))
            try check(controller.paneLayout == expected, "Redo did not restore equalized proportions")
            controller.perform(CommandID("cmd.undo"))
            try check(controller.paneLayout == configured, "The asymmetric arrangement was not restored")
            passed("equalize is one reversible layout edit", "Topology, pane order and split identities stay fixed; ratios equalize by leaf count, and one Undo/Redo restores every divider.")

            try await until("arranged geometry before focus") { self.isMixedGeometry(tabs: fixture.tabs, a: a, b: b, c: c) }
            guard let af = frame(fixture.tabs[a]), let cf = frame(fixture.tabs[c]) else {
                throw Failure("Missing native frames before focus")
            }
            // A spans the full arranged height and C is a contained bottom-right page. B has a
            // fixed-width viewport, so its engine width must not be used as the canvas boundary.
            let viewport = CGRect(x: af.minX, y: cf.minY, width: cf.maxX - af.minX, height: af.maxY - cf.minY)
            let arrangedFrames = Dictionary(uniqueKeysWithValues: fixture.ids.compactMap { id in
                frame(fixture.tabs[id]).map { (id, $0) }
            })
            let addressDraft = controller.omniboxText
            let questionDraft = controller.personTurns.composer
            var sharing = controller.cooperation.sharedTabs
            let authority = controller.cooperation.generation
            let focusRequest = controller.omniboxFocusRequest

            for round in 0..<3 {
                stage = "focus and restore live page round \(round + 1)"
                let wasActive = controller.activePane?.id == paneC.id
                let nativeWindow = fixture.tabs[c]?.view.window
                let nativeResponder = nativeWindow?.firstResponder
                try check(controller.togglePaneFocus(paneID: paneC.id), "Focusing C was refused")
                try await until("only C occupies the native viewport") {
                    self.controller.expandedPaneID == paneC.id
                        && fixture.tabs[a]?.view.isHiddenOrHasHiddenAncestor == true
                        && fixture.tabs[b]?.view.isHiddenOrHasHiddenAncestor == true
                        && fixture.tabs[c]?.view.isHiddenOrHasHiddenAncestor == false
                        && self.approximatelyEqual(self.frame(fixture.tabs[c]), viewport)
                }
                try check(controller.isPaneFocusMode && controller.activePane?.id == paneC.id,
                          "Focusing a nonactive pane did not make it the expanded active pane")
                try check(controller.paneLayout == configured, "Focus replaced the configured mixed layout")
                try check(controller.omniboxText == addressDraft && controller.personTurns.composer == questionDraft,
                          "Focus discarded an unfinished address or question")
                try check(controller.omniboxFocusRequest == focusRequest, "Focus requested the address field")
                if wasActive {
                    try check(nativeWindow?.firstResponder === nativeResponder,
                              "Focusing the already active page moved native keyboard focus")
                }

                for id in [a, b] {
                    guard let hidden = fixture.tabs[id] else { throw Failure("A hidden live page disappeared") }
                    var hidingHost: NSView? = hidden.view
                    while let host = hidingHost, !host.isHidden { hidingHost = host.superview }
                    guard let hidingHost else { throw Failure("No native ancestor actually hid an inactive page") }
                    let center = CGPoint(x: hidden.view.bounds.midX, y: hidden.view.bounds.midY)
                    let hitPoint = hidden.view.convert(center, to: hidingHost.superview)
                    try check(hidingHost.hitTest(hitPoint) == nil, "A hidden native host still captured hit testing")
                }
                guard let visible = fixture.tabs[c], let window = visible.view.window, let content = window.contentView else {
                    throw Failure("Focused C has no live native host")
                }
                let oldHiddenPoint = CGPoint(x: af.midX, y: af.midY)
                let pointInParent = content.superview?.convert(oldHiddenPoint, from: nil) ?? oldHiddenPoint
                guard let hit = content.hitTest(pointInParent) else { throw Failure("The expanded page did not receive native hit testing") }
                try check(hit === visible.view || hit.isDescendant(of: visible.view),
                          "Native hit testing landed outside expanded C")
                // This is the same controller hit-routing seam the native mouse monitor invokes.
                // A hidden A still occupies this old rectangle but must never become active.
                controller.activatePane(at: oldHiddenPoint, in: window)
                try check(controller.activePane?.id == paneC.id, "A hidden page stole activation from expanded C")

                if round == 0 {
                    try await exerciseBackgroundCooperation(fixture, focusedPaneID: paneC.id)
                    // The authorized read legitimately satisfies A's fresh-read requirement.
                    // The helper verifies that this is the only change to its authority state.
                    sharing = controller.cooperation.sharedTabs
                }
                try await replaceDraft(visible, with: fixture.drafts[2] + " focus \(round + 1)")
                try await replaceDraft(visible, with: fixture.drafts[2])
                try check(controller.restorePaneLayout(), "Restoring arranged panes was refused")
                try await until("all native arranged frames restored") {
                    fixture.ids.allSatisfy { id in
                        fixture.tabs[id]?.view.isHiddenOrHasHiddenAncestor == false
                            && self.approximatelyEqual(self.frame(fixture.tabs[id]), arrangedFrames[id])
                    }
                }
                try check(!controller.isPaneFocusMode && controller.expandedPaneID == nil && controller.paneLayout == configured,
                          "Restore lost a split, ratio or transient focus state")
                try check(controller.activePane?.id == paneC.id, "Restore changed the explicitly selected page")
                for (index, baseline) in baselines.enumerated() {
                    guard let tab = controller.tab(for: baseline.itemID) else { throw Failure("Focus/restore lost a browser") }
                    try check(tab === baseline.tab && tab.view === baseline.view && tab.documentVersion == baseline.document,
                              "Focus/restore replaced a browser, native view or live document")
                    _ = try await page(tab, containing: "Draft: " + fixture.drafts[index], exactLine: true)
                }
            }
            try check(controller.omniboxText == addressDraft && controller.personTurns.composer == questionDraft,
                      "Repeated focus/restore discarded an unfinished editor draft")
            try check(controller.cooperation.sharedTabs == sharing && controller.cooperation.generation == authority,
                      "Focus/restore or hidden-page hit routing changed page authority")
            controller.activate(pane: paneA.id)
            passed("repeated focus and restore preserve live pages", "Three expansions hide native siblings from hits/activation, accept real input in the visible page, and restore exact frames, proportions, live forms and editor drafts.")
        }

        private func exerciseBackgroundCooperation(_ fixture: Fixture, focusedPaneID: PaneID) async throws {
            stage = "authorized cooperation with a hidden focused-mode sibling"
            let itemID = fixture.ids[0]
            guard let hidden = fixture.tabs[itemID], hidden.view.isHiddenOrHasHiddenAncestor,
                  let visible = fixture.tabs[fixture.ids[2]], let window = visible.view.window else {
                throw Failure("Background cooperation requires hidden shared A beside expanded C")
            }
            let before = controller.cooperation.sharedTabs
            let generation = controller.cooperation.generation
            let keyWindow = NSApp.keyWindow
            let responder = window.firstResponder
            let reading = try controller.agentAuthorizeOperation(sessionID: "pane-smoke", tool: "get_element_handles", itemID: itemID)
            let elements = try await AgentOperationContext.$current.withValue(reading) {
                // Hidden or locked renderers can answer just after a two-second fixture budget.
                // Allow a bounded background read without altering production throttling policy.
                try await self.controller.agentPageElements(itemID: itemID, maxHandles: 100, timeout: .seconds(5))
            }
            guard let handle = elements.elements.first(where: { $0.role == "textbox" })?.handle else {
                throw Failure("The authorized hidden-page read did not expose its fixture input")
            }
            var expected = before
            expected[itemID]?.needsFreshRead = false
            try check(controller.cooperation.sharedTabs == expected && controller.cooperation.generation == generation,
                      "The background read changed more than its normal freshness evidence")
            let marker = fixture.drafts[0] + " while C is focused"
            let writing = try controller.agentAuthorizeOperation(sessionID: "pane-smoke", tool: "fill", itemID: itemID)
            _ = try await AgentOperationContext.$current.withValue(writing) {
                try await self.controller.agentFill(itemID: itemID, handle: handle, text: marker)
            }
            _ = try await page(hidden, containing: "Draft: " + marker, exactLine: true)
            let observing = try controller.agentAuthorizeOperation(sessionID: "pane-smoke", tool: "get_page_text", itemID: itemID)
            let report = try await AgentOperationContext.$current.withValue(observing) {
                try await self.controller.agentPageText(itemID: itemID, maxBytes: 8_192, timeout: .seconds(5))
            }
            try check(report.text.components(separatedBy: .newlines).contains("Draft: " + marker),
                      "The hidden page did not observe the authorized fill")
            let restoring = try controller.agentAuthorizeOperation(sessionID: "pane-smoke", tool: "fill", itemID: itemID)
            _ = try await AgentOperationContext.$current.withValue(restoring) {
                try await self.controller.agentFill(itemID: itemID, handle: handle, text: fixture.drafts[0])
            }
            _ = try await page(hidden, containing: "Draft: " + fixture.drafts[0], exactLine: true)
            try check(controller.expandedPaneID == focusedPaneID && controller.activePane?.id == focusedPaneID,
                      "A background operation changed the expanded or active page")
            try check(hidden.view.isHiddenOrHasHiddenAncestor && !visible.view.isHiddenOrHasHiddenAncestor,
                      "A background operation exposed its hidden native view")
            try check(NSApp.keyWindow === keyWindow && window.firstResponder === responder,
                      "A background operation took native keyboard focus from expanded C")
            try check(controller.cooperation.sharedTabs == expected && controller.cooperation.generation == generation,
                      "A background operation changed grants, control ownership or authority generation")
            passed("focused view preserves authorized background cooperation", "An authorized read/fill on hidden shared A is observed and restored exactly while expanded C, its native responder and control grants stay fixed.")
        }

        private struct Fixture {
            let ids: [SidebarItemID]
            let tabs: [SidebarItemID: any EngineTab]
            let drafts: [String]
        }

        private func preparePages() async throws -> Fixture {
            try await until("initial browser window") {
                self.controller.activeItem != nil && self.controller.activeTab?.view.window != nil
            }
            guard let a = controller.activeItem?.id else {
                throw Failure("No initial item or space")
            }
            controller.navigate(itemID: a, to: pageURL("a"), origin: .person)
            let b = try openPage("b")
            let c = try openPage("c")
            let ids = [a, b, c]
            let names = ["a", "b", "c"]
            var tabs: [SidebarItemID: any EngineTab] = [:]
            let drafts = ["Unsubmitted A 🦀", "Unsubmitted B café", "Unsubmitted C 東京"]
            for (index, id) in ids.enumerated() {
                try await until("live pane " + names[index]) { self.controller.tab(for: id)?.view.window != nil }
                guard let tab = controller.tab(for: id) else { throw Failure("Missing fixture browser") }
                _ = try await page(tab, containing: "Pane fixture " + names[index])
                try await replaceDraft(tab, with: drafts[index])
                tabs[id] = tab
            }
            passed("three live unfinished forms", "Three separately rendered pages echoed distinct Unicode drafts through real input.")
            return Fixture(ids: ids, tabs: tabs, drafts: drafts)
        }

        private struct NativeFrame: Codable {
            var x: Double; var y: Double; var width: Double; var height: Double
            init(_ rect: CGRect) { x = rect.minX; y = rect.minY; width = rect.width; height = rect.height }
        }
        private struct NativePane: Codable {
            var paneID: String; var itemID: String; var title: String
            var browserID: String; var nativeView: String; var documentVersion: UInt64
            var frameInWindow: NativeFrame?; var pageExcerpt: String?
            var hiddenByNativeHost: Bool
        }
        private struct NativeState: Codable {
            var processID: Int32; var activePaneID: String?; var layout: PaneLayout?
            var windowFrameOnScreen: NativeFrame?; var panes: [NativePane]
            var cursor: NativeCursor?
            var isPaneFocusMode: Bool; var expandedPaneID: String?
        }
        private struct NativeCursor: Codable {
            var itemID: String; var tool: String; var x: Double; var y: Double
            var visibleInActiveSpace: Bool
        }

        private func nativeQA() async throws {
            let fixture = try await preparePages()
            let baselines = try fixture.ids.map { id -> LiveBaseline in
                guard let tab = fixture.tabs[id] else { throw Failure("Missing native QA browser") }
                return LiveBaseline(itemID: id, tab: tab, view: tab.view, document: tab.documentVersion)
            }
            controller.activate(pane: try requirePane(fixture.ids[0]).id)
            if ProcessInfo.processInfo.environment["CRAB_PANE_FOCUS_QA"] == "1" {
                try check(controller.togglePaneFocus(paneID: try requirePane(fixture.ids[0]).id),
                          "The native focus fixture could not expand A")
                try await until("native focus fixture hides sibling pages") {
                    fixture.ids.dropFirst().allSatisfy { fixture.tabs[$0]?.view.isHiddenOrHasHiddenAncestor == true }
                }
            }
            if let rawMode = ProcessInfo.processInfo.environment["CRAB_PANE_CURSOR_QA"],
               let mode = CursorQAMode(rawValue: rawMode) {
                try await prepareCursorQA(mode, fixture: fixture)
                for (index, baseline) in baselines.enumerated() {
                    guard let tab = controller.tab(for: baseline.itemID) else { throw Failure("Cursor QA lost a fixture browser") }
                    try check(tab === baseline.tab && tab.view === baseline.view && tab.documentVersion == baseline.document,
                              "Cursor QA replaced a browser, view or document")
                    _ = try await page(tab, containing: "Draft: " + fixture.drafts[index], exactLine: true)
                }
            }
            try await writeNativeState()
            try Data("ready\n".utf8).write(to: support.appendingPathComponent("pane-native.ready"), options: .atomic)
            PaneWorkspaceSmoke.log("native fixture ready; waiting for pane-native.finish")
            stage = "native interaction verification"
            let clock = ContinuousClock(); let deadline = clock.now.advanced(by: .seconds(1_800))
            while !FileManager.default.fileExists(atPath: support.appendingPathComponent("pane-native.finish").path) {
                guard clock.now < deadline else { throw Failure("Native QA fixture exceeded its 30-minute bound") }
                try await Task.sleep(for: .milliseconds(500))
                try await writeNativeState()
            }
            try await writeNativeState()
            for (index, baseline) in baselines.enumerated() {
                guard let tab = controller.tab(for: baseline.itemID) else { throw Failure("Native drag lost a fixture browser") }
                try check(tab === baseline.tab && tab.view === baseline.view && tab.documentVersion == baseline.document,
                          "Native layout interactions replaced a browser, view or document")
                _ = try await page(tab, containing: "Draft: " + fixture.drafts[index], exactLine: true)
            }
            passed("native fixture retains live state", "All three original browser/view/document identities and unfinished forms survived the manually driven operations. Gesture results are recorded by the caller.")
        }

        private func requirePane(_ itemID: SidebarItemID) throws -> ContentPane {
            guard let pane = pane(for: itemID) else { throw Failure("No pane for fixture item") }
            return pane
        }

        private func prepareCursorQA(_ mode: CursorQAMode, fixture: Fixture) async throws {
            stage = "authorized cursor QA " + mode.rawValue
            guard let itemID = fixture.ids.first, let tab = fixture.tabs[itemID],
                  let profile = controller.workspace.agentProfileID else {
                throw Failure("Cursor QA requires the prepared synthetic page and agent profile")
            }
            // Clear only our disposable input before the agent acts. The type action itself must
            // restore the original complete Unicode value, so every fixture keeps its baseline.
            if mode == .type { try await replaceDraft(tab, with: "") }
            let sessionID = "pane-cursor-qa"
            controller.agentDidOpenSession(.init(id: sessionID, name: "Synthetic cursor QA", profileID: profile))
            controller.shareTab(itemID, with: sessionID, goal: "Inspect the pointer after one synthetic page action")
            try check(controller.cooperation.sharedTabs[itemID]?.sessionID == sessionID, "Cursor QA did not share its fixture")
            let reading = try controller.agentAuthorizeOperation(sessionID: sessionID, tool: "get_element_handles", itemID: itemID)
            let elements = try await AgentOperationContext.$current.withValue(reading) {
                try await self.controller.agentPageElements(itemID: itemID, maxHandles: 100, timeout: .seconds(2))
            }
            let target = elements.elements.first {
                mode == .corner ? ($0.role == "button" && $0.text == "Corner") : $0.role == "textbox"
            }
            guard let target else { throw Failure("The synthetic cursor target was not found by the authorized read") }
            let tool = mode == .type ? "type_text" : "click"
            let acting = try controller.agentAuthorizeOperation(sessionID: sessionID, tool: tool, itemID: itemID)
            if mode == .type {
                _ = try await AgentOperationContext.$current.withValue(acting) {
                    try await self.controller.agentTypeText(itemID: itemID, handle: target.handle, text: fixture.drafts[0])
                }
            } else {
                _ = try await AgentOperationContext.$current.withValue(acting) {
                    try await self.controller.agentClick(itemID: itemID, handle: target.handle, clickCount: 1)
                }
            }
            _ = try await page(tab, containing: "Draft: " + fixture.drafts[0], exactLine: true)
            let actionEcho = mode == .corner ? "Corner clicks: 1" : "Input clicks: \(mode == .type ? 3 : 2)"
            _ = try await page(tab, containing: actionEcho, exactLine: true)
            guard let cursor = controller.agentCursor,
                  cursor.itemID == itemID, cursor.tool == tool,
                  controller.agentCursorPoint(for: itemID) == cursor.point else {
                throw Failure("The actual controller action did not leave its visible pointer evidence")
            }
            passed("authorized cursor QA action", "One real " + tool + " on the synthetic " + mode.rawValue + " target left pointer evidence and preserved the original draft.")
        }

        private func writeNativeState(fileName: String = "pane-native-state.json") async throws {
            var panes: [NativePane] = []
            for pane in controller.panes.prefix(20) {
                guard let tab = controller.tab(for: pane.itemID), let item = controller.item(pane.itemID) else { continue }
                let excerpt = await tab.requestPageText(maxBytes: 512, timeout: .milliseconds(300))?.text
                panes.append(NativePane(paneID: pane.id.rawValue, itemID: pane.itemID.rawValue,
                    title: String(controller.displayTitle(for: item).prefix(160)),
                    browserID: tab.id.rawValue, nativeView: String(describing: ObjectIdentifier(tab.view)),
                    documentVersion: tab.documentVersion, frameInWindow: frame(tab).map(NativeFrame.init), pageExcerpt: excerpt,
                    hiddenByNativeHost: tab.view.isHiddenOrHasHiddenAncestor))
            }
            let state = NativeState(processID: ProcessInfo.processInfo.processIdentifier,
                activePaneID: controller.activePane?.id.rawValue, layout: controller.activeSpace?.effectivePaneLayout,
                windowFrameOnScreen: (controller.activeTab?.view.window?.frame).map(NativeFrame.init), panes: panes,
                cursor: controller.agentCursor.map { cursor in
                    NativeCursor(itemID: cursor.itemID.rawValue, tool: String(cursor.tool.prefix(32)),
                        x: cursor.point.x, y: cursor.point.y,
                        visibleInActiveSpace: controller.agentCursorPoint(for: cursor.itemID) != nil)
                }, isPaneFocusMode: controller.isPaneFocusMode, expandedPaneID: controller.expandedPaneID?.rawValue)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: support.appendingPathComponent(fileName), options: .atomic)
        }

        private func restoredLayout() async throws {
            let checkpoint = try JSONDecoder().decode(Checkpoint.self,
                from: Data(contentsOf: support.appendingPathComponent("pane-workspace-checkpoint.json")))
            try await until("restored native browser views") {
                checkpoint.panes.allSatisfy { self.controller.tab(for: $0.itemID)?.view.window != nil }
            }
            guard let space = controller.workspace.space(checkpoint.spaceID) else { throw Failure("Saved space was not restored") }
            try check(controller.activeSpace?.id == checkpoint.spaceID, "Restart selected another space")
            try check(!controller.isPaneFocusMode && controller.expandedPaneID == nil,
                      "Restart restored a transient expanded pane")
            try check(checkpoint.panes.allSatisfy { controller.tab(for: $0.itemID)?.view.isHiddenOrHasHiddenAncestor == false },
                      "Restart left an arranged native browser hidden")
            try check(space.effectivePaneLayout == checkpoint.layout, "Restart changed the nested layout or ratios")
            try check(space.content == checkpoint.panes && space.activePaneID == checkpoint.activePaneID,
                      "Restart changed pane identities, order, viewport widths or active pane")
            for (id, expectedURL) in checkpoint.itemURLs {
                let itemID = SidebarItemID(rawValue: id)
                try check(controller.item(itemID)?.url?.absoluteString == expectedURL, "Restart changed a tab address")
                guard let tab = controller.tab(for: itemID) else { throw Failure("Restart did not mount a restored browser") }
                _ = try await page(tab, containing: "Pane fixture")
            }
            passed("nested layout restored after restart", "The exact tree, ratios, pane identities, active pane and per-pane widths survived a real process restart.")
            try check(controller.cooperation.sharedTabs.isEmpty && controller.agentActivity.sessions.isEmpty,
                      "Restart restored page authority or an agent session")
            try check(!controller.personTurns.isPresented && !controller.personTurns.hasConsent,
                      "Restart opened the work panel or restored sending consent")
            passed("restart restores placement without authority", "No agent connection, shared control, sending consent or automatically opened work panel returned.")
        }

        private struct LiveBaseline {
            let itemID: SidebarItemID
            let tab: any EngineTab
            let view: NSView
            let document: UInt64
        }

        private func pageURL(_ name: String) -> URL { url.appendingPathComponent(name) }
        private func pane(for itemID: SidebarItemID) -> ContentPane? { controller.panes.first { $0.itemID == itemID } }

        private func openPage(_ name: String) throws -> SidebarItemID {
            let before = Set(controller.activeSpace?.allItems.map(\.id) ?? [])
            controller.openTab(url: pageURL(name))
            guard let item = controller.activeSpace?.allItems.first(where: { !before.contains($0.id) }) else {
                throw Failure("Could not open fixture page " + name)
            }
            return item.id
        }

        private func replaceDraft(_ tab: any EngineTab, with text: String) async throws {
            stage = "prepare unfinished form"
            guard await tab.beginProgrammaticInput(timeout: .seconds(2)) else { throw Failure("Renderer activation failed") }
            defer { tab.endProgrammaticInput() }
            guard let match = await tab.requestSelectorMatch(selector: "#draft", timeout: .seconds(2)),
                  let handle = match.match.handle,
                  let element = await tab.requestElementBox(handle: handle, timeout: .seconds(2))?.slot.element,
                  element.isActionable else { throw Failure("Draft field did not become actionable") }
            tab.sendClick(at: .init(x: element.box.x + element.box.width / 2,
                                   y: element.box.y + element.box.height / 2), clickCount: 1)
            tab.selectAllText()
            if text.isEmpty {
                // Empty IME insertion is deliberately a no-op. Clear the selected disposable
                // draft through the same native Delete sequence the browser's fill action uses.
                tab.sendKey(.init(kind: .keyDown, character: "\u{7F}", nativeKeyCode: kVK_Delete, modifiers: []))
                tab.sendKey(.init(kind: .keyUp, character: "\u{7F}", nativeKeyCode: kVK_Delete, modifiers: []))
            } else { tab.insertText(text) }
            _ = try await page(tab, containing: text.isEmpty ? "Draft:" : "Draft: " + text, exactLine: true)
        }

        private func assertMixed(_ layout: PaneLayout, left: PaneID, top: PaneID, bottom: PaneID) throws {
            guard case .split(_, .row, _, .pane(let a), .split(_, .column, _, .pane(let b), .pane(let c))) = layout,
                  a == left, b == top, c == bottom else { throw Failure("Expected A beside a stacked B/C group") }
        }

        private func frame(_ tab: (any EngineTab)?) -> CGRect? {
            guard let tab, tab.view.window != nil else { return nil }
            return tab.view.convert(tab.view.bounds, to: nil)
        }

        private func isMixedGeometry(tabs: [SidebarItemID: any EngineTab], a: SidebarItemID, b: SidebarItemID, c: SidebarItemID) -> Bool {
            guard let af = frame(tabs[a]), let bf = frame(tabs[b]), let cf = frame(tabs[c]) else { return false }
            return af.width > 0 && bf.height > 0 && cf.height > 0 && af.minX + 10 < bf.minX
                && abs(bf.minX - cf.minX) < 3 && bf.minY > cf.minY + 10
        }

        private func approximatelyEqual(_ left: CGRect?, _ right: CGRect?) -> Bool {
            guard let left, let right else { return false }
            return abs(left.minX - right.minX) < 3 && abs(left.minY - right.minY) < 3
                && abs(left.width - right.width) < 3 && abs(left.height - right.height) < 3
        }

        private func page(_ tab: any EngineTab, containing expected: String, exactLine: Bool = false) async throws -> String {
            let clock = ContinuousClock(); let deadline = clock.now.advanced(by: .seconds(10))
            var last = "no renderer response"
            while clock.now < deadline {
                if let report = await tab.requestPageText(maxBytes: 8_192, timeout: .milliseconds(500)) {
                    last = report.text
                    let matches = exactLine ? report.text.components(separatedBy: .newlines).contains(expected) : report.text.contains(expected)
                    if matches && !tab.state.isLoading { return report.text }
                }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw Failure("Expected \(expected); observed \(last)")
        }

        private func until(_ name: String, _ condition: () -> Bool) async throws {
            stage = name
            let clock = ContinuousClock(); let deadline = clock.now.advanced(by: .seconds(15))
            while !condition() {
                guard clock.now < deadline else { throw Failure("Timed out waiting for " + name) }
                try await Task.sleep(for: .milliseconds(25))
            }
        }

        private func check(_ condition: Bool, _ message: String) throws { if !condition { throw Failure(message) } }
        private func passed(_ name: String, _ detail: String) {
            steps.append(Step(name: name, status: "passed", detail: detail)); PaneWorkspaceSmoke.log("PASS: " + name)
        }
    }
}
#endif
