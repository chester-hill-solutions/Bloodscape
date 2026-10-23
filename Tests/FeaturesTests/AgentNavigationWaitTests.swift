import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The agent's blocking wait — the piece that gives a **stdio** client the act loop, since a client on
/// the loopback port can be told a navigation finished over `GET /mcp` and a stdio client cannot be
/// told anything (`AGENT-SURFACE.md` §5).
///
/// The properties under test are the ones §5 asks for by name: the wait returns **evidence** with a
/// timestamp rather than a boolean, a budget reached is an **observation and not an error**, and the
/// scope rules are the same ones the acting verbs and the page read enforce (SR-2).
@MainActor
@Suite("Agent navigation wait")
struct AgentNavigationWaitTests {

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

    /// An agent-owned tab with a live browser, which is what a wait has to observe.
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

    @Test("a tab that is already settled returns at once, with evidence rather than a bare true")
    func alreadySettled() async throws {
        let (controller, engine) = makeController()
        let (itemID, _) = try agentTab(controller, engine)

        let observation = try await controller.agentWaitForNavigation(itemID: itemID, timeout: .seconds(1))

        #expect(observation.tabID == itemID)
        #expect(observation.isLoading == false)
        #expect(observation.timedOut == false, "nothing was waited for, so nothing timed out")
        #expect(observation.url == "https://agent.example/", "the stored address, since no page has reported yet")
        #expect(observation.observedAt <= Date())
    }

    @Test("the wait returns as soon as the load settles, reporting the page's own title")
    func returnsWhenSettled() async throws {
        let (controller, engine) = makeController()
        let (itemID, tab) = try agentTab(controller, engine)
        report(tab, url: "https://agent.example/loading", title: "Loading…", loading: true)

        async let waiting = controller.agentWaitForNavigation(itemID: itemID, timeout: .seconds(2))
        // Let the wait observe the loading state, then settle it — the only way to reproduce "the load
        // finished while a caller was waiting" without a real engine.
        try await Task.sleep(for: .milliseconds(80))
        report(tab, url: "https://agent.example/done", title: "Done", loading: false)

        let observation = try await waiting
        #expect(observation.isLoading == false)
        #expect(observation.timedOut == false)
        #expect(observation.title == "Done", "the page's own title, not the sidebar's stored label")
        #expect(observation.url == "https://agent.example/done")
    }

    /// §5's rule, stated as a test: a budget that runs out is **evidence**, not a thrown error. A caller
    /// that had to catch an exception to learn "still loading" would treat a slow page as a broken tool.
    @Test("a budget that runs out reports timed_out with the evidence, and does not throw")
    func budgetRunsOut() async throws {
        let (controller, engine) = makeController()
        let (itemID, tab) = try agentTab(controller, engine)
        report(tab, url: "https://agent.example/slow", title: "Slow", loading: true)

        let observation = try await controller.agentWaitForNavigation(itemID: itemID, timeout: .milliseconds(60))

        #expect(observation.timedOut, "the wait gave up rather than settling")
        #expect(observation.isLoading, "and the evidence says the tab was still loading — the two are not the same fact")
        #expect(observation.title == "Slow")
    }

    // MARK: Scope and shape — the same rules as the acting verbs

    @Test("an unknown id is refused before any waiting happens")
    func unknownID() async throws {
        let (controller, _) = makeController()
        let ghost = SidebarItemID(rawValue: "si_not-here")

        await #expect(throws: AgentNavigationWaitError.noSuchItem(ghost)) {
            _ = try await controller.agentWaitForNavigation(itemID: ghost, timeout: .milliseconds(10))
        }
    }

    /// A wait is a read of a tab, so it is scoped exactly as the acting verbs and the page read are
    /// (`SECURITY-REVIEW.md` SR-2): a session may not observe a tab it may not touch.
    @Test("a tab in the user's space is refused as not the session's")
    func foreignTab() async throws {
        let (controller, _) = makeController()
        let userTab = try #require(controller.activePane?.itemID)

        await #expect(throws: AgentNavigationWaitError.foreignItem(userTab)) {
            _ = try await controller.agentWaitForNavigation(itemID: userTab, timeout: .milliseconds(10))
        }
    }

    @Test("an easel is refused — it will never load anything to wait for")
    func notAPage() async throws {
        // Built by hand rather than through `make`, so an easel can be placed in the *agent's* space:
        // the refusal must be about the item's kind, not rescued by a space mismatch that would fail
        // the same call for the wrong reason.
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let easel = SidebarItem(content: .easel(EaselContent(title: "Scratch")))
        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        workspace.windows[0].spaces.append(
            Space(title: "Agent", profileID: agentProfile, unpinned: [agentTab, easel])
        )
        let controller = BrowserController(
            engine: FakeEngine(), workspace: workspace, windowID: workspace.windows[0].id
        )

        await #expect(throws: AgentNavigationWaitError.notATab(easel.id)) {
            _ = try await controller.agentWaitForNavigation(itemID: easel.id, timeout: .milliseconds(10))
        }
    }
}
