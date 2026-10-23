import AppKit
import SwiftUI

/// Closes whatever overlay is open when Escape is pressed, wherever the keyboard focus happens to be.
///
/// The obvious implementation — `.keyboardShortcut(.escape)` on the overlay's own Done button — does
/// **not** work here, and the reason is structural rather than a mistake in the modifier: the CEF
/// view holds first responder, so the key never reaches SwiftUI at all. That was observed, not
/// assumed: the button advertised Escape and pressing it did nothing.
///
/// A local event monitor sees the key regardless of first responder. It consumes Escape **only** when
/// one of our own overlays is open, and that condition is the important half: the rest of the time
/// Escape belongs to the page, and swallowing it would break every site that uses it to close a menu,
/// a lightbox or a dialog. A browser that eats Escape is a browser you cannot use on the modern web.
public struct EscapeToDismiss: ViewModifier {
    private let isOverlayPresented: () -> Bool
    private let dismiss: () -> Void

    /// The monitor token. `@State` so it is removed when the window goes away — a leaked monitor
    /// would keep handling keys for a window that no longer exists.
    @State private var monitor: Any?

    public init(isOverlayPresented: @escaping () -> Bool, dismiss: @escaping () -> Void) {
        self.isOverlayPresented = isOverlayPresented
        self.dismiss = dismiss
    }

    public func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    // Escape is matched by key *code*, not by character: the character depends on the
                    // keyboard layout and Escape must not.
                    guard event.keyCode == 53, isOverlayPresented() else { return event }
                    dismiss()
                    return nil   // consumed — do not let it reach the page underneath
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

public extension View {
    /// Makes Escape close an overlay no matter where the keyboard focus is.
    func escapeToDismiss(
        isOverlayPresented: @escaping () -> Bool,
        dismiss: @escaping () -> Void
    ) -> some View {
        modifier(EscapeToDismiss(isOverlayPresented: isOverlayPresented, dismiss: dismiss))
    }
}
