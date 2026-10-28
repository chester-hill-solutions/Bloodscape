import AppKit
import BaseKit
import Foundation
import Testing
import UI

/// Which chords the dispatcher **claims** — consumes above AppKit's dispatch so the page does not
/// also receive them — and which it declines.
///
/// The live half of this cannot be tested here: whether a *real* page stops receiving the `keydown`
/// needs a running browser with a page listening at document level (the `doc-keys` fixture). What is
/// testable is the decision: the same `NSEvent` the window would hand to the dispatcher, and the
/// command it resolves to — or the fact that it resolves to none, which is what leaves the key to the
/// page.
///
/// The mechanism being pinned is AppKit's order: a modifier-bearing key equivalent is given to the
/// key window's **view hierarchy before the menu bar** (Apple, *Cocoa Event Handling Guide*,
/// "Handling Key Equivalents"). Each pane's CEF view is that hierarchy, so an unclaimed press reaches
/// the page and the menu still fires. The fix claims the app's chords first; these tests prove the
/// claim set is exactly the catalogue's modifier chords and nothing the page needs.
@MainActor
@Suite("Shortcut claiming")
struct ShortcutDispatchTests {

    private let dispatcher = ShortcutDispatcher(registry: CommandCatalog.registry)

    // MARK: Building the press a person makes

