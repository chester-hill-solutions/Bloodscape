import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The controller announces browser-level changes (`AGENT-SURFACE.md` §5), which is what turns the
/// agent's act loop from "act, then poll" into "act, then wait".
///
/// Every one of these is emitted from the same operation the **menu** performs — `openTab`,
/// `closePane`, `navigate`, `select(space:)` — so an event fires for a person's keystroke exactly as
/// for an agent's call. That is the point of §2's "one registry, many surfaces": an event channel with
/// its own mutation path would report one browser and drive another.
@MainActor
@Suite("Agent events — the controller announces them")
struct AgentEventEmissionTests {

    /// Records what the controller reports. A class, not a struct, because the seam holds it weakly-ish
    /// for the controller's lifetime and a value would be copied out of reach.
    @MainActor
    private final class Recorder: AgentEventReporting {
        var events: [AgentEvent] = []
        func agentEvent(_ event: AgentEvent) { events.append(event) }

        var names: [String] { events.map(\.name) }

        func first<E>(extracting extract: (AgentEvent) -> E?) -> E? {
            for event in events {
                if let value = extract(event) { return value }
            }
            return nil
        }

        func all<E>(extracting extract: (AgentEvent) -> E?) -> [E] {
            events.compactMap(extract)
        }

        var count: Int { events.count }
    }

    private func makeController() -> (BrowserController, Recorder) {
        let recorder = Recorder()
        let controller = BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        controller.eventReporter = recorder
        return (controller, recorder)
    }

    /// Names the case in a failure message, so a wrong *event* is distinguishable from no event.
    private func extractTabCreated(_ event: AgentEvent) -> TabCreatedEvent? {
        if case .tabCreated(let payload) = event { return payload }
        return nil
    }
    private func extractTabClosed(_ event: AgentEvent) -> TabClosedEvent? {
        if case .tabClosed(let payload) = event { return payload }
        return nil
    }
    private func extractNavigationStarted(_ event: AgentEvent) -> NavigationEvent? {
        if case .navigationStarted(let payload) = event { return payload }
        return nil
    }
    private func extractNavigationFinished(_ event: AgentEvent) -> NavigationEvent? {
        if case .navigationFinished(let payload) = event { return payload }
        return nil
    }
    private func extractLoadFailed(_ event: AgentEvent) -> LoadFailedEvent? {
        if case .loadFailed(let payload) = event { return payload }
        return nil
    }
    private func extractSpaceChanged(_ event: AgentEvent) -> SpaceChangedEvent? {
        if case .spaceChanged(let payload) = event { return payload }
        return nil
    }
    private func extractTitleChanged(_ event: AgentEvent) -> TitleChangedEvent? {
        if case .titleChanged(let payload) = event { return payload }
        return nil
    }
    private func extractDownloadStarted(_ event: AgentEvent) -> DownloadStartedEvent? {
        if case .downloadStarted(let payload) = event { return payload }
        return nil
    }

    // MARK: The events

