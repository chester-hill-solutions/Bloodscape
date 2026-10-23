import Foundation

/// A point in a page's own coordinate space.
///
/// A plain pair rather than `CGPoint`, and the reason is the seam's rule rather than taste. The seam
/// already tolerates AppKit for *views* — a real `NSView` crosses it, because an engine has to render
/// somewhere — but an input coordinate is arithmetic, not a view: it is a number the page reported and
/// a number we hand back, and nothing about it needs a display server. Keeping it a pair means the
/// seam's geometry is testable without one, and it keeps the CEF-free rule easy to state rather than
/// needing an exception for "just this one AppKit type".
///
/// The units are whatever the page reports: `getBoundingClientRect()` is CSS pixels with a top-left
/// origin, which is also the space CEF's off-screen input takes, so a box from an element read and a
/// click at its centre are the same space by construction rather than by conversion.
public struct EnginePoint: Sendable, Equatable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// The modifier keys held during an input event.
///
/// An option set rather than four booleans, because that is the shape the engine wants: CEF takes one
/// bitmask, and translating from four flags at every call site is where a modifier gets dropped. It is
/// the seam's own type, not CEF's `cef_event_flags_t` — the flag *values* are a backend's business, and
/// a caller above the seam should never handle a raw bitmask it cannot interpret.
public struct EngineKeyModifiers: OptionSet, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = EngineKeyModifiers(rawValue: 1 << 0)
    public static let control = EngineKeyModifiers(rawValue: 1 << 1)
    public static let option = EngineKeyModifiers(rawValue: 1 << 2)
    public static let command = EngineKeyModifiers(rawValue: 1 << 3)
}

/// One keyboard event for a page, expressed in the seam's terms.
///
/// A single type covers all four of CEF's key phases rather than four methods, because the phase is
/// the *least* interesting thing about a key and the fields are the same for each:
///
///   * ``Kind/rawKeyDown`` — a physical key pressed, **without** producing a character. This is the
///     phase that opens CEF's documented text-input sequence (`rawKeyDown → char → keyUp`); the seam
///     could not express it before, so a text-input path could send a lone character event with no
///     key-down before it. ``keyCode`` carries it.
///   * ``Kind/char`` — a character inserted. This is the event that types text; ``character`` carries
///     it and the key code is ignored.
///   * ``Kind/keyDown`` — a physical key pressed whose press is expected to produce a character; kept
///     distinct from ``Kind/rawKeyDown`` because the two are different CEF event types and a backend
///     must be able to say which one it means rather than have the seam guess.
///   * ``Kind/keyUp`` — a physical key released, which is what a page's `keyup` listener sees.
///
/// Two key codes cross the seam, because a key's identity is two facts and CEF's key event carries
/// both. The names say "key code" rather than naming a CEF field so the seam does not mention the
/// backend at all — what each one *means* is underneath.
///
///   * ``keyCode`` is the **DOM / virtual key code** — the value CEF's `windows_key_code` field
///     carries and the one Chromium uses to decide which key a page saw. It is derived from the
///     character, so two physical keys that type the same character report the same value.
///   * ``nativeKeyCode`` is the **platform** key code — on macOS the hardware virtual key code
///     (`NSEvent.keyCode`), which names the physical key rather than the character it produces. It is
///     the value CEF's `native_key_code` field carries, and it is **not** derivable from ``keyCode``,
///     which is why it is carried separately rather than recovered underneath.
///
/// ``character`` is what the event inserts, and is empty for a key that inserts nothing (every `keyUp`,
/// a `rawKeyDown`, and a `keyDown` for a control key). It is a `String` rather than a `Character` so an
/// empty value is as ordinary as a non-empty one, which is what "this key inserts nothing" has to be
/// able to say.
public struct EngineKeyEvent: Sendable, Equatable {
    /// Which phase of a keystroke this is.
    public enum Kind: Sendable {
        /// A key pressed without producing a character — the phase that opens a text-input sequence.
        case rawKeyDown
        /// A physical key pressed whose press is expected to produce a character.
        case keyDown
        case keyUp
        case char
    }

    public var kind: Kind
    /// What this event inserts into the page — a single character for ``Kind/char``, empty for a key
    /// that inserts nothing.
    public var character: String
    /// The DOM / virtual key code (CEF's `windows_key_code`); ignored by ``Kind/char``.
    public var keyCode: Int
    /// The platform key code (CEF's `native_key_code`) — on macOS the hardware virtual key code from
    /// `NSEvent.keyCode`; ignored by ``Kind/char``.
    ///
    /// Separate from ``keyCode`` because the two answer different questions: this names the physical
    /// key, where ``keyCode`` names the DOM key the character produces. `0` means "this event carries no
    /// platform code" — the honest answer for a caller that cannot name a key, rather than a value
    /// invented from nothing. It has a default only so an event that has no platform code need not
    /// restate the absence; a caller that *can* name the key should, because the engine kit's own
    /// working key path always sets this field from the event.
    public var nativeKeyCode: Int
    public var modifiers: EngineKeyModifiers

    public init(
        kind: Kind,
        character: String,
        keyCode: Int,
        nativeKeyCode: Int = 0,
        modifiers: EngineKeyModifiers
    ) {
        self.kind = kind
        self.character = character
        self.keyCode = keyCode
        self.nativeKeyCode = nativeKeyCode
        self.modifiers = modifiers
    }
}
