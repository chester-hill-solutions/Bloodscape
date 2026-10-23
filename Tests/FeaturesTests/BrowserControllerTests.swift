import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// W2: `Sources/Features` had no test target and no engine double, so the controller's mutating
/// path — the thing that actually changes a `Workspace` — could only be verified by hand. These
/// tests drive a real `BrowserController` against `FakeEngine`, which means the same code path the
/// app runs is exercised with the engine side recorded rather than rendered.
@MainActor
@Suite("BrowserController — driven against a fake engine")
struct BrowserControllerTests {

    /// A fresh controller on a bootstrapped workspace, with **no store**: nothing is persisted, so
    /// a test cannot leave a `workspace.json` behind or read someone else's.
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

    @Test("opening a tab mutates the workspace and adds a pane")
    func openingATabChangesTheWorkspace() throws {
        let (controller, _) = makeController()
        let spaceID = try #require(controller.activeSpace?.id)
        let panesBefore = controller.panes.count
        let itemsBefore = try #require(controller.workspace.space(spaceID)?.unpinned.count)

        controller.openTab(url: URL(string: "https://example.com"))

        #expect(controller.panes.count == panesBefore + 1, "a tab must be shown, not merely listed")
        #expect(controller.workspace.space(spaceID)?.unpinned.count == itemsBefore + 1)
        #expect(controller.activePane != nil, "a new tab becomes the active pane")
    }

    /// The proof that the engine is *injected* rather than reached through a global: the commands
    /// the controller executes land on the fake tab, which records them.
    @Test("the controller drives the injected engine tab")
    func theControllerDrivesTheInjectedTab() throws {
        let (controller, engine) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let url = try #require(URL(string: "https://example.com"))

        // Create the browser the way the pane's host view does, then observe what commands do to it.
        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)
        let tab = try #require(engine.createdTabs.first)

        controller.navigate(itemID: itemID, to: url)
        #expect(tab.calls.contains(.load(url)))

        controller.perform(CommandID("cmd.reload"), target: itemID)
        #expect(tab.calls.contains(.reload(ignoringCache: false)))

        controller.perform(CommandID("cmd.zoomIn"))
        #expect(tab.calls.contains(.setZoom(0.25)))
    }

    @Test("undo restores the workspace a mutation changed")
    func undoRestoresThePreviousState() throws {
        let (controller, _) = makeController()
        let spaceID = try #require(controller.activeSpace?.id)
        let panesBefore = controller.panes.count
        let itemsBefore = try #require(controller.workspace.space(spaceID)?.unpinned.count)

        controller.openTab(url: URL(string: "https://example.com"))
        #expect(controller.commandContext.canUndo, "the edit must be on the stack to be undone")

        controller.perform(CommandID("cmd.undo"))

        #expect(controller.panes.count == panesBefore)
        #expect(controller.workspace.space(spaceID)?.unpinned.count == itemsBefore)
        #expect(controller.workspace.archive.isEmpty,
                "undoing a new tab must leave no archive entry — otherwise every undo fills it")
        #expect(controller.commandContext.canRedo, "an undone edit must be redoable")
    }

    /// Closing is the operation that touches *both* the workspace and the engine, so it is the
    /// one that fails hardest when they drift: a stale `tabsByItem` entry would address a closed
    /// browser. It is also the case undo must reverse in full.
    @Test("archiving a tab closes its engine tab, and undo brings both back")
    func archivingATabClosesTheEngineTabAndUndoRestoresIt() throws {
        let (controller, engine) = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)
        let tab = try #require(engine.createdTabs.first)
        controller.openTab(url: URL(string: "https://example.com"))
        let panesBefore = controller.panes.count

        controller.perform(CommandID("cmd.archiveTab"), target: itemID)

        #expect(tab.calls.contains(.close), "the browser goes with the pane")
        #expect(controller.panes.count == panesBefore - 1)
        #expect(controller.workspace.archive.count == 1, "closing must archive, not destroy")

        controller.perform(CommandID("cmd.undo"))

        #expect(controller.panes.count == panesBefore)
        #expect(controller.workspace.archive.isEmpty, "undo must drop the archive entry it created")
    }
}
