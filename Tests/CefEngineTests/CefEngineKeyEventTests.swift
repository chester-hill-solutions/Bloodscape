import AppKit
import EngineBridge
import Testing

@testable import CefEngine

/// The **construction** half of ``CefEngineTab/sendKey(_:)`` — the `NSEvent` built from a seam key event.
///
/// This is testable offscreen because `NSEvent.keyEvent(with:…)` builds an event without a window or a
/// display, and it is the half worth pinning: the seam's phase vocabulary and the values that cross it
/// have exactly one mapping, and a change to either would otherwise be invisible until a live run.
///
/// The *other* half — that **CEF's renderer** acts on the delivered event — is **not** asserted here. It
/// needs a live browser; a test that "sent" an event into a fake view would be asserting nothing about CEF.
/// What *is* pinned, below, is the AppKit mechanism the delivery rests on. See ``CefEngineTab/sendKey(_:)``.
@MainActor
@Suite("Building the key event")
struct CefEngineKeyEventTests {

    /// A seam event with the seen-at-the-call-site defaults, so each test names only what it is about.
    private func seam(
        _ kind: EngineKeyEvent.Kind,
        character: String = "",
        nativeKeyCode: Int = 0x04,
        modifiers: EngineKeyModifiers = []
    ) -> EngineKeyEvent {
        EngineKeyEvent(
            kind: kind, character: character,
            nativeKeyCode: nativeKeyCode, modifiers: modifiers
        )
    }

    private func build(
        _ event: EngineKeyEvent,
        windowNumber: Int = 7
    ) throws -> NSEvent {
        try #require(
            CefEngineTab.nsEvent(for: event, windowNumber: windowNumber),
            "the builder must produce an event for every seam phase"
        )
    }

    // MARK: The phase mapping

    /// AppKit has no raw key-down: a press that inserts nothing is still an `NSKeyDown`, and the seam's
    /// `.rawKeyDown` is exactly that. A `.keyDown` is the same AppKit event **with** a character, which is
    /// how a real keystroke both presses a key and inserts its text.
    @Test("a key-down and a raw key-down both become an AppKit key-down")
    func bothKeyDownPhasesBecomeAKeyDown() throws {
        let down = try build(seam(.keyDown, character: "h"))
        #expect(down.type == .keyDown)

        let raw = try build(seam(.rawKeyDown))
        #expect(raw.type == .keyDown, "there is no raw key-down type in AppKit; the phase is the empty character")
        #expect(raw.characters == "", "a raw press inserts nothing")
    }

    @Test("a key-up becomes an AppKit key-up")
    func keyUpBecomesAKeyUp() throws {
        let up = try build(seam(.keyUp))
        #expect(up.type == .keyUp)
    }

    // MARK: What the event carries, and where it comes from

    /// Every value the seam asked for is on the built event, taken from the one field that means it: the
    /// character from ``EngineKeyEvent/character``, the key code from ``EngineKeyEvent/nativeKeyCode`` (the
    /// code `NSEvent.keyCode` holds), the modifier flags by name, and the window number from the window
    /// that will deliver it.
    @Test("the event carries the seam's character, native key code, modifiers and window number")
    func theEventCarriesTheSeamValues() throws {
        let built = try build(
            seam(.keyDown, character: "H", nativeKeyCode: 0x04, modifiers: [.shift]),
            windowNumber: 4242
        )

        #expect(built.characters == "H", "the character the press inserts")
        #expect(built.charactersIgnoringModifiers == "H", "the seam carries one character, so it is used for both")
        #expect(built.keyCode == 0x04, "NSEvent.keyCode is the platform code, which the seam carries as nativeKeyCode")
        #expect(built.modifierFlags.contains(.shift))
        #expect(built.windowNumber == 4242, "the event names the window that will deliver it, not a made-up one")
        #expect(built.isARepeat == false, "a synthesized press is not a repeat")
    }

    /// The four seam modifiers map to the AppKit flag **of the same name**, one for one — no flag is
    /// dropped, and none is added. The seam's option-set bits and AppKit's are different numbers, which is
    /// why the mapping is by name rather than by value.
    @Test("each seam modifier becomes the AppKit flag of the same name, and nothing else")
    func modifiersMapOneForOneByName() throws {
        let all = try build(seam(.keyDown, character: "a", modifiers: [.shift, .control, .option, .command]))
        #expect(all.modifierFlags.contains(.shift))
        #expect(all.modifierFlags.contains(.control))
        #expect(all.modifierFlags.contains(.option))
        #expect(all.modifierFlags.contains(.command))

        let none = try build(seam(.keyDown, character: "a"))
        #expect(!none.modifierFlags.contains(.shift))
        #expect(!none.modifierFlags.contains(.control))
        #expect(!none.modifierFlags.contains(.option))
        #expect(!none.modifierFlags.contains(.command))
    }

    /// A caller that cannot name a platform key sends `0` (the seam's default), and `0` crosses unaltered
    /// rather than being turned into a guessed key. A character like `é` has no ANSI/US position this seam can
    /// name, and saying "no platform code" is the honest answer rather than inventing one.
    @Test("an unnamed platform key crosses as zero rather than a guessed code")
    func anUnnamedPlatformKeyCrossesAsZero() throws {
        let built = try build(seam(.keyDown, character: "é", nativeKeyCode: 0))
        #expect(built.keyCode == 0)
    }

    @Test("native key text retains every UTF-16 unit of emoji and combining graphemes")
    func unicodeTextIsNotTruncatedToOneCodeUnit() throws {
        for text in ["🦀", "e\u{301}", "👨‍👩‍👧‍👦", "中文"] {
            let event = try build(seam(.keyDown, character: text, nativeKeyCode: 0))
            #expect(event.characters == text)
            #expect(event.characters?.utf16.count == text.utf16.count)
        }
    }

    @Test("scroll construction preserves both pixel axes and rejects unsafe numeric values")
    func scrollConstruction() throws {
        let event = try #require(CefEngineTab.scrollEvent(for: EnginePoint(x: 40, y: 120)))
        #expect(event.type == .scrollWheel)
        let cgEvent = try #require(event.cgEvent)
        #expect(cgEvent.getDoubleValueField(.scrollWheelEventPointDeltaAxis1) == -120)
        #expect(cgEvent.getDoubleValueField(.scrollWheelEventPointDeltaAxis2) == -40)
        #expect(CefEngineTab.scrollEvent(for: EnginePoint(x: .nan, y: 0)) == nil)
        #expect(CefEngineTab.scrollEvent(for: EnginePoint(x: 0, y: .infinity)) == nil)
        #expect(CefEngineTab.scrollEvent(for: EnginePoint(x: 0, y: 100_001)) == nil)
    }
}

