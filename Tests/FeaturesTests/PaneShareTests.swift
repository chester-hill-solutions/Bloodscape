import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The divider's write path: what a drag commits to the model, and — as importantly — what it does
/// not. The geometry itself lives in `PaneSizing` and is tested there; this is the controller half.
@MainActor
@Suite("Pane shares — the divider's write path")
struct PaneShareTests {

    /// Two panes, and **no store**: a test must not leave a `workspace.json` behind or read
    /// someone else's. The second pane comes from `openTab`, so there is also one undoable edit on
    /// the stack — which the last test below relies on.
    private func makeTwoPaneController() -> BrowserController {
        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        controller.openTab(url: nil)
        return controller
    }

    @Test("a divider write sets both panes' shares")
    func writingShares() throws {
        let controller = makeTwoPaneController()
        let panes = controller.panes
        #expect(panes.count == 2, "the premise: two panes, both dividing equally")
        #expect(panes.allSatisfy { $0.share == nil })

        controller.setPaneShares([panes[0].id: 1.5, panes[1].id: 0.5])

        let leading = try #require(controller.panes.first { $0.id == panes[0].id })
        let trailing = try #require(controller.panes.first { $0.id == panes[1].id })
        #expect(leading.share == 1.5)
        #expect(trailing.share == 0.5)
    }

    /// The decision, tested behaviourally rather than by reading the code: a share write leaves no
    /// undo entry, so ⌘Z after a drag undoes the tab you opened, not the resize.
    @Test("a share write is not an undo entry — ⌘Z still undoes the tab")
    func notUndoable() throws {
        let controller = makeTwoPaneController()
        let panes = controller.panes

        controller.setPaneShares([panes[0].id: 2.0, panes[1].id: 1.0])
        controller.perform(CommandID("cmd.undo"))

        #expect(controller.panes.count == 1,
                "the resize was never on the stack, so undo reached past it to the tab")
    }

    /// `nil` already *is* a weight of 1.0, so re-writing an equal split that way must not touch the
    /// model — otherwise a divider released where it started would churn the workspace file.
    @Test("re-writing an equal split as 1.0 over nil changes nothing")
    func equalSplitIsNotAnEdit() throws {
        let controller = makeTwoPaneController()
        let panes = controller.panes

        controller.setPaneShares([panes[0].id: 1.0, panes[1].id: 1.0])

        #expect(controller.panes.allSatisfy { $0.share == nil },
                "an equal split stays unrecorded, the way it started")
    }
}
