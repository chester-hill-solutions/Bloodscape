import AppKit
import BaseKit
import Foundation
import SwiftUI
import Testing

@testable import Features

/// A custom pane width must change what is **rendered**, not just what the tool reports.
///
/// The failure mode this pins is compile-clean and render-wrong (the D1 lane's R9): the view reads
/// the pane's effective width through exactly one accessor, and a renderer that still read the
/// preset would put `width_px: 900` on the wire while painting the preset's width. So the test
/// hosts the real view hierarchy, measures the mounted page's actual width, and asks for 900 next
/// to a 1024 preset — the two are only distinguishable if the override reached the renderer.
@MainActor
@Suite("Custom pane width rendering")
struct PaneViewportWidthTests {

    /// A fresh controller on a bootstrapped workspace, with **no store**: nothing is persisted, so
    /// the test cannot leave a `workspace.json` behind or read someone else's.
    private func makeController() -> BrowserController {
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    @Test("a custom width changes the rendered page width, and clearing it restores the preset")
    func customWidthChangesWhatIsRendered() async throws {
        let controller = makeController()
        controller.openTab(url: URL(string: "https://render.example"))
        let paneID = try #require(controller.activePane?.id)
        let itemID = try #require(controller.activePane?.itemID)

        // The hosting idiom from `PaneFocusTests`: a borderless window that is never shown still
        // mounts the view tree, and `EngineWebView` creates the tab on `viewDidMoveToWindow`.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 650),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosted = NSHostingView(rootView: BrowserRootView(controller: controller))
        hosted.frame = CGRect(x: 0, y: 0, width: 1280, height: 650)
        window.contentView = hosted

        /// Waits until the mounted page is laying out at `expected` points — not merely "non-zero",
        /// because the width a stale layout still shows is exactly the bug this suite exists to
        /// catch, and a first-nonzero read would confirm it instead of failing.
        func settle(expected: Double) async throws {
            // A test-harness wait, not a product bound: concurrent suites on the 4-core CI runner
            // can starve this loop. The render itself should settle in a few frames when idle.
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while ContinuousClock.now < deadline {
                hosted.layoutSubtreeIfNeeded()
                if let tab = controller.tab(for: itemID), tab.view.window != nil,
                   abs(Double(tab.view.bounds.width) - expected) < 0.5 { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            hosted.layoutSubtreeIfNeeded()
            let width = controller.tab(for: itemID).map { Double($0.view.bounds.width) } ?? 0
            Issue.record("the pane never rendered at \(expected) points (last measured: \(width))")
        }

        controller.setPaneWidth(.wide1024, for: paneID)
        try await settle(expected: 1024)

        controller.setPaneWidth(.wide1024, customWidth: 900, for: paneID)
        try await settle(expected: 900)

        controller.setPaneWidth(.wide1024, for: paneID)
        try await settle(expected: 1024)
    }
}
