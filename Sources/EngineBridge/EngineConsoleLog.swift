import Foundation

/// One page console message's severity, in the surface's own vocabulary.
///
/// Deliberately coarser than CEF's severity ladder: a caller deciding "is this a warning I should
/// read" needs four rungs, not eight, and `default`/`verbose`/`disable` are engine bookkeeping rather
/// than facts about the page. ``Comparable`` is by importance, so `level: .warning` can mean "warning
/// and above" without a second enum.
public enum EngineConsoleLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case debug
    case info
    case warning
    case error

    private var rank: Int {
        switch self {
        case .debug: 0
        case .info: 1
        case .warning: 2
        case .error: 3
        }
    }

    public static func < (lhs: EngineConsoleLevel, rhs: EngineConsoleLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

/// One console message the page emitted, as the engine last heard it.
///
/// `message` is page-authored; `source`/`line` are where the page said it came from, and are equally
/// untrusted. `sequence` is the engine's monotonic order, so a caller can tell which of two identical
/// messages came first.
public struct EngineConsoleEntry: Sendable, Equatable, Codable {
    public var level: EngineConsoleLevel
    public var message: String
    public var source: String
    public var line: Int
    public var sequence: Int

    public init(
        level: EngineConsoleLevel,
        message: String,
        source: String,
        line: Int,
        sequence: Int
    ) {
        self.level = level
        self.message = message
        self.source = source
        self.line = line
        self.sequence = sequence
    }

    enum CodingKeys: String, CodingKey {
        case level, message, source, line, sequence
    }
}

/// A bounded snapshot of one tab's console buffer.
///
/// `entries` is oldest-first; `total` is how many messages the tab emitted **since it loaded**, and
/// `dropped` is how many of those the ring has discarded to stay bounded. A caller that sees
/// `dropped > 0` knows the list is the tail, not the whole history — the same "known prefix" rule the
/// other bounded reads use, inverted because a console is read from the end.
public struct EngineConsoleLog: Sendable, Equatable, Codable {
    public var entries: [EngineConsoleEntry]
    /// Every message the tab emitted since it loaded, whatever the level filter.
    public var total: Int
    /// How many were discarded to keep the ring bounded.
    public var dropped: Int
    /// How many **matched the level filter**, so a caller can tell a complete filtered list from a
    /// prefix without comparing the returned count against its own limit.
    public var matched: Int

    public init(entries: [EngineConsoleEntry], total: Int, dropped: Int, matched: Int) {
        self.entries = entries
        self.total = total
        self.dropped = dropped
        self.matched = matched
    }

    enum CodingKeys: String, CodingKey {
        case entries, total, dropped, matched
    }
}
