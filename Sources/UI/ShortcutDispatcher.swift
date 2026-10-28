import AppKit
import BaseKit
import SwiftUI

/// Maps a real key press to the chord the catalogue speaks, and decides which chords this build
/// performs. Its job is not to *find* the command — the menu bar already does that — but to let the
/// press be **claimed**, so it is consumed before the page sees it.
///
/// ## Why this exists
///
/// Shortcuts are AppKit menu key equivalents: `CommandButton` turns each `Command`'s `KeyChord` into
/// `.keyboardShortcut(_:modifiers:)`, and the menu bar performs it. AppKit resolves a key equivalent
/// by asking the key window's **view hierarchy first** and the menu bar only if no view claims it —
/// *"This object passes key equivalents down its view hierarchy … until one responds YES; if none
/// does, it returns NO. If no object in the view hierarchy handles the key equivalent, NSApp then
/// sends performKeyEquivalent: to the menus in the menu bar."* (Apple, *Cocoa Event Handling Guide*,
/// "Handling Key Equivalents").
///
/// Each pane's page is a windowed CEF view. It takes that first look, hands the press to Chromium's
/// renderer — the page's own `keydown` fires — and then returns `NO`, so the menu bar performs the
/// command too. That both happened is measured, not assumed: the gate fixture logged
/// `doc-keys: keydown key=ArrowDown target=BODY` *while* ⌥⌘↓ moved the focused pane. The press is
/// therefore both a browser command *and* a page event: ⌥⌘↓ could scroll the page, trip a page
/// handler or move a caret while the pane focus visibly moved. That is the lie this type removes.
///
/// A local `NSEvent` monitor sees the press *before* `NSApplication.sendEvent` dispatches it, so
/// consuming it there stops the CEF view **and** the menu — which is why the command must then be
/// performed by us. `EscapeToDismiss` and `OmniboxBar` already rely on exactly this property;
/// `OmniboxBar` records it: *"return nil // consumed: the menu's Stop Loading must not also run"*.
///
/// ## What it claims, and what it leaves alone
///
/// It claims a chord only when all three hold: the chord is one the catalogue advertises, it is
/// available right now, and it carries a command modifier. Everything else reaches the page exactly
/// as it did before — a plain arrow, a letter, ⌘-chords the app does not claim, and any chord whose
/// command the menu would draw disabled.
public struct ShortcutDispatcher: Sendable {

    /// Every implemented, shortcut-bearing command, by the chord it claims.
    private let byChord: [KeyChord: Command]

    public init(registry: CommandRegistry) {
        var map: [KeyChord: Command] = [:]
        for command in registry.commands {
            guard let chord = command.shortcut, !CommandCatalog.isUnimplemented(command.id) else {
                continue
            }
            map[chord] = command
        }
        byChord = map
    }

    /// The command a chord names, ignoring whether it is available right now. `nil` when this build
    /// does not claim the chord at all — a key the page owns, or one nothing performs.
    public func claimedCommand(for chord: KeyChord) -> CommandID? {
        // A chord with no command modifier is a key the page owns, not a browser shortcut. AppKit only
        // routes *modifier-bearing* events through the view hierarchy (that is the path that reaches
        // the page), so a bare key is never double-delivered — and the catalogue's one modifier-less
        // binding (Escape → Stop Loading) is already consumed by the menu bar and shares its key with
        // `EscapeToDismiss`. Claiming it here would put this monitor in a race with that one for the
        // same press, to fix a bug that does not exist on that path.
        guard chord.hasCommandModifier else { return nil }
        return byChord[chord]?.id
    }

    /// The command a real key press should run, or `nil` if the press is not one this build handles
    /// **right now** — in which case the page keeps it.
    ///
    /// Availability is checked here rather than only in the menu, and the distinction matters: a
    /// command the menu draws disabled (a single pane has no "next pane"; a page that is not loading
    /// has nothing to stop) must not have its key silently swallowed either. Declining leaves the
    /// behaviour identical to the menu bar's — the disabled item does not fire, and the key falls
    /// through.
    public func command(for event: NSEvent, in context: CommandContext) -> CommandID? {
        guard let chord = KeyChord(event: event), chord.hasCommandModifier,
              let command = byChord[chord], command.isEnabled(in: context)
        else { return nil }
        // The terminal's key set (TERMINAL-PANEL.md T2). While the shell holds the keyboard it owns
        // the control chords — see `TerminalKeySet` for the shape and the trade it makes. Declining
        // here is the same mechanism as an unavailable command: the press falls through, to the
        // terminal this time instead of the page.
        if context.hasTerminalFocus, TerminalKeySet.releases(chord, for: command.id) {
            return nil
        }
        return command.id
    }
}