    @Test("opening a tab announces tab_created, naming the space and profile it was opened in")
    func openingATab() throws {
        let (controller, recorder) = makeController()
        let spaceID = try #require(controller.activeSpace?.id)

        controller.openTab(url: URL(string: "https://example.com/"))

        let event = try #require(
            recorder.first(extracting: extractTabCreated),
            "no tab_created; got \(recorder.names)"
        )
        #expect(event.spaceID == spaceID)
        #expect(event.profileID == controller.workspace.space(spaceID)?.profileID)
        #expect(event.url == "https://example.com/")
    }

    @Test("closing a tab announces tab_closed — without dragging the window to the agent's space")
    func closingATab() throws {
        let (controller, recorder) = makeController()
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)
        recorder.events.removeAll()   // the open's own tab_created is not what this test is about

        // No `select(space:)` first. The agent's tab is in a space nothing displays, and closing it must
        // work there — keying the lookup on the active space's panes made `close_tab` unusable for the
        // only tabs an agent can own, and switching the window was the intrusion §8 exists to prevent.
        try controller.agentCloseTab(itemID: created)

        let event = try #require(
            recorder.first(extracting: extractTabClosed),
            "no tab_closed; got \(recorder.names)"
        )
        #expect(event.tabID == created)
    }

    @Test("navigating announces navigation_started with the address we asked for")
    func navigating() throws {
        let (controller, recorder) = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        controller.navigate(itemID: itemID, to: URL(string: "https://nav.example/")!)

        let event = try #require(
            recorder.first(extracting: extractNavigationStarted),
            "no navigation_started; got \(recorder.names)"
        )
        #expect(event.tabID == itemID)
        #expect(event.url == "https://nav.example/")
    }

    @Test("switching spaces announces space_changed")
    func switchingSpaces() throws {
        let (controller, recorder) = makeController()
        let agentSpace = try #require(controller.agentSpaceID)

        controller.select(space: agentSpace)

        let event = try #require(
            recorder.first(extracting: extractSpaceChanged),
            "no space_changed; got \(recorder.names)"
        )
        #expect(event.spaceID == agentSpace)
        #expect(event.windowID == controller.windowID)
    }

    @Test("a load that settles announces navigation_finished exactly once")
    func settledLoad() throws {
        let (controller, recorder) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))
        let url = URL(string: "https://settle.example/")

        tab.delegate?.engineTab(tab, didUpdate: EngineNavigationState(url: url, title: "Loading", isLoading: true))
        tab.delegate?.engineTab(tab, didUpdate: EngineNavigationState(url: url, title: "Settled", isLoading: false))
        // A third report that is already settled must not produce a second event: the event is on the
        // *edge*, not per tick, or a client would see a stream of duplicates while a page finishes.
        tab.delegate?.engineTab(tab, didUpdate: EngineNavigationState(url: url, title: "Settled", isLoading: false))

        let finished = recorder.all(extracting: extractNavigationFinished)
        #expect(finished.count == 1, "expected one navigation_finished, got \(finished.count)")
        #expect(finished.first?.title == "Settled")
    }

    @Test("a failed load announces load_failed, and says it was not a block")
    func failedLoad() throws {
        let (controller, recorder) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))

        tab.delegate?.engineTab(tab, didFail: EngineLoadFailure(code: -2, message: "down", url: "https://x.example/"))

        let event = try #require(recorder.first(extracting: extractLoadFailed), "no load_failed")
        #expect(event.blocked == false)
        #expect(event.code == -2)
        #expect(event.url == "https://x.example/")
    }

    /// §5's "blocked must not look like failed": a navigation the *product* refused has to arrive as
    /// its own fact, or an agent can only infer the block from a navigation that never finished.
    @Test("a blocked navigation announces load_failed with blocked = true")
    func blockedNavigation() throws {
        let (controller, recorder) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))

        // `doubleclick.net` is on the bundled blocklist, so the product refuses it above the seam.
        let decision = controller.engineTab(
            tab,
            decideNavigation: EngineNavigationRequest(
                url: URL(string: "https://ad.doubleclick.net/pixel")!,
                isRedirect: false,
                userGesture: false
            )
        )
        #expect(decision == .cancel)

        let event = try #require(recorder.first(extracting: extractLoadFailed), "a block produced no event")
        #expect(event.blocked == true, "a refusal must be reported as one, not left to be inferred")
    }

    /// A page can retitle itself after it settles — an SPA route, a live unread count — which is the fact
    /// `navigation_finished` cannot carry. Emitted on the **edge**: a repeated title is not a change.
    @Test("a page that changes its title announces title_changed once per real change")
    func titleChange() throws {
        let (controller, recorder) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))
        let url = URL(string: "https://titles.example/")

        tab.delegate?.engineTab(tab, didUpdate: EngineNavigationState(url: url, title: "First", isLoading: true))
        // A settled tick that repeats the same title is not a change, so it must not emit a second time.
        tab.delegate?.engineTab(tab, didUpdate: EngineNavigationState(url: url, title: "First", isLoading: false))
        tab.delegate?.engineTab(tab, didUpdate: EngineNavigationState(url: url, title: "(1) First", isLoading: false))

        let changes = recorder.all(extracting: extractTitleChanged)
        #expect(changes.map(\.title) == ["First", "(1) First"], "one event per real change, not per tick")
        #expect(changes.allSatisfy { $0.tabID == itemID })
    }

    /// A download is announced where the product registers it and chooses its destination — the policy
    /// hook, which fires once — rather than from a progress tick, which fires repeatedly.
    @Test("a download announces download_started with the page's address and the chosen file name")
    func downloadStart() throws {
        let (controller, recorder) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))

        let decision = controller.engineTab(
            tab,
            decideDownload: EngineDownload(
                id: 7,
                url: URL(string: "https://files.example/report.pdf"),
                suggestedName: "report.pdf"
            )
        )
        guard case .allow(let destination) = decision else {
            Issue.record("the download policy should allow, choosing a destination")
            return
        }

        let event = try #require(
            recorder.first(extracting: extractDownloadStarted),
            "no download_started; got \(recorder.names)"
        )
        #expect(event.tabID == itemID)
        #expect(event.url == "https://files.example/report.pdf")
        #expect(event.fileName == destination?.lastPathComponent)
    }

    @Test("with no reporter attached, nothing is announced and nothing traps")
    func noReporterIsSilent() throws {
        let controller = BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        // The surface is removable (§9): a build with none must behave exactly as before.
        #expect(controller.eventReporter == nil)
        controller.openTab(url: URL(string: "https://example.com/"))
        controller.navigateActive(to: URL(string: "https://example.com/next")!)
    }
}
