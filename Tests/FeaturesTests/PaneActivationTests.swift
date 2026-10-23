import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Clicking into a pane's page must make **that** pane the active one.
///
/// The regression this locks down is unusual: a gesture for it was already written —
/// `.onTapGesture { controller.activate(pane:) }` in the pane view — and it never ran, because the CEF
/// `NSView` inside the pane consumes mouse events and SwiftUI never sees the click. So the sidebar
/// highlight, the omnibox and every keyboard command kept pointing at whichever pane had been active
/// before, while the person clicked somewhere else entirely.
///
/// The fix moved the decision above AppKit's dispatch. This test drives that decision directly rather
/// than through the monitor: two panes whose engine views sit in a real window at known frames, and a
/// point inside the second one.
@MainActor
@Suite("Pane activation by click")
struct PaneActivationTests {

    private func makeController() -> BrowserController {
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    /// Two panes side by side in a real window, with each pane's engine view actually *in* that window —
    /// which is the precondition the hit test reads (`view.window === window`).
    private func makeSplitController() throws -> (BrowserController, NSWindow) {
        let controller = makeController()
        // The split is what makes "which pane is active" a question at all.
        controller.openTab(url: nil)
        try #require(controller.panes.count == 2)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        for (index, pane) in controller.panes.enumerated() {
            let container = NSView(frame: NSRect(x: index * 500, y: 0, width: 500, height: 600))
            window.contentView?.addSubview(container)
            let tab = controller.makeTab(for: pane.itemID, in: container, bounds: container.bounds)
            // The real engine inserts its view into the container; the fake records but does not, so a
            // test that wants a hit test has to place it — and placing it is honest, because a real pane
            // always has its view on screen.
            if let view = tab?.view, view.superview == nil {
                view.frame = container.bounds
                container.addSubview(view)
            }
        }
        return (controller, window)
    }

    @Test("a click inside a pane's page makes that pane active")
    func clickActivatesTheClickedPane() throws {
        let (controller, window) = try makeSplitController()
        let first = try #require(controller.panes.first)
        let second = try #require(controller.panes.last)

        controller.activate(pane: first.id)
        #expect(controller.activePane?.id == first.id)

        // A point inside the *second* pane's half of the window.
        controller.activatePane(at: CGPoint(x: 750, y: 300), in: window)
        #expect(
            controller.activePane?.id == second.id,
            "the pane that was clicked must be the pane that becomes active"
        )
    }

    @Test("a click in the pane that is already active changes nothing")
    func clickingTheActivePaneIsANoOp() throws {
        let (controller, window) = try makeSplitController()
        let first = try #require(controller.panes.first)
        controller.activate(pane: first.id)
        controller.omniboxText = "untouched"

        controller.activatePane(at: CGPoint(x: 250, y: 300), in: window)

        #expect(controller.activePane?.id == first.id)
        // The omnibox is rewritten when the active pane changes. Leaving it alone here is the point:
        // an ordinary click in the pane you are using must not fight you for the address bar.
        #expect(controller.omniboxText == "untouched", "a no-op click must not rewrite the omnibox")
    }

    @Test("a click that lands in no pane is ignored")
    func aClickOutsideEveryPaneIsIgnored() throws {
        let (controller, window) = try makeSplitController()
        let first = try #require(controller.panes.first)
        controller.activate(pane: first.id)

        // The sidebar is to the right of both panes here; a click there is not a pane click.
        controller.activatePane(at: CGPoint(x: 1200, y: 300), in: window)
        #expect(controller.activePane?.id == first.id)
    }

    @Test("with a single pane, and with no window, the hit test declines")
    func degenerateCasesDecline() throws {
        let controller = makeController()
        #expect(controller.panes.count == 1)
        let only = try #require(controller.panes.first)

        // With one pane there is nothing to activate, so the work is skipped entirely.
        controller.activatePane(at: CGPoint(x: 10, y: 10), in: NSWindow())
        #expect(controller.activePane?.id == only.id)

        let (split, _) = try makeSplitController()
        let active = try #require(split.activePane?.id)
        // No window means no coordinate space to hit-test in; it must not crash or guess.
        split.activatePane(at: CGPoint(x: 750, y: 300), in: nil)
        #expect(split.activePane?.id == active)
    }
}
