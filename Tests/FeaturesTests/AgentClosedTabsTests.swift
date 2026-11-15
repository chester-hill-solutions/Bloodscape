import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The Agent section's two choices for a tab an agent closed: restore it now, or archive it on purpose.
///
/// The distinction is the product rule, not a detail: an agent-space close is in-memory undo material,
/// and the persisted archive is workspace state the private agent space deliberately stays out of.
/// These tests pin both halves of that sentence.
@MainActor
@Suite("Agent-closed tabs — restore and archive from the Agent section")
struct AgentClosedTabsTests {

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

    private func close(_ itemID: SidebarItemID, session: String, on controller: BrowserController) throws {
        try AgentOperationContext.$current.withValue(
            AgentOperationContext(sessionID: session, tool: "close_tab")
        ) {
            try controller.agentCloseTab(itemID: itemID)
        }
    }

    @Test("a close is visible to the section, and only to the session that made it")
    func closeIsScopedToItsSession() throws {
        let (controller, _) = makeController()
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/one"), spaceID: nil)

        try close(created, session: "as_a", on: controller)

        #expect(controller.closedAgentTabs(for: "as_a").map(\.id) == [created])
        #expect(controller.closedAgentTabs(for: "as_b").isEmpty)
        #expect(controller.workspace.item(created) == nil)
    }

    @Test("restoring one row leaves the other closed rows alone")
    func restoresThePointedAtRow() throws {
        let (controller, _) = makeController()
        let first = try controller.agentOpenTab(url: URL(string: "https://agent.example/first"), spaceID: nil)
        let second = try controller.agentOpenTab(url: URL(string: "https://agent.example/second"), spaceID: nil)
        try close(first, session: "as_a", on: controller)
        try close(second, session: "as_a", on: controller)

        #expect(controller.restoreAgentClosedTab(first, sessionID: "as_a"))

        // The restore lands in the restoring session's own space (named by it), not the shared
        // bootstrap space, and the other row's restore-ability is untouched.
        let restoredSpace = try #require(controller.workspace.spaceContaining(item: first))
        #expect(restoredSpace.title == "Agent")
        let sharedSpace = try #require(controller.agentSpaceID)
        #expect(restoredSpace.id != sharedSpace, "a session's restore lands in its own space")
        #expect(controller.closedAgentTabs(for: "as_a").map(\.id) == [second])
        #expect(!controller.workspace.archive.contains { $0.id == first },
                "a restored tab must not also remain in the archive")
        #expect(controller.workspace.archive.contains { $0.id == second },
                "and the row that was not restored keeps its archive entry")
    }

    @Test("archiving removes the row and writes the tab to the persisted archive")
    func archivesOnPurpose() throws {
        let (controller, engine) = makeController()
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/archive"), spaceID: nil)
        try close(created, session: "as_a", on: controller)

        controller.archiveAgentClosedTab(created, sessionID: "as_a")

        #expect(controller.closedAgentTabs(for: "as_a").isEmpty)
        #expect(controller.workspace.archive.map(\.item.id) == [created])
        #expect(controller.workspace.archive.first?.item.engineTabID == nil,
                "a stale browser handle must not be persisted with the archive entry")
        #expect(engine.createdTabs.last?.calls.contains(.close) == true,
                "archiving is not reopening; the browser stays closed")
    }

    @Test("the latest tab control uses the last activity entry with a target")
    func latestTabUsesTheLastTargetedEntry() throws {
        let (controller, _) = makeController()
        let tab = try #require(controller.activePane?.itemID)

        controller.agentDidEnd(AgentActivityEntry(
            at: Date(timeIntervalSince1970: 10),
            tool: "click",
            targetItemIDs: [tab],
            sessionID: "as_a",
            outcome: .allowed
        ))
        controller.agentDidEnd(AgentActivityEntry(
            at: Date(timeIntervalSince1970: 20),
            tool: "get_page_text",
            targetItemIDs: [],
            sessionID: "as_a",
            outcome: .allowed
        ))

        #expect(controller.latestAgentActivityItemID(sessionID: "as_a") == tab)
        #expect(controller.latestAgentActivityItemID(sessionID: "as_b") == nil)
    }

    @Test("a disconnected session keeps its closed rows and its label")
    func disconnectedSessionRetainsRows() throws {
        let (controller, _) = makeController()
        let profileID = try #require(controller.workspace.profiles.first).id
        controller.agentDidOpenSession(AgentSessionInfo(
            id: "as_a", name: "Claude", profileID: profileID
        ))
        let created = try controller.agentOpenTab(url: URL(string: "https://agent.example/offline"), spaceID: nil)
        try close(created, session: "as_a", on: controller)

        controller.agentDidCloseSession(id: "as_a")

        #expect(controller.closedAgentTabSessionIDs.contains("as_a"))
        #expect(controller.agentSessionName(for: "as_a") == "Claude")
        #expect(controller.closedAgentTabs(for: "as_a").map(\.id) == [created])
    }

    @Test("clicking an agent opens the panel focused on that session, and closing clears the focus")
    func opensFocusedActivity() {
        let (controller, _) = makeController()

        controller.openAgentActivity(for: "as_a")

        #expect(controller.isAgentWorkPresented)
        #expect(controller.agentActivityFocusSessionID == "as_a")
        #expect(controller.personTurns.draftSessionID == "as_a")

        controller.closeAgentWorkPanel()
        #expect(controller.agentActivityFocusSessionID == nil)
        #expect(!controller.isAgentWorkPresented)
    }
}
