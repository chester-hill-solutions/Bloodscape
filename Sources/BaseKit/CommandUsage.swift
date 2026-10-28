import Foundation

/// What the person actually reaches for, so ⌘K can put it within reach.
///
/// The palette used to rest in catalogue order and stop at 40 entries — but the catalogue grew to 64
/// implemented commands, so a quarter of what the browser can do was invisible until you already knew
/// its name. Truncating in *catalogue* order is the worst version of that: the list led with "About
/// CrabScape" and buried Take Over Tab.
///
/// Frequency and recency are the cheapest honest signal for ordering a list of things invoked by name.
/// This is a *hint*, never authority: relevance still decides what a typed query returns, and the
/// full list is always reachable by scrolling.
public struct CommandUsage: Codable, Sendable, Equatable {
    public private(set) var counts: [CommandID: Int]
    public private(set) var lastUsed: [CommandID: Date]

    public init(counts: [CommandID: Int] = [:], lastUsed: [CommandID: Date] = [:]) {
        self.counts = counts
        self.lastUsed = lastUsed
    }

    public static let empty = CommandUsage()

    /// Records one invocation. Called from the single command choke point, so every surface that
    /// performs a command (palette, menu, shortcut, context menu) teaches the same ordering.
    public mutating func record(_ id: CommandID, at date: Date = Date()) {
        counts[id, default: 0] += 1
        lastUsed[id] = date
    }

    /// Higher is better; `0` means never used.
    ///
    /// Recency-weighted frequency with a two-week half-life: a command used often and recently
    /// outranks one used equally often last month, and **anything ever used outranks something never
    /// used** (the `0.5 +` floor keeps a stale habit above a stranger, so the ordering does not churn
    /// every time a familiar command goes quiet for a fortnight).
    public func score(for id: CommandID, now: Date = Date()) -> Double {
        guard let count = counts[id], count > 0 else { return 0 }
        let last = lastUsed[id] ?? now
        let days = max(0, now.timeIntervalSince(last)) / 86_400
        let recency = 1 / (1 + days / 14)
        return Double(count) * (0.5 + recency)
    }

    // MARK: Codable

    /// Keys are `CommandID`s, which are not `String`, so the synthesized encoding would be an
    /// alternating array — unreadable on disk and fragile across Swift versions. Encode the raw
    /// strings instead; the file is small enough that being legible is worth ten lines.
    private enum CodingKeys: String, CodingKey { case counts, lastUsed }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawCounts = try container.decodeIfPresent([String: Int].self, forKey: .counts) ?? [:]
        let rawLastUsed = try container.decodeIfPresent([String: Date].self, forKey: .lastUsed) ?? [:]
        self.init(
            counts: Dictionary(uniqueKeysWithValues: rawCounts.map { (CommandID($0.key), $0.value) }),
            lastUsed: Dictionary(uniqueKeysWithValues: rawLastUsed.map { (CommandID($0.key), $0.value) })
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(
            Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) }),
            forKey: .counts
        )
        try container.encode(
            Dictionary(uniqueKeysWithValues: lastUsed.map { ($0.key.rawValue, $0.value) }),
            forKey: .lastUsed
        )
    }
}

/// Best-effort persistence for ⌘K's ordering.
///
/// Every failure is swallowed, deliberately. This file is a convenience, not a source of truth:
/// losing it costs a slightly worse ordering on the next launch. The workspace, where silence would
/// mean losing tabs, takes the opposite approach — the difference is what is at stake.
public struct CommandUsageStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() -> CommandUsage {
        guard let data = try? Data(contentsOf: url),
              let usage = try? JSONDecoder().decode(CommandUsage.self, from: data) else { return .empty }
        return usage
    }

    public func save(_ usage: CommandUsage) {
        guard let data = try? JSONEncoder().encode(usage) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }
}
