import BaseKit

/// Which advertised chords the app keeps while the **terminal** holds the keyboard
/// (`TERMINAL-PANEL.md` T2).
///
/// ## The shape: VS Code's
///
/// The terminal owns **no ⌘-chords** — ⌘K, ⌘L, ⌘F and the rest stay the app's even while the shell is
/// focused — and it owns the **⌃-chords** the app does not need. So every *control-only* advertised
/// chord is released to the shell. The rule is here rather than inline in the dispatcher so the trade
/// is reviewable in one place, and `TerminalKeySetTests` pins it.
///
/// ## The trade this makes, named rather than discovered
///
/// The app advertises three control-only chords: ⌃` (this dock), ⌃⇥ and ⌃⇧⇥ (tab cycling). Releasing
/// them to the shell means **tab cycling is suspended while the terminal is focused** — you click a
/// tab or use ⌘1–⌘9 (⌘-chords still work). That is the deliberate cost of "the shell owns ⌃"; if it
/// turns out to be the wrong call, adding `cmd.nextTab` / `cmd.previousTab` to
/// ``commandsTheAppKeeps`` is the whole change, and the test that reads this set says so.
///
/// ## What needs nothing here
///
/// A chord the app never advertised is never claimed, so the shell already receives the control
/// characters a shell actually lives on — `⌃C` (interrupt), `⌃D`, `⌃R`, `⌃L`, `⌃K`, `⌃A`, `⌃E`,
/// `⌃U`, `⌃W`, `⌃Z`. `TerminalKeySetTests` asserts that as a fact about the catalogue rather than
/// leaving it as an assumption: if someone ever advertises one, that test fails.
public enum TerminalKeySet {

    /// The control-only chords the app keeps anyway — the escape hatch from the rule above.
    ///
    /// ⌃` is here so the person can always close the dock from inside it; without it the terminal
    /// would take its own toggle key and there would be no keyboard way out.
    public static let commandsTheAppKeeps: Set<CommandID> = [
        CommandID("cmd.toggleTerminal"),
    ]

    /// Whether `command`, advertised on `chord`, must be released to the focused shell.
    ///
    /// Control-only chords are the shell's unless named above; ⌘/⌥ chords are always the app's.
    public static func releases(_ chord: KeyChord, for command: CommandID) -> Bool {
        chord.isControlOnly && !commandsTheAppKeeps.contains(command)
    }
}
