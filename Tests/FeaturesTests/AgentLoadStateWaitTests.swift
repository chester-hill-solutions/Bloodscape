import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The agent's load-state wait: the *current-state* question, over the only two states the engine reports.
///
/// It shares the navigation wait's poll of `live(itemID)` and its "a budget running out is an observation"
/// discipline; what it adds is a predicate a caller chooses (`settled` or `loading`) and the state it
/// *observed* rather than a navigation it assumed happened.
@MainActor
@Suite("Agent load-state wait")
struct AgentLoadStateWaitTests {

    private func makeController() -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine,
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        return (controller, engine)
    }

    private func agentTab(_ controller: BrowserController, _ engine: FakeEngine) throws -> (SidebarItemID, FakeEngineTab) {
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)
        let tab = try #require(engine.createdTabs.last, "agentOpenTab must give the tab a browser")
        return (created, tab)
    }

    private func report(_ tab: FakeEngineTab, url: String, title: String, loading: Bool) {
        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(url: URL(string: url), title: title, isLoading: loading)
        )
    }

    @Test("waiting for settled on a tab that is already settled returns at once, with evidence")
    func alreadySettled() async throws {
        let (controller, engine) = makeController()
        let (itemID, _) = try agentTab(controller, engine)

        let observation = try await controller.agentWaitForLoadState(itemID: itemID, state: .settled, timeout: .seconds(1))

        #expect(observation.requestedState == .settled)
        #expect(observation.observedState == .settled)
        #expect(observation.timedOut == false)
        #expect(observation.url == "https://agent.example/", "the stored address, since no page has reported yet")
    }

    /// The distinction from `wait_for_navigation` made concrete: this waits for the tab to *be* in a state,
    /// including `loading`, which the navigation wait has no way to express.
    @Test("waiting for loading returns as soon as the tab starts loading")
    func waitsForLoading() async throws {
        let (controller, engine) = makeController()
        let (itemID, tab) = try agentTab(controller, engine)

        async let waiting = controller.agentWaitForLoadState(itemID: itemID, state: .loading, timeout: .seconds(2))
        try await Task.sleep(for: .milliseconds(60))
        report(tab, url: "https://agent.example/x", title: "Loading", loading: true)

        let observation = try await waiting
        #expect(observation.requestedState == .loading)
        #expect(observation.observedState == .loading)
        #expect(observation.timedOut == false)
        #expect(observation.title == "Loading", "the page's own title, not the sidebar's stored label")
    }

    /// §5's rule again: a budget running out is **evidence** with the observed state, never a throw.
    @Test("a budget that runs out reports the observed state and timed_out, and does not throw")
    func budgetRunsOut() async throws {
        let (controller, engine) = makeController()
        let (itemID, tab) = try agentTab(controller, engine)
        report(tab, url: "https://agent.example/slow", title: "Slow", loading: true)

        let observation = try await controller.agentWaitForLoadState(
            itemID: itemID, state: .settled, timeout: .milliseconds(60)
        )

        #expect(observation.timedOut, "the wait gave up rather than settling")
        #expect(observation.observedState == .loading, "and the evidence says the tab was still loading")
        #expect(observation.requestedState == .settled)
    }

    @Test("a tab in the user's space is refused as not the session's (SR-2)")
    func foreignTab() async throws {
        let (controller, _) = makeController()
        let userTab = try #require(controller.activePane?.itemID)

        await #expect(throws: AgentWaitError.foreignItem(userTab)) {
            _ = try await controller.agentWaitForLoadState(itemID: userTab, state: .settled, timeout: .milliseconds(10))
        }
    }

    @Test("an unknown id is refused before any waiting happens")
    func unknownID() async throws {
        let (controller, _) = makeController()
        let ghost = SidebarItemID(rawValue: "si_not-here")

        await #expect(throws: AgentWaitError.noSuchItem(ghost)) {
            _ = try await controller.agentWaitForLoadState(itemID: ghost, state: .settled, timeout: .milliseconds(10))
        }
    }
}
