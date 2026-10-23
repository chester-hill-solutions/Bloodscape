import Foundation

/// One visited page.
public struct HistoryEntry: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public var url: URL
    public var title: String
    public var visitedAt: Date
    public var visitCount: Int

    public init(id: UUID = UUID(), url: URL, title: String, visitedAt: Date = Date(), visitCount: Int = 1) {
        self.id = id
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
        self.visitCount = visitCount
    }
}

/// A bounded, most-recent-first visit log.
///
/// Deliberately *not* Chromium's own history database: the engine's history is a browser-wide
/// implementation detail with its own schema, whereas this is product state that the sidebar,
/// the omnibox and (later) the agent surface all read. Keeping our own means we can reason about
/// it, migrate it, and cap it without depending on an engine's internals.
///
/// Two rules matter and both are tested:
///
///   * **Revisiting a page updates it rather than duplicating it.** A history full of the same
///     URL is useless, and it is what a naive append produces.
///   * **Only navigable pages are recorded.** `about:blank` and internal schemes are noise;
///     recording them means "recent" is dominated by empty tabs.
public struct HistoryStore: Sendable {

    public struct Snapshot: Codable, Sendable {
        public var entries: [HistoryEntry]
        public init(entries: [HistoryEntry]) { self.entries = entries }
    }

    public let fileURL: URL
    public let limit: Int
    public private(set) var entries: [HistoryEntry]

    public init(fileURL: URL, limit: Int = 5_000, entries: [HistoryEntry] = []) {
        self.fileURL = fileURL
        self.limit = limit
        self.entries = entries
    }

    /// Loads from disk, tolerating absence *and* corruption.
    ///
    /// A browser that refuses to start because its history file is malformed is worse than one
    /// that starts with an empty history — the file is a convenience, not a source of truth.
    public static func load(from fileURL: URL, limit: Int = 5_000) -> HistoryStore {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return HistoryStore(fileURL: fileURL, limit: limit)
        }
        let sorted = snapshot.entries.sorted { $0.visitedAt > $1.visitedAt }
        return HistoryStore(fileURL: fileURL, limit: limit, entries: Array(sorted.prefix(limit)))
    }

    // MARK: Recording

    /// Records a visit, or updates the existing entry for that URL.
    @discardableResult
    public mutating func record(_ url: URL, title: String, at date: Date = Date()) -> Bool {
        guard Self.isRecordable(url) else { return false }

        if let index = entries.firstIndex(where: { $0.url == url }) {
            var existing = entries.remove(at: index)
            existing.visitedAt = date
            existing.visitCount += 1
            // A page that later reports a real title should upgrade a placeholder.
            if !title.isEmpty { existing.title = title }
            entries.insert(existing, at: 0)
            return true
        }

        entries.insert(HistoryEntry(url: url, title: title, visitedAt: date), at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
        return true
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    /// Whether a URL belongs in history at all.
    public static func isRecordable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        guard scheme == "http" || scheme == "https" else { return false }
        // `https://` with no host is not a page anyone visited.
        return !(url.host() ?? "").isEmpty
    }

    // MARK: Querying

    public func recent(limit: Int = 20) -> [HistoryEntry] {
        Array(entries.prefix(limit))
    }

    /// Matches title or address, most recent first. Ranked so a title hit beats a URL hit —
    /// people remember what a page was called far more often than its path.
    public func search(_ query: String, limit: Int = 20) -> [HistoryEntry] {
        let needle = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard !needle.isEmpty else { return recent(limit: limit) }

        var hits: [(index: Int, entry: HistoryEntry, score: Int)] = []
        for (index, entry) in entries.enumerated() {
            let title = entry.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let url = entry.url.absoluteString.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)

            let score: Int
            if title.hasPrefix(needle) { score = 400 }
            else if title.contains(needle) { score = 300 }
            else if url.hasPrefix(needle) { score = 200 }
            else if url.contains(needle) { score = 100 }
            else { continue }
            hits.append((index, entry, score))
        }

        hits.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return hits.prefix(limit).map(\.entry)
    }

    // MARK: Persistence

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(Snapshot(entries: entries))
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }
}
