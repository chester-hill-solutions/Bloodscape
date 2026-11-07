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
///
/// Reclaim must never change what the person is looking at, and the two rules that make that true
/// are the point of this suite: attribution only ever accepts a tab in the agent's own space, and
/// reclaim skips the pane the active space is showing even though it may empty the agent's
/// background space.
@MainActor
@Suite("Agent tab reclaim")
struct AgentReclaimTests {

    private struct Harness {
        var controller: BrowserController
        var agentSpace: SpaceID
    }

    /// A controller with the real agent surface — profile and space — because attribution and
    /// reclaim are both scoped to that space. `BrowserController.make` is the production path that
    /// creates it, so the tests exercise the same boundary the app does.
    private func makeController() throws -> Harness {
        let controller = BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        return Harness(controller: controller, agentSpace: try #require(controller.agentSpaceID))
    }

    private func itemIDs(_ controller: BrowserController, in spaceID: SpaceID) -> [SidebarItemID] {
        controller.workspace.space(spaceID)?.allItems.map(\.id) ?? []
    }

    @Test("reclaim closes only the session's agent tabs, and archives them")
    func reclaimsOnlyThatSessionsTabs() throws {
        let harness = try makeController()
        let controller = harness.controller
        let userItems = itemIDs(controller, in: try #require(controller.activeSpace?.id))

        let first = try controller.agentOpenTab(url: URL(string: "https://a.example/")!, spaceID: nil)
        let second = try controller.agentOpenTab(url: URL(string: "https://b.example/")!, spaceID: nil)

        controller.agentAttributeTab(first, toSession: "s1")
        controller.agentAttributeTab(second, toSession: "s2")

        controller.agentReclaimTabs(sessionID: "s1")

        #expect(
            itemIDs(controller, in: harness.agentSpace) == [second],
            "the other session's tab is untouched"
        )
        #expect(
            controller.workspace.archive.contains { $0.id == first },
            "closed through the person's path, so it is archived rather than destroyed"
        )
        #expect(
            itemIDs(controller, in: try #require(controller.activeSpace?.id)) == userItems,
            "the person's space is not the agent's to reclaim"
        )
    }