/// The **mechanism** behind the chosen path: an `NSEvent` handed to the window reaches the first
/// responder's `keyDown`/`keyUp`, which is what a keystroke from the window server does.
///
/// This asserts an AppKit fact, not a CEF one — the renderer half needs a live browser and is verified
/// there — but the AppKit fact is the premise the choice in ``CefEngineTab/sendKey(_:)`` rests on, so a
/// change to it (or a move back to calling `keyDown` directly) should be visible here. The window is
/// created offscreen and never ordered to the front, so it takes no focus and no keystroke.
@MainActor
@Suite("The window's own key delivery")
struct WindowKeyDeliveryTests {

    private final class Recorder: NSView {
        var down: [String] = []
        var up: [String] = []
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { down.append(event.characters ?? "") }
        override func keyUp(with event: NSEvent) { up.append(event.characters ?? "") }
    }

    @Test("sendEvent delivers a key-down and a key-up to the window's first responder")
    func sendEventReachesTheFirstResponder() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        let recorder = Recorder(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = recorder
        #expect(window.makeFirstResponder(recorder), "the view can be the window's first responder")

        let down = try #require(
            CefEngineTab.nsEvent(
                for: EngineKeyEvent(kind: .keyDown, character: "h", nativeKeyCode: 0x04, modifiers: []),
                windowNumber: window.windowNumber
            )
        )
        let up = try #require(
            CefEngineTab.nsEvent(
                for: EngineKeyEvent(kind: .keyUp, character: "", nativeKeyCode: 0x04, modifiers: []),
                windowNumber: window.windowNumber
            )
        )
        window.sendEvent(down)
        window.sendEvent(up)

        #expect(recorder.down == ["h"], "the built key-down reached the first responder")
        #expect(recorder.up == [""], "and so did the key-up")
    }
}