    /// The `NSEvent` a real press of `chord` produces. Special keys are given their physical key
    /// codes (which is how `KeyChord(event:)` recognises them); everything else is a character.
    private func event(_ chord: KeyChord) -> NSEvent? {
        let special: [String: (UInt16, String)] = [
            "left": (123, "\u{F702}"),
            "right": (124, "\u{F703}"),
            "down": (125, "\u{F701}"),
            "up": (126, "\u{F700}"),
            "tab": (48, "\t"),
            "space": (49, " "),
            "return": (36, "\r"),
            "escape": (53, "\u{1B}"),
            "delete": (51, "\u{7F}"),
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

    /// A context in which exactly `command`'s requirements are met — so "is it available" is not the
    /// thing a claiming test accidentally measures.
    private func context(satisfying command: Command) -> CommandContext {
        let needs = command.requirements
        return CommandContext(
            hasActiveTab: needs.contains(.activeTab),
            canGoBack: needs.contains(.canGoBack),
            canGoForward: needs.contains(.canGoForward),
            isLoading: needs.contains(.isLoading),
            archiveCount: needs.contains(.archiveNotEmpty) ? 1 : 0,
            // No requirement wants a *focused* text field, so a context that meets a command's requirements
            // reports "not typing" — which is exactly what `noEditableTextFocus` asks for. (If a command ever
            // requires focus, this helper must handle it explicitly rather than by accident.)
            hasEditableTextFocus: false,
            supportsSplitView: needs.contains(.supportsSplitView),
            // "Take Over This Tab" is only available while an agent holds the tab; the helper has to
            // say so, or the chord looks unclaimed and the test fails for the requirement rather than
            // for the binding.
            hasAgentDrivenTab: needs.contains(.agentDrivenTab),
            canUndo: needs.contains(.canUndo),
            canRedo: needs.contains(.canRedo)
        )
    }

    private var liveCommands: [Command] {
        CommandCatalog.all.filter { $0.shortcut != nil && !CommandCatalog.isUnimplemented($0.id) }
    }

    // MARK: The class, not one key

    /// Every advertised chord that carries a command modifier is claimed, and produces **the same
    /// command** the menu bar names it for. This is what makes the fix general rather than a patch for
    /// ⌥⌘↓: ⌃⇥, ⌘1–⌘9, ⌘F, ⇧⌘Z and the rest are all here, exercised from a real event.
    @Test("every advertised modifier chord resolves to its own command")
    func everyAdvertisedModifierChordIsClaimed() throws {
        for command in liveCommands {
            let chord = try #require(command.shortcut)
            let press = try #require(event(chord), "\(command.id) uses a key the test cannot press")
            let resolved = dispatcher.command(for: press, in: context(satisfying: command))
            if chord.hasCommandModifier {
                #expect(resolved == command.id, "\(chord.displayString) must be claimed for \(command.id)")
            } else {
                #expect(resolved == nil, "\(chord.displayString) has no command modifier and is the page's")
            }
        }
    }

    /// The direction that keeps the cheat-sheet honest: every chord the dispatcher claims is one the
    /// sheet advertises. A claimed chord with no row would be a key consumed from the page that no one
    /// is told about — a different lie, but a lie.
    @Test("the dispatcher claims exactly the sheet's modifier chords")
    func theDispatcherAndTheSheetAgree() {
        let sheetChords = Set(
            CommandCatalog.shortcutSheet.rows.compactMap { row -> KeyChord? in
                guard let chord = CommandCatalog.all.first(where: { $0.id == row.commandID })?.shortcut,
                      chord.hasCommandModifier
                else { return nil }
                return chord
            }
        )

        var claimedChords: Set<KeyChord> = []
        for command in liveCommands {
            guard let chord = command.shortcut, chord.hasCommandModifier else { continue }
            if dispatcher.claimedCommand(for: chord) != nil { claimedChords.insert(chord) }
        }

        #expect(claimedChords == sheetChords, """
            every key the cheat-sheet lists must be claimed, and every key claimed must be listed — \
            claimed-but-unlisted: \(claimedChords.subtracting(sheetChords).map(\.displayString)), \
            listed-but-unclaimed: \(sheetChords.subtracting(claimedChords).map(\.displayString))
            """)
    }

    // MARK: What the page keeps

    /// The half that must not regress: a key a page legitimately needs is not claimed. Plain arrows
    /// scroll, plain letters type, and ⌘-chords the app does not claim (⌘A/⌘C/⌘V here) are the page's.
    @Test("a key the page needs is not claimed")
    func aKeyThePageNeedsIsNotClaimed() throws {
        let pageKeys: [KeyChord] = [
            KeyChord("down", []), KeyChord("up", []), KeyChord("left", []), KeyChord("right", []),
            KeyChord("a", []), KeyChord("f", []), KeyChord("tab", []), KeyChord("space", []),
            KeyChord("return", []),
            KeyChord("a", .command), KeyChord("c", .command), KeyChord("v", .command),
        ]
        // A context in which *every* command is available, so declining cannot be an accident of
        // availability: these are keys the catalogue simply does not name. `hasEditableTextFocus` is false
        // because "not typing" is the state in which the app's own commands are all reachable — the editing
        // chords (⌘Z/⇧⌘Z) are deliberately not tested here, they have their own test below.
        let everything = CommandContext(
            hasActiveTab: true, canGoBack: true, canGoForward: true,
            isLoading: false, archiveCount: 1, hasEditableTextFocus: false, supportsSplitView: true,
            canUndo: true, canRedo: true
        )
        for chord in pageKeys {
            let press = try #require(event(chord))
            #expect(dispatcher.command(for: press, in: everything) == nil,
                    "\(chord.displayString) belongs to the page, not the app")
        }
    }

    /// The catalogue's one modifier-less binding is Escape → Stop Loading. It is deliberately **not**
    /// claimed: AppKit only routes modifier-bearing events through the view hierarchy (the path that
    /// reaches the page), so a bare key is never double-delivered, and Escape is shared with
    /// `EscapeToDismiss` and the omnibox monitor. Claiming it would put this monitor in a race with
    /// those for the same press. The menu still stops a load; the page still keeps Escape otherwise.
    @Test("the modifier-less Escape binding is left to the menu and the page")
    func theModifierlessBindingIsNotClaimed() throws {
        let escape = KeyChord("escape", [])
        #expect(dispatcher.claimedCommand(for: escape) == nil)
        let loading = CommandContext(hasActiveTab: true, isLoading: true)
        #expect(dispatcher.command(for: try #require(event(escape)), in: loading) == nil,
               "even while Stop Loading is available, Escape is not this monitor's to consume")
    }

    /// Shift alone is how a capital letter is typed, not a command modifier, so ⇧-chords are the
    /// page's unless they also carry ⌘/⌥/⌃.
    @Test("shift alone is not a command modifier")
    func shiftAloneIsNotACommandModifier() throws {
        #expect(dispatcher.claimedCommand(for: KeyChord("a", .shift)) == nil)
    }

    // MARK: Availability

    /// A command the menu would draw disabled must not have its key swallowed either: the key falls
    /// through, exactly as it does today. ⌥⌘↓ on a single pane is the case that was live — no split to
    /// move between — and ⌘R while loading is the other shape of the same rule.
    @Test("a chord whose command is unavailable is declined")
    func anUnavailableCommandIsNotClaimed() throws {
        let nextPane = try #require(event(KeyChord("down", [.command, .option])))
        #expect(dispatcher.command(for: nextPane, in: CommandContext(supportsSplitView: false)) == nil,
                "with a single pane there is nothing to move between")
        #expect(dispatcher.command(for: nextPane, in: CommandContext(supportsSplitView: true))
                == CommandID("cmd.nextPane"))

        let reload = try #require(event(KeyChord("r", .command)))
        #expect(dispatcher.command(for: reload, in: CommandContext(hasActiveTab: true, isLoading: true))
                == nil, "a disabled Reload does not claim ⌘R")
        #expect(dispatcher.command(for: reload, in: CommandContext(hasActiveTab: true, isLoading: false))
                == CommandID("cmd.reload"))
    }

    /// The one place the app must **stand aside**: ⌘Z and ⇧⌘Z are a text field's undo and redo as much as they
    /// are the app's, and AppKit gives the focused field editor first crack at an editing chord. So while a
    /// field is focused these two are unavailable and the press falls through to it — which needed no special
    /// case in this monitor, because "the command is not available" is already the rule for declining.
    ///
    /// Measured before it was written: with the address bar focused and a non-empty undo stack, ⌘Z closed a tab
    /// instead of undoing the typing.
    @Test("an editing chord is left to a focused text field")
    func anEditingChordIsLeftToTheField() throws {
        let undo = try #require(event(KeyChord("z", .command)))
        let redo = try #require(event(KeyChord("z", [.command, .shift])))

        let typing = CommandContext(hasEditableTextFocus: true, canUndo: true, canRedo: true)
        #expect(dispatcher.command(for: undo, in: typing) == nil, "⌘Z belongs to the focused field")
        #expect(dispatcher.command(for: redo, in: typing) == nil, "⇧⌘Z belongs to the focused field")

        // With the page focused — or nothing focused — the app's own undo is reachable again. That half matters
        // as much as the first: this must not become a dead shortcut.
        let page = CommandContext(hasEditableTextFocus: false, canUndo: true, canRedo: true)
        #expect(dispatcher.command(for: undo, in: page) == CommandID("cmd.undo"))
        #expect(dispatcher.command(for: redo, in: page) == CommandID("cmd.redo"))

        // And with nothing to undo it is declined for the older reason: never swallowed to perform nothing.
        #expect(dispatcher.command(for: undo, in: CommandContext(canUndo: false)) == nil)
    }

    // MARK: The event → chord mapping

    /// The mapping the answer rides on, pinned by the press it comes from: arrows by physical key
    /// code, letters case-folded so ⇧⌘Z is the chord the catalogue names.
    @Test("a press maps to the chord the catalogue speaks")
    func theEventToChordMappingFollowsThePress() throws {
        let down = try #require(event(KeyChord("down", [.command, .option])))
        #expect(KeyChord(event: down) == KeyChord("down", [.command, .option]))

        let up = try #require(event(KeyChord("up", [.command, .option])))
        #expect(KeyChord(event: up) == KeyChord("up", [.command, .option]))

        let tab = try #require(event(KeyChord("tab", .control)))
        #expect(KeyChord(event: tab) == KeyChord("tab", .control))

        let redoPress = try #require(event(KeyChord("z", [.command, .shift])))
        #expect(KeyChord(event: redoPress) == KeyChord("z", [.command, .shift]))
        #expect(dispatcher.command(for: redoPress, in: CommandContext(canRedo: true))
                == CommandID("cmd.redo"))

        let ninth = try #require(event(KeyChord("9", .command)))
        #expect(dispatcher.command(for: ninth, in: .empty) == CommandID("cmd.selectTab9"))

        let previousPane = try #require(event(KeyChord("up", [.command, .option])))
        #expect(dispatcher.command(for: previousPane, in: CommandContext(supportsSplitView: true))
                == CommandID("cmd.previousPane"))
    }
}
