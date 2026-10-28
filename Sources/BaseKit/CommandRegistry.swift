import Foundation

/// The single source of truth for what the browser can do.
///
/// The menu bar, the ⌘K palette, key bindings, and (from M4) the MCP tool list are all *views*
/// over this. That is the whole point of M2 (`ROADMAP.md`): adding a command must make it appear
/// in every surface without touching any of them.
public struct CommandRegistry: Sendable {
    public let commands: [Command]
    private let byID: [CommandID: Command]

    public init(_ commands: [Command]) {
        self.commands = commands
        var map: [CommandID: Command] = [:]
        for command in commands {
            map[command.id] = command
        }
        self.byID = map
    }

    public static let empty = CommandRegistry([])

    public func command(_ id: CommandID) -> Command? { byID[id] }

    public func commands(in category: CommandCategory) -> [Command] {
        commands.filter { $0.category == category }
    }

    /// What a **menu** shows for a category: the commands that exist today.
    ///
    /// A menu is a map of what you can do now, not a roadmap. Twenty-three "not built yet" entries
    /// (Boosts, Easel, Notes, Import from Browser, New Little Window) made most menus mostly grey, and
    /// a menu that is mostly disabled teaches a person to stop opening it. The roadmap stays in the
    /// catalogue — and in the palette, which is a search surface and can explain itself.
    public func menuCommands(in category: CommandCategory) -> [Command] {
        commands(in: category).filter { !CommandCatalog.isUnimplemented($0.id) }
    }

    /// What the ⌘K palette lists before anything is typed: the commands that exist today.
    ///
    /// Typing is different: a query may surface an unbuilt command with its reason ("Not built yet"),
    /// because someone asking for a feature deserves the truth rather than silence. The distinction is
    /// the same one `Command.unavailableReason` already draws between *absent* and *unavailable now*.
    ///
    /// **Resting order is usage-ranked, and the list is not truncated.** It used to stop at 40 in
    /// catalogue order, which by the time the catalogue reached 64 implemented commands meant a
    /// quarter of the browser was invisible until you already knew its name — and the visible quarter
    /// began with "About CrabScape". Ordering by what the person actually invokes makes the top of the
    /// list useful; showing everything keeps the rest reachable. `limit` exists for callers that
    /// genuinely need a short list, not as a default.
    public func paletteCommands(
        matching query: String,
        usage: CommandUsage = .empty,
        now: Date = Date(),
        limit: Int? = nil
    ) -> [Command] {
        let isResting = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard isResting else { return search(query, usage: usage, now: now, limit: limit ?? 12) }

        let ranked = commands.enumerated()
            .filter { !CommandCatalog.isUnimplemented($0.element.id) }
            .sorted { left, right in
                let leftScore = usage.score(for: left.element.id, now: now)
                let rightScore = usage.score(for: right.element.id, now: now)
                if leftScore != rightScore { return leftScore > rightScore }
                return left.offset < right.offset
            }
            .map(\.element)

        return limit.map { Array(ranked.prefix($0)) } ?? ranked
    }

    /// Categories that actually have commands, in menu-bar order.
    public var categoriesInUse: [CommandCategory] {
        CommandCategory.allCases
            .filter { category in commands.contains { $0.category == category } }
            .sorted { $0.menuOrder < $1.menuOrder }
    }

    /// IDs that appear more than once. Should always be empty; the registry cannot fix a
    /// duplicate (one command wins arbitrarily), so it exposes the problem instead of hiding it.
    public var duplicateIDs: [CommandID] {
        var seen = Set<CommandID>()
        var duplicates = Set<CommandID>()
        for command in commands where !seen.insert(command.id).inserted {
            duplicates.insert(command.id)
        }
        return duplicates.sorted { $0.rawValue < $1.rawValue }
    }

    public var shortcuts: [(CommandID, KeyChord)] {
        commands.compactMap { command in command.shortcut.map { (command.id, $0) } }
    }

    /// Two commands bound to the same chord — a real bug, and one that is silent until a user
    /// presses it. Surfaced rather than resolved arbitrarily.
    public var conflictingShortcuts: [(KeyChord, [CommandID])] {
        var byChord: [KeyChord: [CommandID]] = [:]
        for (id, chord) in shortcuts {
            byChord[chord, default: []].append(id)
        }
        return byChord
            .filter { $0.value.count > 1 }
            .map { ($0.key, $0.value.sorted { $0.rawValue < $1.rawValue }) }
            .sorted { $0.0.displayString < $1.0.displayString }
    }

    // MARK: Search

    /// Ranked fuzzy-ish search over title, keywords and id.
    ///
    /// Deterministic by construction: equal relevance falls back to usage, then to registry order, so
    /// the list never reshuffles between keystrokes for the same query. Usage is a **tie-break and
    /// never outweighs relevance** — a weak keyword match must not outrank an exact title because it
    /// was used more often. An agent and a human with the same usage history get the same answer.
    public func search(
        _ query: String,
        usage: CommandUsage = .empty,
        now: Date = Date(),
        limit: Int = 12
    ) -> [Command] {
        let needle = Self.normalise(query)
        guard !needle.isEmpty else { return Array(commands.prefix(limit)) }

        var hits: [(index: Int, command: Command, score: Int, habit: Double)] = []
        for (index, command) in commands.enumerated() {
            if let score = Self.score(command, needle: needle) {
                hits.append((index, command, score, usage.score(for: command.id, now: now)))
            }
        }
        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.habit != $1.habit { return $0.habit > $1.habit }
            return $0.index < $1.index
        }
        return hits.prefix(limit).map(\.command)
    }

    static func normalise(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Higher is better; `nil` means no match.
    private static func score(_ command: Command, needle: String) -> Int? {
        let title = normalise(command.title)
        if title == needle { return 1_000 }
        if title.hasPrefix(needle) { return 900 }
        if title.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) { return 800 }
        if title.contains(needle) { return 700 }

        var best: Int?
        for keyword in command.keywords {
            let normalised = normalise(keyword)
            let score: Int
            if normalised == needle {
                score = 620
            } else if normalised.hasPrefix(needle) {
                score = 560
            } else if normalised.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) {
                // A multi-word keyword like "Task Manager" must still answer to "manager".
                score = 520
            } else if normalised.contains(needle) {
                score = 420
            } else {
                continue
            }
            best = max(best ?? 0, score)
        }

        // The id is searchable last: `cmd.newTab` answers to "newtab".
        let identifier = normalise(command.id.rawValue.replacingOccurrences(of: "cmd.", with: ""))
        if identifier.contains(needle) {
            best = max(best ?? 0, 300)
        }
        return best
    }
}
