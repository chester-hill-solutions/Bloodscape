import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Session-scoped reclaim of agent tabs (`AGENT-SURFACE.md` §8).
///
/// The host attributes a tab to the session that opened it; when the session ends, that session's
/// tabs close through the **same** path a person's close takes — so they are archived and undoable
/// rather than destroyed. These tests exercise the product half of that contract without CEF.
@MainActor
@Suite("Agent tab reclaim")
struct AgentReclaimTests {

    private func makeController() -> BrowserController {
        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    private func itemIDs(_ controller: BrowserController) -> [SidebarItemID] {
        controller.activeSpace?.allItems.map(\.id) ?? []
    }

    @Test("reclaim closes only the session's tabs, and archives them")
    func reclaimsOnlyThatSessionsTabs() throws {
        let controller = makeController()
        controller.openTab(url: URL(string: "https://a.example/")!)
        let ids = itemIDs(controller)
        try #require(ids.count == 2)

        controller.agentAttributeTab(ids[0], toSession: "s1")
        controller.agentAttributeTab(ids[1], toSession: "s2")

        controller.agentReclaimTabs(sessionID: "s1")

        #expect(itemIDs(controller) == [ids[1]], "the other session's tab is untouched")
        #expect(
            controller.workspace.archive.contains { $0.id == ids[0] },
            "closed through the person's path, so it is archived rather than destroyed"
        )
    }

    @Test("reclaim may close the last tab: the last-pane rule is about what the window shows")
    func reclaimsTheLastTab() {
        let controller = makeController()
        for id in itemIDs(controller) {
            controller.agentAttributeTab(id, toSession: "s1")
        }

        controller.agentReclaimTabs(sessionID: "s1")

        #expect(controller.panes.isEmpty, "a session may empty its own space")
    }

    @Test("reclaiming a session that opened nothing changes nothing")
    func unknownSessionIsANoOp() {
        let controller = makeController()
        let before = itemIDs(controller)

        controller.agentReclaimTabs(sessionID: "as_nobody")

        #expect(itemIDs(controller) == before)
    }

    @Test("a tab closed by any path loses its attribution, so a later reclaim cannot chase it")
    func closingForgetsTheAttribution() throws {
        let controller = makeController()
        controller.openTab(url: URL(string: "https://b.example/")!)
        let ids = itemIDs(controller)
        try #require(ids.count == 2)

        controller.agentAttributeTab(ids[1], toSession: "s1")
        controller.perform(CommandID("cmd.archiveTab"), target: ids[1])
        controller.agentReclaimTabs(sessionID: "s1")

        #expect(itemIDs(controller) == [ids[0]], "the reclaimed id no longer named a tab")
    }
}
