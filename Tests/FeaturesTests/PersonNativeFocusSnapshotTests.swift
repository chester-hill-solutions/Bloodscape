import AppKit
import Testing

@testable import Features

@MainActor
@Suite("Delayed person requests preserve native editor ownership")
struct PersonNativeFocusSnapshotTests {
    private func window() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                 styleMask: [.titled], backing: .buffered, defer: false)
    }

    @Test("moving the shared field editor to a different text field invalidates the snapshot")
    func sharedFieldEditorOwnerChanges() throws {
        let window = window()
        let root = NSView(frame: window.contentLayoutRect)
        let first = NSTextField(string: "Conversation search")
        let second = NSTextField(string: "Answer the agent")
        first.frame = NSRect(x: 10, y: 10, width: 250, height: 24)
        second.frame = NSRect(x: 10, y: 50, width: 250, height: 24)
        root.addSubview(first)
        root.addSubview(second)
        window.contentView = root
        try #require(window.makeFirstResponder(first))
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor)
        let before = PersonNativeFocusSnapshot.capture(in: window)
        #expect(before.isCurrent(in: window))

        try #require(window.makeFirstResponder(second))
        #expect(window.firstResponder === editor, "the same shared editor now belongs to another control")
        #expect(!before.isCurrent(in: window))
    }

    @Test("a different native responder or source window supersedes the original focus intent")
    func responderAndWindowChanges() throws {
        let window = window(), otherWindow = self.window()
        let root = NSView(frame: window.contentLayoutRect)
        let first = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let second = NSTextView(frame: NSRect(x: 200, y: 0, width: 200, height: 200))
        root.addSubview(first)
        root.addSubview(second)
        window.contentView = root
        try #require(window.makeFirstResponder(first))
        let before = PersonNativeFocusSnapshot.capture(in: window)
        #expect(before.isCurrent(in: window))
        #expect(!before.isCurrent(in: otherWindow))
        try #require(window.makeFirstResponder(second))
        #expect(!before.isCurrent(in: window))
    }

    @Test("a windowless operation remains valid only while its native focus context stays windowless")
    func windowlessContext() {
        let before = PersonNativeFocusSnapshot.capture(in: nil)
        #expect(before.isCurrent(in: nil))
        let window = window()
        #expect(!before.isCurrent(in: window))
    }
}
