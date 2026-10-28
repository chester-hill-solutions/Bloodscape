import AppKit
import SwiftUI

/// Reports the AppKit window this view lands in, once it exists.
///
/// The controller needs the window for commands whose subject is *the window* — full screen is the
/// one that matters today. `NSApp.keyWindow` is not a substitute: a panel or the status item can be
/// key while the person invokes a window command, and acting on that window is a different act.
///
/// The view never takes a click. It sits behind the UI, so a hit-testable view here would swallow a
/// click meant for a page.
public struct WindowAccessor: NSViewRepresentable {
    private let onChange: @MainActor (NSWindow?) -> Void

    public init(onChange: @escaping @MainActor (NSWindow?) -> Void) {
        self.onChange = onChange
    }

    public func makeNSView(context: Context) -> NSView {
        ProbeView(onChange: onChange)
    }

    public func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ProbeView: NSView {
        private let onChange: @MainActor (NSWindow?) -> Void

        init(onChange: @escaping @MainActor (NSWindow?) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            autoresizingMask = [.width, .height]
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        /// The work happens on moving *into* a window, which is the first moment there is one —
        /// `makeNSView` runs before that and would report `nil` for every launch.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onChange(window)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
