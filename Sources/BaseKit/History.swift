import EngineBridge
import Foundation

/// One visited page.
public struct HistoryEntry: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public var url: URL
    public var title: String
    public var visitedAt: Date
    public var visitCount: Int

    /// The profile the visit happened in, when one was recorded.
    ///
    /// Optional on purpose, and `nil` is a *real value* rather than "unknown": it means the entry is
    /// **unattributed** — written before this was tracked, or written by a profile nobody can name.
    /// Unattributed entries belong to no one in particular, which is why the profile-scoped query
    /// (`search(_:limit:inProfile:)`) never returns them. The safe direction for a scoped reader is to
    /// see *less*, so an entry with no owner must not be handed to one (`AGENT-SURFACE.md` §6, SR-9).
    public var profileID: EngineProfileID?

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        profileID: EngineProfileID? = nil,
        visitedAt: Date = Date(),
        visitCount: Int = 1
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.profileID = profileID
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

    /// Records a visit, or updates the existing entry for that URL **in that profile**.
    ///
    /// `profileID` is optional only so that a caller with no profile to name does not have to invent
    /// one; the app always has one and always passes it. Two profiles visiting the same address get
    /// two entries, because they are two different facts — the dedupe is per `(url, profile)`, not per
    /// URL, so neither profile's visit erases the other's attribution.
    @discardableResult
    public mutating func record(
        _ url: URL,
        title: String,
        profileID: EngineProfileID? = nil,
        at date: Date = Date()
    ) -> Bool {
        guard Self.isRecordable(url) else { return false }

        if let index = entries.firstIndex(where: { $0.url == url && $0.profileID == profileID }) {
            var existing = entries.remove(at: index)
            existing.visitedAt = date
            existing.visitCount += 1
            // A page that later reports a real title should upgrade a placeholder.
            if !title.isEmpty { existing.title = title }
            entries.insert(existing, at: 0)
            return true
        }

        entries.insert(HistoryEntry(url: url, title: title, profileID: profileID, visitedAt: date), at: 0)
        if entries.count > limit {
            entries.removeLast(entries.count - limit)
        }
        return true
    }

    public mutating func removeAll() {
        entries.removeAll()
    }

    /// Re-points stored rows at this launch's profile ids.
    ///
    /// Profile ids are minted per launch, so a row written last launch names a profile this launch
    /// does not have; the agent's scoped reads then answer "nothing" while the person's unscoped UI
    /// still shows the data, and a revisit duplicates the row because dedupe is `(url, profileID)`.
    /// The mapping is the one `alignProfiles` produced. Returns how many rows changed, so the caller
    /// only rewrites the file when there is something to write.
    @discardableResult
    public mutating func remapProfiles(_ mapping: [EngineProfileID: EngineProfileID]) -> Int {
        guard !mapping.isEmpty else { return 0 }
        var changed = 0
        for index in entries.indices {
            guard let id = entries[index].profileID, let fresh = mapping[id] else { continue }
            entries[index].profileID = fresh
            changed += 1
        }
        return changed
    }

    /// Whether a URL belongs in history at all.
    public static func isRecordable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        guard scheme == "http" || scheme == "https" else { return false }
        // `https://` with no host is not a page anyone visited.
        return !(url.host() ?? "").isEmpty
    }

    // MARK: Querying

    /// Every recorded visit, newest first — the **person's** view, and the unscoped one.
    ///
    /// Unscoped by design: it is their machine and their log, so the history panel and the omnibox read
    /// this form. The agent surface must never reach it — it reads
    /// ``recent(limit:inProfile:)``/``search(_:limit:inProfile:)``, which is what makes "bound to one
    /// profile" true of history and not only of tabs (`SECURITY-REVIEW.md` SR-9).
    public func recent(limit: Int = 20) -> [HistoryEntry] {
        Array(entries.prefix(limit))
    }

    /// Matches title or address, most recent first. Ranked so a title hit beats a URL hit —
    /// people remember what a page was called far more often than its path.
    public func search(_ query: String, limit: Int = 20) -> [HistoryEntry] {
        Self.match(in: entries, query: query, limit: limit)
    }

    /// One profile's visits, newest first — the **scoped** view, and the only one an agent gets.
    ///
    /// This exists because history had no owner (`SECURITY-REVIEW.md` SR-9): every visit was written to
    /// one log and read back unscoped, so an agent bound to its own profile could enumerate the person's
    /// browsing — the same class of reach SR-1/SR-2/SR-7 closed for tabs and titles — through a
    /// capability (`read:sidebar`) that every session holds.
    ///
    /// Unattributed entries (`profileID == nil`) are **not** returned: they predate attribution, so
    /// nobody can say whose they are, and the safe answer for a scoped reader is to see nothing rather
    /// than to guess.
    public func recent(limit: Int = 20, inProfile profileID: EngineProfileID) -> [HistoryEntry] {
        Array(entries.lazy.filter { $0.profileID == profileID }.prefix(limit))
    }

    /// As ``search(_:limit:)``, but confined to one profile — see ``recent(limit:inProfile:)``.
    public func search(_ query: String, limit: Int = 20, inProfile profileID: EngineProfileID) -> [HistoryEntry] {
        Self.match(in: entries.filter { $0.profileID == profileID }, query: query, limit: limit)
    }

    /// The ranking both `search` forms share, so a scoped answer cannot rank differently from an
    /// unscoped one — a match's score is a property of the entry, not of who is asking.
    private static func match(in entries: [HistoryEntry], query: String, limit: Int) -> [HistoryEntry] {
        let needle = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard !needle.isEmpty else { return Array(entries.prefix(limit)) }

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
