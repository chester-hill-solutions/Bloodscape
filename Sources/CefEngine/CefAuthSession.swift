import AppKit
import CefKit
import EngineBridge

/// One tab's HTTP authentication challenge.
///
/// CEF hands us the callback on the main thread and then waits; answering it later is allowed. The
/// person sees a normal sheet naming the host and realm, and the credentials go straight back to
/// CEF. Nothing here — not the username, not the password — is ever placed in a surface payload or
/// the audit log.
@MainActor
final class CefAuthSession {
    private(set) var pending: EngineNativeSurface?
    private var callback: CefAuthCallback?
    private var challenge: CefAuthChallenge?
    private var alert: NSAlert?
    private var usernameField: NSTextField?
    private var passwordField: NSSecureTextField?
    private weak var window: NSWindow?
    private var presentationID: UUID?
    var onChange: (@MainActor () -> Void)?

    /// Starts a challenge. A previous unanswered challenge is cancelled rather than stacked; a page
    /// must not be able to queue credential prompts.
    func present(
        challenge: CefAuthChallenge,
        callback: CefAuthCallback,
        origin: String,
        window: NSWindow?
    ) {
        cancel()
        let id = "ns_auth_" + UUID().uuidString
        let realm = challenge.realm.isEmpty ? "" : " (\(challenge.realm))"
        let detail = "\(challenge.host):\(challenge.port)\(realm)"
        pending = EngineNativeSurface(
            id: id,
            kind: .httpAuth,
            owner: .person,
            origin: origin,
            detail: String(detail.prefix(512)),
            isBlocking: true,
            isTruncated: detail.count > 512
        )
        self.callback = callback
        self.challenge = challenge
        attach(to: window)
        onChange?()
    }

    func attach(to window: NSWindow?) {
        if self.window !== window { dismissSheet() }
        self.window = window
        guard alert == nil, let pending, let challenge, let window,
              window.isVisible, window.alphaValue > 0 else { return }

        let alert = NSAlert()
        alert.messageText = "Sign in to \(challenge.host)"
        alert.informativeText = pending.detail
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")

        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 54))
        let username = NSTextField(frame: NSRect(x: 0, y: 28, width: 300, height: 24))
        username.placeholderString = "Username"
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        password.placeholderString = "Password"
        accessory.addSubview(username)
        accessory.addSubview(password)
        alert.accessoryView = accessory
        usernameField = username
        passwordField = password

        let presentation = UUID()
        presentationID = presentation
        self.alert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.presentationID == presentation else { return }
            if response == .alertFirstButtonReturn {
                self.finish(username: username.stringValue, password: password.stringValue)
            } else {
                self.cancel()
            }
        }
        window.makeFirstResponder(username)
    }

    /// A person's answer. Empty username is treated as "not provided" rather than sending a
    /// credential pair the server will reject as if it were a typo the app made.
    func finish(username: String, password: String) {
        guard let callback else { return }
        self.callback = nil
        clear()
        if username.isEmpty { callback.cancel() } else { callback.continue(username: username, password: password) }
        onChange?()
    }

    /// Cancels the challenge (agent cancel or sheet dismiss).
    @discardableResult
    func cancel() -> Bool {
        guard pending != nil else { return false }
        let callback = self.callback
        self.callback = nil
        clear()
        callback?.cancel()
        onChange?()
        return true
    }

    func cancel(id: String) -> Bool {
        guard pending?.id == id else { return false }
        return cancel()
    }

    private func clear() {
        pending = nil
        challenge = nil
        dismissSheet()
    }

    private func dismissSheet() {
        presentationID = nil
        if let alert {
            alert.window.sheetParent?.endSheet(alert.window, returnCode: .abort)
            alert.window.orderOut(nil)
        }
        alert = nil
        usernameField = nil
        passwordField = nil
    }
}
