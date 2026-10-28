import Foundation

/// A keyboard-shortcut cheat-sheet, **derived** from the catalogue rather than written down.
///
/// The reason to derive it is the reason this branch exists: a hand-kept list of keys is the same
/// kind of artefact as the six dead shortcuts that were deleted, and it goes stale the first time a
/// binding moves — silently, because a cheat-sheet listing a key that does nothing looks *exactly*
/// like a correct one until the key is pressed. Generating it from `CommandCatalog` means the sheet
/// and the menu bar answer from one source, so they cannot disagree.
///
/// Two things are therefore excluded by construction rather than by convention:
///
///   * a command with **no shortcut** — it has nothing to say about keys; and
///   * a command still in `CommandCatalog.unimplemented` — advertising a key that does nothing as a
///     key that does something is precisely the lie the cheat-sheet must not tell.
///
/// The builder takes the catalogue **and** the unimplemented set as arguments so both rules can be
/// tested against a synthetic catalogue. Today's data happens to contain no shortcut-bearing
/// unimplemented command, and an invariant that holds only by luck of the data is one no test could
/// prove; naming the set here is what lets a test put a shortcut on a dead command and watch it be
/// excluded anyway.
public struct ShortcutSheet: Sendable, Equatable {

    /// One binding: the key, what it does, and the command's own summary where it has one.
    public struct Row: Sendable, Equatable, Identifiable {
        public let commandID: CommandID
        public let title: String
        /// `KeyChord.displayString` — the macOS glyph form (`⌘T`), the same string the menu bar and
        /// the ⌘K palette show. Quoting it rather than reformatting it is what keeps the three honest.
        public let shortcut: String
        /// The command's palette summary, or empty. Several commands carry one and it is genuinely
        /// useful beside the key; the rest simply have nothing to add.
        public let summary: String

        public var id: CommandID { commandID }

        public init(commandID: CommandID, title: String, shortcut: String, summary: String) {
            self.commandID = commandID
            self.title = title
            self.shortcut = shortcut
            self.summary = summary
        }
    }

    /// A category's worth of rows. The category is the identity, so a group is stable across rebuilds.
    public struct Group: Sendable, Equatable, Identifiable {
        public let category: CommandCategory
        public let rows: [Row]

        public var id: CommandCategory { category }
        public var title: String { category.title }

        public init(category: CommandCategory, rows: [Row]) {
            self.category = category
            self.rows = rows
        }
    }

    public let groups: [Group]

    /// Groups the catalogue's shortcut-bearing, implemented commands by category, in the catalogue's
    /// own order — for the categories *and* for the rows within each.
    ///
    /// The catalogue order is deliberately the tie-breaker rather than `CommandCategory.allCases` or
    /// a dictionary's iteration: `CommandCatalog.all` is the order the menu bar reflects, so a reader
    /// moving from the sheet to the menus sees the same sequence. It is also why the grouping is done
    /// with two ordered structures instead of `Dictionary(grouping:)`, which would sort by hash and
    /// reshuffle between runs.
    public init(commands: [Command], excluding unimplemented: Set<CommandID>) {
        var categoryOrder: [CommandCategory] = []
        var rowsByCategory: [CommandCategory: [Row]] = [:]

        for command in commands {
            guard let chord = command.shortcut else { continue }
            guard !unimplemented.contains(command.id) else { continue }

            if rowsByCategory[command.category] == nil { categoryOrder.append(command.category) }
            rowsByCategory[command.category, default: []].append(
                Row(
                    commandID: command.id,
                    title: command.title,
                    shortcut: chord.displayString,
                    summary: command.summary
                )
            )
        }

        // Menu order, not first appearance: the sheet is meant to read like the menu bar, and adding a
        // category (Agent) anywhere in the catalogue must not reshuffle it.
        groups = categoryOrder
            .sorted { $0.menuOrder < $1.menuOrder }
            .map { Group(category: $0, rows: rowsByCategory[$0] ?? []) }
    }

    /// Every row, in sheet order — the flattened form a test or a count reads from.
    public var rows: [Row] { groups.flatMap(\.rows) }
}

public extension CommandCatalog {

    /// The cheat-sheet `cmd.essentialKeyboardShortcuts` shows: this catalogue's own bindings, minus
    /// anything this build does not perform. See `ShortcutSheet` for why both filters are structural.
    static var shortcutSheet: ShortcutSheet {
        ShortcutSheet(commands: all, excluding: unimplemented)
    }
}
