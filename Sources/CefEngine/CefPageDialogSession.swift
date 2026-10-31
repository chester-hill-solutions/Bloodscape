import AppKit
import EngineBridge

/// One tab's dialogs. Never enters an application-modal loop and never answers on the page's behalf.
@MainActor
final class CefPageDialogSession {
    private(set) var pending: EnginePageDialog?
    private var completion: (@MainActor (String, Bool, String?) -> Void)?
    private var alert: NSAlert?
    private var promptField: NSTextField?
    private var defaultPromptText = ""
    private weak var window: NSWindow?
    private var presentationID: UUID?

    func present(kind: EnginePageDialog.Kind, message: String, origin: String,
                 defaultPromptText: String = "", isReload: Bool = false, window: NSWindow?,
                 completion: @escaping @MainActor (String, Bool, String?) -> Void) {
        if let pending { _ = resolve(id: pending.id, accept: false, promptText: nil) }
        pending = EnginePageDialog(kind: kind, message: message, origin: origin,
            defaultPromptText: defaultPromptText, isReload: isReload)
        self.completion = completion
        self.defaultPromptText = defaultPromptText
        attach(to: window)
    }

    /// A background tab keeps its pending dialog inspectable, without ordering a window forward.
    /// Adoption into a visible pane can then present the same dialog as a sheet.
    func attach(to window: NSWindow?) {
        if self.window !== window { dismissSheet(); self.window = window }
        guard alert == nil, let pending, let window, window.isVisible, window.alphaValue > 0 else { return }
        let alert = NSAlert()
        alert.messageText = pending.kind == .beforeUnload
            ? (pending.isReload ? "Reload this page?" : "Leave this page?")
            : (pending.origin.isEmpty ? "This page says" : pending.origin)
        alert.informativeText = pending.message
        alert.addButton(withTitle: pending.kind == .beforeUnload ? (pending.isReload ? "Reload" : "Leave") : "OK")
        if pending.kind != .alert { alert.addButton(withTitle: pending.kind == .beforeUnload ? "Stay" : "Cancel") }
        if pending.kind == .prompt {
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            field.stringValue = defaultPromptText
            alert.accessoryView = field
            promptField = field
        }
        let presentation = UUID()
        presentationID = presentation
        self.alert = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.presentationID == presentation else { return }
            _ = self.resolve(id: pending.id, accept: response == .alertFirstButtonReturn,
                             promptText: self.promptField?.stringValue)
        }
    }

    @discardableResult
    func resolve(id: String, accept: Bool, promptText: String?) -> Bool {
        guard let pending, pending.id == id else { return false }
        let completion = self.completion
        let input = pending.kind == .prompt && accept ? (promptText ?? promptField?.stringValue ?? defaultPromptText) : nil
        self.pending = nil
        self.completion = nil
        dismissSheet()
        completion?(pending.id, accept, input)
        return true
    }

    /// CEF already cancelled its callback on reset/close. Drop it without responding to a new page.
    func invalidate() {
        pending = nil
        completion = nil
        dismissSheet()
    }

    private func dismissSheet() {
        if let promptField { defaultPromptText = promptField.stringValue }
        presentationID = nil // An old completion cannot answer a replacement or rehosted dialog.
        if let alert {
            alert.window.sheetParent?.endSheet(alert.window, returnCode: .abort)
            alert.window.orderOut(nil)
        }
        alert = nil
        promptField = nil
    }
}
