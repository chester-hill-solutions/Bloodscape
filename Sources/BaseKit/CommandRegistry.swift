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
    /// Deterministic by construction: ties fall back to registry order, so the list never
    /// reshuffles between keystrokes for the same query. An agent and a human typing the same
    /// thing must get the same answer.
    public func search(_ query: String, limit: Int = 12) -> [Command] {
        let needle = Self.normalise(query)
        guard !needle.isEmpty else { return Array(commands.prefix(limit)) }

        var hits: [(index: Int, command: Command, score: Int)] = []
        for (index, command) in commands.enumerated() {
            if let score = Self.score(command, needle: needle) {
                hits.append((index, command, score))
            }
        }
        hits.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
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
