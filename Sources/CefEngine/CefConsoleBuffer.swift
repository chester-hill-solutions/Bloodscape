import EngineBridge
import Foundation

/// A tab's bounded console ring.
///
/// The bounds are the design, not an optimisation: a noisy page can emit messages indefinitely, and a
/// buffer that follows it is a memory leak with a friendly name. Two limits apply together — a count
/// (200 messages) and a byte budget (64 KiB of retained text) — so neither a thousand one-word lines
/// nor one giant object dump can crowd out the other. Each message is capped at 2 KiB before it is
/// stored; a message longer than that is the page's own dump, not a diagnostic a caller can use whole.
///
/// Nothing here is page content that outlives its document: the tab clears the buffer when a new
/// document starts loading, and the type is dropped with the tab.
struct CefConsoleBuffer {
    struct Entry: Equatable {
        var level: EngineConsoleLevel
        var message: String
        var source: String
        var line: Int
        var sequence: Int
    }

    static let capacity = 200
    static let byteBudget = 64 * 1024
    static let messageByteLimit = 2 * 1024

    private(set) var entries: [Entry] = []
    /// How many messages were discarded from the front to stay within the bounds.
    private(set) var dropped = 0
    /// How many messages the tab has emitted since this buffer was last cleared, dropped or not.
    private(set) var total = 0
    private var sequence = 0

    mutating func append(
        level: EngineConsoleLevel, message: String, source: String, line: Int
    ) {
        total += 1
        sequence += 1
        entries.append(
            Entry(
                level: level,
                message: Self.capped(message),
                source: source,
                line: line,
                sequence: sequence
            )
        )
        trim()
    }

    /// The newest `limit` entries at `level` or above, with the buffer's discard counts.
    func snapshot(limit: Int, level: EngineConsoleLevel?) -> EngineConsoleLog {
        let chosen = entries.filter { level == nil || $0.level >= level! }
        let tail = chosen.suffix(max(0, limit))
        return EngineConsoleLog(
            entries: tail.map {
                EngineConsoleEntry(
                    level: $0.level,
                    message: $0.message,
                    source: $0.source,
                    line: $0.line,
                    sequence: $0.sequence
                )
            },
            total: total,
            dropped: dropped,
            matched: chosen.count
        )
    }

    mutating func clear() {
        entries.removeAll(keepingCapacity: false)
        dropped = 0
        total = 0
        sequence = 0
    }

    private mutating func trim() {
        while entries.count > Self.capacity {
            entries.removeFirst()
            dropped += 1
        }
        var bytes = entries.reduce(0) { $0 + $1.message.utf8.count + $1.source.utf8.count }
        while bytes > Self.byteBudget, !entries.isEmpty {
            let removed = entries.removeFirst()
            bytes -= removed.message.utf8.count + removed.source.utf8.count
            dropped += 1
        }
    }

    /// Cuts a message on a **Character** boundary, so a multi-byte glyph is never split into invalid
    /// UTF-8 that the JSON encoder would then have to replace.
    static func capped(_ message: String) -> String {
        guard message.utf8.count > messageByteLimit else { return message }
        var result = ""
        var used = 0
        for character in message {
            let size = String(character).utf8.count
            if used + size > messageByteLimit { break }
            result.append(character)
            used += size
        }
        return result + "…"
    }
}
