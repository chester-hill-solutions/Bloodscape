import AppKit

/// A short-lived identity snapshot for one person-requested asynchronous UI operation. A window's
/// field editor can remain first responder while moving between controls, so its delegate matters.
/// No view or window is retained, and capturing/checking this value never changes focus.
@MainActor
struct PersonNativeFocusSnapshot {
    private let window: ObjectIdentifier?
    private let responder: ObjectIdentifier?
    private let textOwner: ObjectIdentifier?
    private let keyWindow: ObjectIdentifier?

    static func capture(in window: NSWindow?) -> Self {
        let responder = window?.firstResponder
        return Self(window: window.map(ObjectIdentifier.init), responder: responder.map(ObjectIdentifier.init),
                    textOwner: (responder as? NSTextView)?.delegate.map { ObjectIdentifier($0 as AnyObject) },
                    keyWindow: NSApp?.keyWindow.map(ObjectIdentifier.init))
    }

    func isCurrent(in window: NSWindow?) -> Bool {
        let current = Self.capture(in: window)
        return self.window == current.window && responder == current.responder
            && textOwner == current.textOwner && keyWindow == current.keyWindow
    }
}
