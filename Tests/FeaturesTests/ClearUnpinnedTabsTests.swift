import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// "Tidy must be reversible." Clearing the unpinned section is destructive, so it goes through the
/// same undo stack as closing a tab — and it takes the tabs' browsers with it.
@MainActor
@Suite("Clear unpinned tabs")
struct ClearUnpinnedTabsTests {

    /// A fresh controller on a bootstrapped workspace, with **no store**, so a test cannot leave a
    /// `workspace.json` behind.
    private func makeController() -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return (controller, engine)
    }

    @Test("clearing archives the unpinned tabs and closes their browsers, and ⌘Z brings both back")
    func clearingIsUndoable() throws {
        let (controller, engine) = makeController()
        let firstID = try #require(controller.activePane?.itemID)
        _ = controller.makeTab(for: firstID, in: NSView(), bounds: .zero)
        controller.openTab(url: URL(string: "https://second.example"))
        let secondID = try #require(controller.activePane?.itemID)
        _ = controller.makeTab(for: secondID, in: NSView(), bounds: .zero)

        let spaceID = try #require(controller.activeSpace?.id)
        let unpinnedBefore = try #require(controller.workspace.space(spaceID)?.unpinned.count)
        let panesBefore = controller.panes.count
        #expect(engine.createdTabs.count == 2, "each tab was given a browser")

        controller.perform(CommandID("cmd.clearUnpinnedTabs"))

        #expect(controller.workspace.space(spaceID)?.unpinned.isEmpty == true)
        #expect(controller.commandContext.canUndo, "the clear must be on the undo stack")
        #expect(engine.createdTabs.allSatisfy { $0.calls.contains(.close) },
                "a cleared tab's browser goes with it")

        controller.perform(CommandID("cmd.undo"))

        #expect(controller.workspace.space(spaceID)?.unpinned.count == unpinnedBefore)
        #expect(controller.panes.count == panesBefore, "the panes showing them come back too")
        #expect(controller.workspace.archive.isEmpty, "undo drops the archive entries the clear created")
    }

    @Test("clearing leaves pinned tabs alone")
    func pinnedTabsSurvive() throws {
        let (controller, _) = makeController()
        controller.openTab(url: URL(string: "https://pinned.example"))
        let pinnedID = try #require(controller.activePane?.itemID)
        controller.perform(CommandID("cmd.pinTab"), target: pinnedID)
        let spaceID = try #require(controller.activeSpace?.id)

        controller.perform(CommandID("cmd.clearUnpinnedTabs"))

        #expect(controller.workspace.space(spaceID)?.pinned.map(\.id) == [pinnedID])
    }

    /// A clear with nothing to clear says so and changes nothing — a no-op must not enter the
    /// history, or ⌘Z would offer to undo a tidy that never happened.
    @Test("clearing nothing is a no-op")
    func clearingNothingIsANoOp() {
        let profileID = EngineProfileID.mint()
        var space = Space(title: "S", profileID: profileID)
        space.append(
            SidebarItem(content: .tab(TabContent(url: URL(string: "https://pinned.example")))),
            to: .pinned
        )
        let workspace = Workspace(
            profiles: [Profile(id: profileID, name: "Default")],
            windows: [Window(spaces: [space])]
        )
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )

        controller.perform(CommandID("cmd.clearUnpinnedTabs"))

        #expect(controller.commandContext.canUndo == false, "nothing happened, so nothing is on the stack")
        #expect(controller.statusMessage?.contains("No unpinned") == true)
    }
}
