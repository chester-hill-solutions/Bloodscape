import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// `close_tab` closes a tab **in its own space**, not only in the space the window happens to show.
///
/// This is a regression suite for a real defect found by using the surface rather than reading it: an
/// agent's tabs live in the agent's space, which nothing displays, and the close path resolved its pane
/// through `panes` — the **active** space's panes. So `close_tab` failed for exactly the tabs an agent
/// can own, and the only workaround, switching the window to the agent's space first, is the intrusion
/// `AGENT-SURFACE.md` §8 exists to prevent. The common case — open one tab, do something, close it —
/// failed twice over, because the agent's space holds a single pane and the last-pane rule then bit too.
@MainActor
@Suite("Agent close_tab — the tab's own space, not the window's")
struct AgentCloseTabTests {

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

    @Test("an agent closes the only tab it opened, while the user's space stays on screen")
    func closesItsOwnTabWithoutSwitchingTheView() throws {
        let (controller, engine) = makeController()
        let agentSpace = try #require(controller.agentSpaceID)
        let userSpace = try #require(controller.activeSpace?.id)
        let userPanesBefore = controller.panes.count

        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)
        let tab = try #require(engine.createdTabs.last, "agentOpenTab gives the tab a browser")

        try controller.agentCloseTab(itemID: created)

        #expect(controller.activeSpace?.id == userSpace, "the window must not be dragged to the agent's space")
        #expect(controller.panes.count == userPanesBefore, "and the user's panes are untouched")
        #expect(
            controller.workspace.space(agentSpace)?.allItems.isEmpty == true,
            "the agent's own space is empty now — the model allows a space with zero panes"
        )
        #expect(tab.calls.contains(.close), "the engine browser must be closed, not left alive")
        #expect(controller.workspace.item(created) == nil, "and the tab is archived out of the sidebar")
    }

    /// Archiving is reversible, and that is the whole reason an agent's `close_tab` needs no
    /// confirmation prompt (`AGENT-SURFACE.md` §6: L3 is for the irreversible).
    @Test("undo brings the closed tab back into the agent's space")
    func undoRestoresTheTab() throws {
        let (controller, _) = makeController()
        let agentSpace = try #require(controller.agentSpaceID)
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)

        try controller.agentCloseTab(itemID: created)
        #expect(controller.workspace.space(agentSpace)?.allItems.isEmpty == true)

        controller.perform(CommandID("cmd.undo"))

        let restored = try #require(controller.workspace.item(created), "undo must bring the entry back")
        #expect(controller.workspace.spaceContaining(item: restored.id)?.id == agentSpace,
                "and it must come back to the space it left, not to whatever is active")
    }

    /// The rule is not abolished, only scoped: it is a *display* rule, so a space the window is actually
    /// showing still cannot be emptied. Widening the fix would have been the easy mistake.
    @Test("the last-pane rule still binds the space the window is showing")
    func lastPaneRuleHoldsForTheShownSpace() throws {
        let (controller, _) = makeController()
        let agentSpace = try #require(controller.agentSpaceID)
        let first = try controller.agentOpenTab(url: URL(string: "https://agent.example/one"), spaceID: nil)
        let second = try controller.agentOpenTab(url: URL(string: "https://agent.example/two"), spaceID: nil)

        // Make the agent's space the one on screen, so it stops being background.
        controller.select(space: agentSpace)
        try controller.agentCloseTab(itemID: first)

        #expect(throws: AgentActionError.lastTab) {
            try controller.agentCloseTab(itemID: second)
        }
    }

    /// And the guard the other way: a tab that is not the agent's at all is still refused, so the fix
    /// did not turn `close_tab` into a way to close the user's tabs.
    @Test("closing a tab in the user's space is still refused as not the session's")
    func stillRefusesTheUsersTab() throws {
        let (controller, _) = makeController()
        let userTab = try #require(controller.activePane?.itemID)

        #expect(throws: AgentActionError.foreignItem(userTab)) {
            try controller.agentCloseTab(itemID: userTab)
        }
    }
}
