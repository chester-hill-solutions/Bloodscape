import Foundation

/// A point in the browser content view's logical coordinate space, with a top-left origin.
///
/// A plain pair rather than `CGPoint`, and the reason is the seam's rule rather than taste. The seam
/// already tolerates AppKit for *views* — a real `NSView` crosses it, because an engine has to render
/// somewhere — but an input coordinate is arithmetic, not a view: it is a number the page reported and
/// a number we hand back, and nothing about it needs a display server. Keeping it a pair means the
/// seam's geometry is testable without one, and it keeps the CEF-free rule easy to state rather than
/// needing an exception for "just this one AppKit type".
///
/// Geometry returned by EngineTab is normalized to view points, including page zoom. Backends convert
/// renderer CSS pixels at the seam; callers can send a reported box's center straight to native input
/// or draw an overlay there. Backing-store pixels and Retina scale do not change these logical units.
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
/// A single type covers every key phase rather than one method per phase, because the phase is the
/// *least* interesting thing about a key and the fields are the same for each:
///
///   * ``Kind/rawKeyDown`` — a physical key pressed, **without** producing a character: ``character``
///     is empty, so the page sees the press and nothing is inserted. ``nativeKeyCode`` names it.
///   * ``Kind/keyDown`` — a physical key pressed **whose press produces a character**: ``character``
///     carries what the press inserts. This is what types text.
///   * ``Kind/keyUp`` — a physical key released, which is what a page's `keyup` listener sees.
///
/// There used to be a fourth phase, ``Kind/char`` — a character inserted as its own event. It is gone,
/// and the reason is a fact about the platforms this seam serves rather than tidiness: a key press and
/// the text it inserts are **one** event there (a key-down carries its characters, and the text is
/// derived from that key-down). A separate character event therefore carried nothing the key-down did
/// not, and a backend could only have implemented it by inventing a phase the platform does not have —
/// a call that does nothing, which is a lie with a method signature. So the seam says what a keystroke
/// *is* instead of naming a phase of one backend's internal pipeline.
///
/// One key code crosses the seam: ``nativeKeyCode``, the **platform** key code — on macOS the hardware
/// virtual key code (`NSEvent.keyCode`), which names the physical key rather than the character it
/// produces. It is what a real keystroke's own event holds, and a backend takes it from the caller
/// rather than inventing it.
///
/// There used to be a second, **DOM / virtual** key code (CEF's `windows_key_code`), derived from the
/// character. It is gone because the delivery a keystroke actually takes on this platform has no field
/// for it: an `NSEvent` names the physical key, and Chromium derives the DOM key from that code —
/// exactly as the engine kit's own working key path leaves the DOM code to its conversion table rather
/// than taking it from the event. A value no backend reads is carried for the sake of a pipeline that
/// does not exist, so the seam says one key code — the one a keystroke actually has — rather than two,
/// one of which was always ignored.
///
/// ``character`` is the character the event carries: what a ``Kind/keyDown`` inserts, and — for a
/// ``Kind/keyUp`` — the character of the key being **released**, which is what a real AppKit key-up carries
/// and what a page's `keyup` listener derives `event.key` from. Measured: a key-up sent with no character
/// made the page report `key=Unidentified`, which no real browser produces. It is empty for a key that
/// inserts nothing and releases no character — every ``Kind/rawKeyDown``, and a ``Kind/keyDown`` for a
/// control key. It is a `String` rather than a `Character` so an empty value is as ordinary as a non-empty
/// one, which is what "this key inserts nothing" has to be able to say.
public struct EngineKeyEvent: Sendable, Equatable {
    /// Which phase of a keystroke this is.
    public enum Kind: Sendable {
        /// A key pressed without producing a character — a key-down whose ``character`` is empty.
        case rawKeyDown
        /// A physical key pressed whose press produces a character; ``character`` carries it.
        case keyDown
        /// A physical key released. ``character`` carries the character of the key being released.
        case keyUp
    }

    public var kind: Kind
    /// The character this event carries — what a key-down inserts, or, for a key-up, the character of the key
    /// being released (which inserts nothing, but is what a page's `keyup` listener reads as `event.key`).
    public var character: String
    /// The platform key code — on macOS the hardware virtual key code from `NSEvent.keyCode`.
    ///
    /// It names the physical key, which is what a keystroke's own event holds; `0` means "this event
    /// carries no platform code" — the honest answer for a caller that cannot name a key, rather than a
    /// value invented from nothing. It has a default only so an event that has no platform code need not
    /// restate the absence; a caller that *can* name the key should, because it is what makes the
    /// delivered event a real press rather than an unnamed one.
    public var nativeKeyCode: Int
    public var modifiers: EngineKeyModifiers

    public init(
        kind: Kind,
        character: String,
        nativeKeyCode: Int = 0,
        modifiers: EngineKeyModifiers
    ) {
        self.kind = kind
        self.character = character
        self.nativeKeyCode = nativeKeyCode
        self.modifiers = modifiers
    }
}
