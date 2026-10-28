import AppKit
import EngineBridge
import Testing

@testable import CefEngine

@MainActor
@Suite("Browser input stays within its native view tree")
struct CefNativeInputTargetTests {
    private final class TextTarget: NSTextView {
        var inserted: [String] = []
        var keys: [String] = []

        override func insertText(_ insertString: Any, replacementRange: NSRange) {
            inserted.append(insertString as? String ?? "")
        }

        override func keyDown(with event: NSEvent) {
            keys.append(event.characters ?? "")
        }
    }

    @Test("targeted native text and key events leave another pane's first responder intact")
    func nativeInputDoesNotBorrowWindowFocus() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let root = NSView(frame: window.contentLayoutRect)
        let person = TextTarget(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let browser = NSView(frame: NSRect(x: 200, y: 0, width: 200, height: 200))
        let renderer = TextTarget(frame: browser.bounds)
        window.contentView = root
        root.addSubview(person)
        root.addSubview(browser)
        browser.addSubview(renderer)
        #expect(window.makeFirstResponder(person))

        let target = try #require(CefEngineTab.textInputView(in: browser))
        #expect(target === renderer)
        let textEvent = try #require(CefEngineTab.nsEvent(
            for: EngineKeyEvent(kind: .keyDown, character: "café 🦀 中文", modifiers: []),
            windowNumber: window.windowNumber))
        target.keyDown(with: textEvent)
        let enter = try #require(CefEngineTab.nsEvent(
            for: EngineKeyEvent(kind: .keyDown, character: "\r", nativeKeyCode: 0x24, modifiers: []),
            windowNumber: window.windowNumber))
        target.keyDown(with: enter)

        #expect(renderer.keys == ["café 🦀 中文", "\r"])
        #expect(person.inserted.isEmpty)
        #expect(person.keys.isEmpty)
        #expect(window.firstResponder === person)
    }

    @Test("a view tree without a native text-input target supplies none")
    func missingTargetIsNotAnotherWindowResponder() {
        #expect(CefEngineTab.textInputView(in: NSView()) == nil)
    }
}
