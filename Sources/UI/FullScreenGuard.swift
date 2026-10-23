import AppKit
import SwiftUI

/// Pins the AppKit window this view lands in to **non-fullscreenable**.
///
/// It exists for one measured reason. ⌃⌘F on this window destroys it — sampled at `1 → 2 → 0`
/// windows, never coming back — and macOS *persists* that state, so afterwards the app opens with no
/// window at all and the only cure is deleting
/// `~/Library/Saved Application State/com.cefswift.crabapp.savedState` by hand.
///
/// Disabling our own `cmd.toggleFullScreen` is necessary and not sufficient: SwiftUI's View menu
/// offers "Enter Full Screen" as well, and we cannot edit a menu we do not own. Taking the
/// *capability* off the window covers both — and it covers the next full-screen item somebody adds,
/// because AppKit validates those menu items against exactly this property, so they are drawn
/// disabled instead of quietly breaking the app.
///
/// `.fullScreenNone` and `.fullScreenPrimary` are documented as mutually exclusive, so the primary
/// flag is removed rather than merely outvoted.
public struct FullScreenGuard: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> NSView { ProbeView() }

    public func updateNSView(_ nsView: NSView, context: Context) {}

    /// The work happens on moving *into* a window, which is the first moment the window exists —
    /// `makeNSView` runs before that and would find `window == nil`.
    private final class ProbeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenNone)
        }

        /// Never take a click. It sits behind the whole UI, but a view that can be hit-tested is a
        /// view that can swallow a click meant for a page — and there is nothing here to click.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
