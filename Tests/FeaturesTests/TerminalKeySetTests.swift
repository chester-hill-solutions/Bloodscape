import AppKit
import BaseKit
import Foundation
import Testing
import UI

/// The terminal's key set (`TERMINAL-PANEL.md` T2): what the shell owns while it holds the keyboard,
/// and what the app keeps.
///
/// The shape is VS Code's, and it is a **decision**, not an accident of the catalogue: the terminal
/// owns no ⌘-chords (⌘K, ⌘L, ⌘F stay the app's) and owns the ⌃-chords the app does not need. This
/// suite pins both halves, and pins the *third* claim that makes the whole thing work — that the
/// control characters a shell lives on are not advertised in the first place, so they were never at
/// risk.
@MainActor
@Suite("The terminal's key set")
struct TerminalKeySetTests {

    private let dispatcher = ShortcutDispatcher(registry: CommandCatalog.registry)

    // MARK: Building the press a person makes (as `ShortcutDispatchTests` does)

    private func event(_ chord: KeyChord) -> NSEvent? {
        let special: [String: (UInt16, String)] = [
            "tab": (48, "\t"),
            "space": (49, " "),
            "return": (36, "\r"),
            "escape": (53, "\u{1B}"),
        ]
        let flags = Self.flags(for: chord.modifiers)
        let keyCode: UInt16
        let characters: String
        if let (code, chars) = special[chord.key] {
            keyCode = code
            characters = chars
        } else {
            guard chord.key.count == 1 else { return nil }
            keyCode = 0
            characters = chord.key
        }
        return NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )
    }

    private static func flags(for modifiers: KeyChord.Modifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        return flags
    }

    /// A context in which **every** command is available, so a decline can only be the terminal rule —
    /// never availability. (Availability is `ShortcutDispatchTests`' subject, not this one.)
    private func context(terminalFocused: Bool) -> CommandContext {
        CommandContext(
            hasActiveTab: true,
            canGoBack: true,
            canGoForward: true,
            isLoading: false,
            archiveCount: 1,
            hasEditableTextFocus: false,
            hasTerminalFocus: terminalFocused,
            supportsSplitView: true,
            canUndo: true,
            canRedo: true
        )
    }

    private var advertisedChords: Set<KeyChord> {
        Set(CommandCatalog.all.compactMap(\.shortcut))
    }

    // MARK: The rule

    /// The control chords the app advertises are released to the shell, so the shell can use ⌃ as it
    /// pleases. ⌃⇥/⌃⇧⇥ (tab cycling) are the deliberate cost, named in `TerminalKeySet`.
    @Test("while the terminal is focused, the app's control chords go to the shell")
    func controlChordsAreReleasedToTheShell() throws {
        let focused = context(terminalFocused: true)

        let nextTab = try #require(event(KeyChord("tab", .control)))
        #expect(dispatcher.command(for: nextTab, in: focused) == nil, "⌃⇥ belongs to the shell")

        let previousTab = try #require(event(KeyChord("tab", [.control, .shift])))
        #expect(dispatcher.command(for: previousTab, in: focused) == nil, "⌃⇧⇥ belongs to the shell")

        // The other half of the same rule, and the reason it is safe to state: without terminal focus
        // these are still the app's chords — this must not become a dead shortcut.
        let unfocused = context(terminalFocused: false)
        #expect(dispatcher.command(for: nextTab, in: unfocused) == CommandID("cmd.nextTab"))
        #expect(dispatcher.command(for: previousTab, in: unfocused) == CommandID("cmd.previousTab"))
    }

    /// The escape hatch. ⌃` must survive the rule, or the terminal would take its own toggle key and
    /// there would be no keyboard way to close the dock.
    @Test("⌃` still closes the terminal it opened")
    func theToggleKeySurvivesTheRule() throws {
        let toggle = try #require(event(KeyChord("`", .control)))
        #expect(dispatcher.command(for: toggle, in: context(terminalFocused: true))
                == CommandID("cmd.toggleTerminal"))
        #expect(TerminalKeySet.commandsTheAppKeeps.contains(CommandID("cmd.toggleTerminal")))
    }

    /// The other half of the shape: ⌘-chords stay the app's, so a person does not lose the command bar,
    /// find, reload or undo just because they were typing in a shell.
    @Test("while the terminal is focused, ⌘-chords stay the app's")
    func commandChordsStayWithTheApp() throws {
        let focused = context(terminalFocused: true)

        let palette = try #require(event(KeyChord("k", .command)))
        #expect(dispatcher.command(for: palette, in: focused) == CommandID("cmd.showCommandPalette"))

        let find = try #require(event(KeyChord("f", .command)))
        #expect(dispatcher.command(for: find, in: focused) == CommandID("cmd.find"))

        let undo = try #require(event(KeyChord("z", .command)))
        #expect(dispatcher.command(for: undo, in: focused) == CommandID("cmd.undo"))
    }

    // MARK: The fact that makes it work

    /// A shell lives on these control characters. None is advertised, so the dispatcher never claimed
    /// them and they reached the shell already — this is a fact about the catalogue, asserted here so
    /// that advertising one later (say, ⌃L as "clear") fails a test instead of quietly eating the
    /// shell's own key.
    @Test("the shell's control characters are not advertised, so they already reach it")
    func shellControlCharactersAreNotAdvertised() {
        for key in ["c", "d", "r", "l", "k", "a", "e", "u", "w", "z"] {
            #expect(!advertisedChords.contains(KeyChord(key, .control)),
                    "⌃\(key.uppercased()) must reach the shell, not be claimed by the app")
        }
    }

    /// The surface the rule acts on, pinned so a new control chord is a conscious addition rather than a
    /// surprise: exactly three are advertised, and the rule knows about all three.
    @Test("exactly the three advertised control chords are in scope of the rule")
    func theControlSurfaceIsExactlyTheseThree() {
        var controlOnly: [CommandID] = []
        for command in CommandCatalog.all {
            guard let chord = command.shortcut, chord.isControlOnly else { continue }
            controlOnly.append(command.id)
            // Whatever it is, the rule has an answer for it (released) unless it is the named hatch.
            let released = TerminalKeySet.releases(chord, for: command.id)
            #expect(released == !TerminalKeySet.commandsTheAppKeeps.contains(command.id))
        }
        #expect(Set(controlOnly) == [
            CommandID("cmd.toggleTerminal"),
            CommandID("cmd.nextTab"),
            CommandID("cmd.previousTab"),
        ], "a fourth control chord needs a decision — see TerminalKeySet")
    }
}
