import AppKit
import SwiftUI

/// Observes physical AppKit key delivery. Engine-directed agent input bypasses this monitor.
public struct ObservePageTyping: ViewModifier {
    let observe: (NSWindow?) -> Void
    @State private var monitor: Any?

    public func body(content: Content) -> some View {
        content.onAppear {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                observe(event.window)
                return event
            }
        }.onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

public extension View {
    func observePageTyping(_ observe: @escaping (NSWindow?) -> Void) -> some View {
        modifier(ObservePageTyping(observe: observe))
    }
}
