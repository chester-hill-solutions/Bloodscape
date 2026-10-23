import AppKit
import SwiftUI

/// Makes a click inside a pane's page activate that pane.
///
/// The SwiftUI gesture this replaces is still in the view — `.onTapGesture { controller.activate(pane:) }`
/// — and it **never fires**. That was observed rather than guessed: each pane hosts a CEF `NSView`, and
/// that view consumes mouse events, so a gesture attached to the SwiftUI wrapper around it is never
/// consulted. The click goes into the page and the pane you clicked does not become the active one, so
/// the sidebar highlight, the omnibox and every keyboard command stay pointed at whichever pane was
/// active before. A local event monitor sees the mouse regardless of which view claims it.
///
/// **The event is returned, not consumed** — the exact opposite of `EscapeToDismiss`, and deliberately.
/// A browser that swallowed mouse-down would be unusable; the requirement is to *notice* the click and
/// still let the page have it. Only the model's idea of which pane is active changes.
public struct ActivatePaneOnClick: ViewModifier {
    private let activate: (CGPoint, NSWindow?) -> Void

    /// The monitor token. `@State` so it goes away with the window, for the same reason
    /// `EscapeToDismiss` keeps one: a leaked monitor handles events for a window that no longer exists.
    @State private var monitor: Any?

    public init(activate: @escaping (CGPoint, NSWindow?) -> Void) {
        self.activate = activate
    }

    public func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                // Right-clicks too: a context menu opens *inside* a pane, and acting on a different
                // pane than the one you right-clicked would be the same bug wearing another button.
                monitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown]
                ) { event in
                    activate(event.locationInWindow, event.window)
                    return event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

public extension View {
    /// Makes a click anywhere inside a pane's page activate that pane, without swallowing the click.
    func activatePaneOnClick(_ activate: @escaping (CGPoint, NSWindow?) -> Void) -> some View {
        modifier(ActivatePaneOnClick(activate: activate))
    }
}