    @Test("reclaim may empty the agent's own background space")
    func reclaimsTheLastAgentTab() throws {
        let harness = try makeController()
        let controller = harness.controller
        let userSpace = try #require(controller.activeSpace?.id)
        #expect(userSpace != harness.agentSpace, "the agent's space must be the background one here")

        let only = try controller.agentOpenTab(url: URL(string: "https://a.example/")!, spaceID: nil)
        controller.agentAttributeTab(only, toSession: "s1")

        controller.agentReclaimTabs(sessionID: "s1")

        #expect(
            controller.workspace.space(harness.agentSpace)?.allItems.isEmpty == true,
            "a session may empty its own background space"
        )
        #expect(
            controller.workspace.space(harness.agentSpace)?.content.isEmpty == true,
            "the model allows a space with zero panes, and nothing is looking at it"
        )
        #expect(controller.activeSpace?.id == userSpace)
        #expect(controller.panes.count == 1, "the person's pane is untouched")
    }

    /// The boundary fix (`G9`): attribution is what makes reclaim able to close a tab, so a tab in
    /// the person's space can never be attributed in the first place.
    @Test("attributing a user-space tab is a no-op, so reclaim cannot close it")
    func cannotAttributeTheUsersTab() throws {
        let harness = try makeController()
        let controller = harness.controller

        let firstUser = try #require(controller.activePane?.itemID)
        controller.openTab(url: URL(string: "https://user.example/")!)
        let secondUser = try #require(controller.activePane?.itemID)
        let panesBefore = controller.panes.map(\.id)

        // The tab the person is **not** looking at, so the last-pane rule cannot be what saves it.
        controller.agentAttributeTab(firstUser, toSession: "s1")

        // And an agent tab in the same session, so a surviving user tab proves attribution was
        // refused rather than reclaim never having run.
        let agentTab = try controller.agentOpenTab(url: URL(string: "https://a.example/")!, spaceID: nil)
        controller.agentAttributeTab(agentTab, toSession: "s1")

        controller.agentReclaimTabs(sessionID: "s1")

        #expect(controller.workspace.item(firstUser) != nil, "a user-space tab can never be attributed")
        #expect(controller.workspace.item(secondUser) != nil)
        #expect(controller.panes.map(\.id) == panesBefore, "and its pane is intact")
        #expect(
            controller.workspace.item(agentTab) == nil,
            "the reclaim did run; only the agent's own tab went"
        )
    }

    /// The invariant, stated as a test: a session ending is not a person action, so it must not
    /// move the view — even when the agent's space is the one on screen.
    @Test("with the agent space active, reclaim leaves the shown pane alone")
    func reclaimSkipsTheActivePane() throws {
        let harness = try makeController()
        let controller = harness.controller

        let background = try controller.agentOpenTab(url: URL(string: "https://a.example/")!, spaceID: nil)
        let onScreen = try controller.agentOpenTab(url: URL(string: "https://b.example/")!, spaceID: nil)
        controller.select(space: harness.agentSpace)

        let shownPane = try #require(
            controller.workspace.space(harness.agentSpace)?.content.first { $0.itemID == onScreen }?.id
        )
        #expect(
            controller.workspace.space(harness.agentSpace)?.activePaneID == shownPane,
            "the premise: the attributed tab is the pane the person is looking at"
        )

        controller.agentAttributeTab(background, toSession: "s1")
        controller.agentAttributeTab(onScreen, toSession: "s1")

        controller.agentReclaimTabs(sessionID: "s1")

        let after = try #require(controller.workspace.space(harness.agentSpace))
        #expect(
            after.content.map(\.itemID) == [onScreen],
            "the pane the person is looking at is untouched; the background pane still reclaims"
        )
        #expect(after.activePaneID == shownPane, "and the space still shows it")
        #expect(controller.workspace.item(onScreen) != nil)
        #expect(controller.workspace.item(background) == nil)
    }

    /// Taking a tab over is the person saying "this one is mine". A session ending must respect that
    /// even though the tab would otherwise be reclaimable.
    @Test("reclaim never closes a tab the person has taken over")
    func keepsPersonControlledTabs() throws {
        let harness = try makeController()
        let controller = harness.controller

        let kept = try controller.agentOpenTab(url: URL(string: "https://kept.example/")!, spaceID: nil)
        let plain = try controller.agentOpenTab(url: URL(string: "https://plain.example/")!, spaceID: nil)
        controller.agentAttributeTab(kept, toSession: "s1")
        controller.agentAttributeTab(plain, toSession: "s1")

        controller.takeOverTab(kept)
        controller.agentReclaimTabs(sessionID: "s1")

        #expect(controller.workspace.item(kept) != nil, "the tab the person took is not the session's to close")
        #expect(controller.cooperationLabel(for: kept) == "You control")
        #expect(controller.workspace.item(plain) == nil, "and the rest of the session still reclaims")
    }

    @Test("reclaiming a session that opened nothing changes nothing")
    func unknownSessionIsANoOp() throws {        let harness = try makeController()
        let controller = harness.controller
        let opened = try controller.agentOpenTab(url: URL(string: "https://a.example/")!, spaceID: nil)
        let before = itemIDs(controller, in: harness.agentSpace)

        controller.agentReclaimTabs(sessionID: "as_nobody")

        #expect(itemIDs(controller, in: harness.agentSpace) == before)
        #expect(controller.workspace.item(opened) != nil)
    }

    @Test("a tab closed by any path loses its attribution, so a later reclaim cannot chase it")
    func closingForgetsTheAttribution() throws {
        let harness = try makeController()
        let controller = harness.controller

        let first = try controller.agentOpenTab(url: URL(string: "https://a.example/")!, spaceID: nil)
        let second = try controller.agentOpenTab(url: URL(string: "https://b.example/")!, spaceID: nil)
        controller.agentAttributeTab(first, toSession: "s1")

        try controller.agentCloseTab(itemID: first)
        controller.perform(CommandID("cmd.undo"))
        #expect(
            controller.workspace.item(first) != nil,
            "undo restores the tab under the same id, which is what makes stale attribution dangerous"
        )

        controller.agentReclaimTabs(sessionID: "s1")

        #expect(
            controller.workspace.item(first) != nil,
            "the close cleared the attribution, so reclaim must not close the restored tab"
        )
        #expect(controller.workspace.item(second) != nil)
    }
}
