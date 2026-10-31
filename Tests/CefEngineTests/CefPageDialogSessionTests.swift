import AppKit
import EngineBridge
import Testing
@testable import CefEngine

@MainActor
@Suite("Native page dialog lifecycle")
struct CefPageDialogSessionTests {
    private func editableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { editableField(in: $0) }.first
    }
    @Test("background dialog stays pending without a modal loop and resolves once by identity")
    func resolvesOnce() throws {
        let session = CefPageDialogSession()
        var answers: [(String, Bool, String?)] = []
        session.present(kind: .confirm, message: "Continue?", origin: "https://example.test", window: nil) {
            answers.append(($0, $1, $2))
        }
        let dialog = try #require(session.pending)
        #expect(answers.isEmpty)
        #expect(!session.resolve(id: "dlg_old", accept: true, promptText: nil))
        #expect(session.resolve(id: dialog.id, accept: false, promptText: nil))
        #expect(!session.resolve(id: dialog.id, accept: true, promptText: nil))
        #expect(answers.count == 1 && answers[0].0 == dialog.id && !answers[0].1)
        #expect(session.pending == nil)
    }

    @Test("prompt accepts Unicode, preserves its full default, and cancel supplies no input")
    func promptSemantics() throws {
        let session = CefPageDialogSession()
        var input: String?
        let original = String(repeating: "🦀", count: 1_100)
        session.present(kind: .prompt, message: "Name?", origin: "", defaultPromptText: original, window: nil) { _, _, text in input = text }
        let first = try #require(session.pending)
        #expect(first.isTruncated)
        #expect(session.resolve(id: first.id, accept: true, promptText: nil))
        #expect(input == original)
        session.present(kind: .prompt, message: "Name?", origin: "", window: nil) { _, _, text in input = text }
        #expect(session.resolve(id: try #require(session.pending).id, accept: true, promptText: "café 🦀"))
        #expect(input == "café 🦀")
        session.present(kind: .prompt, message: "Name?", origin: "", window: nil) { _, _, text in input = text }
        #expect(session.resolve(id: try #require(session.pending).id, accept: false, promptText: "discarded"))
        #expect(input == nil)
    }

    @Test("reset invalidates an old callback without answering a new document")
    func resetAndReplacement() throws {
        let session = CefPageDialogSession()
        var answers = 0
        session.present(kind: .alert, message: "Old", origin: "", window: nil) { _, _, _ in answers += 1 }
        let oldID = try #require(session.pending).id
        session.invalidate()
        session.present(kind: .beforeUnload, message: "Unsaved", origin: "", isReload: true, window: nil) { _, _, _ in answers += 1 }
        #expect(!session.resolve(id: oldID, accept: true, promptText: nil))
        #expect(session.pending?.kind == .beforeUnload && session.pending?.isReload == true)
        #expect(answers == 0)
        session.invalidate()
    }

    @Test("a visible page uses a sheet that does not block subsequent main actor work")
    func usesSheet() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let session = CefPageDialogSession()
        var answered = false
        var input: String?
        session.present(kind: .prompt, message: "Page message", origin: "example.test", window: window) { _, _, text in answered = true; input = text }
        #expect(window.attachedSheet != nil)
        await Task.yield()
        #expect(!answered)
        let content = try #require(window.attachedSheet?.contentView)
        let field = try #require(editableField(in: content))
        field.stringValue = "Unfinished prompt"
        session.attach(to: nil)
        session.attach(to: window)
        #expect(session.pending != nil && !answered)
        #expect(session.resolve(id: try #require(session.pending).id, accept: true, promptText: nil))
        #expect(answered && session.pending == nil)
        #expect(input == "Unfinished prompt")
    }
}