public extension KeyChord {

    /// Whether the chord carries a modifier that makes it a *command* rather than a key the page may
    /// legitimately want. Shift alone is not one: ⇧-letter is how a capital letter is typed.
    var hasCommandModifier: Bool {
        modifiers.contains(.command) || modifiers.contains(.option) || modifiers.contains(.control)
    }

    /// Whether ⌃ is the chord's **only** command modifier.
    ///
    /// The terminal's key-set rule turns on exactly this: ⌘/⌥ chords are the app's, control-only
    /// chords are the shell's (`TerminalKeySet`).
    var isControlOnly: Bool {
        modifiers.contains(.control)
            && !modifiers.contains(.command)
            && !modifiers.contains(.option)
    }

    /// The chord a real key event denotes, or `nil` when it denotes none this vocabulary can express.
    ///
    /// The **inverse** of `KeyChord.keyEquivalent` (`CommandMenuBar.swift`), and it must stay in step
    /// with it: the menu bar matches what `KeyChord` names, and this dispatcher matches what a real
    /// press produces, so a key one can express and the other cannot is a key that either does nothing
    /// or does two things. A round-trip test over the whole catalogue (`ShortcutDispatchTests`) is what
    /// keeps them from drifting.
    init?(event: NSEvent) {
        guard let key = Self.key(for: event) else { return nil }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers = Modifiers()
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }

        self.init(key, modifiers)
    }

    /// The catalogue's name for the key an event carries.
    ///
    /// Physical key codes **first**, for the keys a keyboard layout can move (arrows, Escape, Tab,
    /// Return, Space, Delete) — matching `EscapeToDismiss`'s "matched by key code, not by character",
    /// because the character depends on layout and these keys must not. Characters last, for the keys
    /// a layout cannot move.
    private static func key(for event: NSEvent) -> String? {
        switch event.keyCode {
        case 53: return "escape"
        case 36, 76: return "return"
        case 48: return "tab"
        case 49: return "space"
        case 51, 117: return "delete"
        case 123: return "left"
        case 124: return "right"
        case 125: return "down"
        case 126: return "up"
        default: break
        }

        guard let characters = event.charactersIgnoringModifiers,
              characters.count == 1,
              let character = characters.first
        else { return nil }

        // Letters case-fold, so ⇧⌘Z is the chord the catalogue's `KeyChord("z", [.command, .shift])`
        // names; the Shift is recorded in the modifier set either way. Everything else is taken as the
        // event spells it — `charactersIgnoringModifiers` ignores the command modifiers but **not**
        // Shift, so a shifted punctuation key arrives as its shifted character.
        return character.isLetter ? String(character.lowercased()) : String(character)
    }
}

/// Consumes the chords this app performs, so a shortcut is not also a page event.
///
/// The decision is `resolve`'s; this owns only the monitor's lifetime, the same shape as
/// `EscapeToDismiss` and for the same reason — a leaked monitor keeps handling keys for a view that
/// is gone.
///
/// It monitors `.keyDown` only, as every other monitor in this codebase does. The page may still
/// receive a lone `keyUp` for a claimed press; that is noted rather than handled, because matching a
/// `keyUp` to a chord is unreliable (the modifiers are often released first) and the harms this
/// removes — scrolling, a page's `keydown` handler, a caret move — are all key-down driven.
public struct ClaimApplicationShortcuts: ViewModifier {
    private let resolve: (NSEvent) -> CommandID?
    private let perform: (CommandID) -> Void

    /// The monitor token. `@State` so it is removed when the view goes away.
    @State private var monitor: Any?

    public init(
        resolve: @escaping (NSEvent) -> CommandID?,
        perform: @escaping (CommandID) -> Void
    ) {
        self.resolve = resolve
        self.perform = perform
    }

    public func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard let id = resolve(event) else { return event }
                    perform(id)
                    // Consumed: neither the CEF view (and so the page) nor the menu bar may also see
                    // this press. Returning `nil` is what makes it one event with one effect.
                    return nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

public extension View {
    /// Claims this app's keyboard shortcuts above AppKit's dispatch, so a chord that is a browser
    /// command is not also delivered to the page. See `ShortcutDispatcher` for the mechanism and the
    /// exact set of chords that is claimed.
    func claimApplicationShortcuts(
        resolve: @escaping (NSEvent) -> CommandID?,
        perform: @escaping (CommandID) -> Void
    ) -> some View {
        modifier(ClaimApplicationShortcuts(resolve: resolve, perform: perform))
    }
}
