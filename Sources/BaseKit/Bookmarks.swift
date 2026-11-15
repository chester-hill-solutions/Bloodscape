import EngineBridge
import Foundation

/// One saved page.
///
/// Bookmarks are deliberately **not** the sidebar's Favourites tier. A favourite is a live tab that
/// stays open in a space; a bookmark is a durable link that survives the tab being closed and is not
/// part of any space. `HANDOVER.md` §F records that distinction, and the agent contract promises
/// `list_bookmarks`/`add_bookmark`, which need a real store to answer.
public struct Bookmark: Identifiable, Sendable, Codable, Equatable {
    public let id: UUID
    public var url: URL
    public var title: String
    public var createdAt: Date
    /// The profile that saved it, when one was recorded.
    ///
    /// Optional for the same reason `HistoryEntry.profileID` is: `nil` means **unattributed**, and a
    /// profile-scoped reader must not claim it. Bookmarks are the person's, but the agent surface can
    /// read them, so the same "safe direction is to see less" rule applies (`SECURITY-REVIEW.md` SR-9).
    public var profileID: EngineProfileID?

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        profileID: EngineProfileID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.profileID = profileID
        self.createdAt = createdAt
    }

    /// A display title with the same fallback chain the rest of the product uses.
    public var displayTitle: String {
        title.isEmpty ? (url.host() ?? url.absoluteString) : title
    }
}

/// A bounded, newest-first bookmark list with per-URL de-duplication.
///
/// Two rules mirror `HistoryStore`, for the same reasons:
///   * **A bookmarked URL is bookmarked once.** Re-adding updates the title rather than duplicating.
///   * **Only navigable pages are bookmarked.** `about:blank` and internal schemes are not addresses
///     a person can return to.
public struct BookmarkStore: Sendable {

    public struct Snapshot: Codable, Sendable {
        public var bookmarks: [Bookmark]
        public init(bookmarks: [Bookmark]) { self.bookmarks = bookmarks }
    }

    public let fileURL: URL
    public let limit: Int
    public private(set) var bookmarks: [Bookmark]
    public private(set) var recoveryURL: URL?
    public private(set) var loadError: String?
    private var canSave = true

    public init(fileURL: URL, limit: Int = 5_000, bookmarks: [Bookmark] = []) {
        self.fileURL = fileURL
        self.limit = limit
        self.bookmarks = bookmarks
    }

    /// Starts empty when the file is absent. A damaged file is copied before any replacement
    /// save; if reading or preserving the original fails, writes stay blocked for this store.
    public static func load(from fileURL: URL, limit: Int = 5_000) -> BookmarkStore {
        var store = BookmarkStore(fileURL: fileURL, limit: limit)
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return store
        } catch {
            store.canSave = false
            store.loadError = "Saved bookmarks could not be read. The original is unchanged; new bookmarks cannot be saved."
            return store
        }
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            let sorted = snapshot.bookmarks.sorted { $0.createdAt > $1.createdAt }
            store.bookmarks = Array(sorted.prefix(limit))
        } catch {
            let backup = fileURL.deletingLastPathComponent().appendingPathComponent(
                fileURL.deletingPathExtension().lastPathComponent + ".recovery-" + UUID().uuidString.lowercased() + ".json"
            )
            do {
                try data.write(to: backup, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                store.recoveryURL = backup
                store.loadError = "Saved bookmarks could not be opened. The original is preserved in " + backup.lastPathComponent + ". New bookmarks can be saved."
            } catch {
                store.canSave = false
                store.loadError = "Saved bookmarks could not be backed up. The original is unchanged; new bookmarks cannot be saved."
            }
        }
        return store
    }

    // MARK: Mutation

    /// Saves a URL. Returns `false` for an unbookmarkable URL; `true` for a new bookmark **or** a
    /// title update on one that was already saved, so callers can treat both as success.
    @discardableResult
    public mutating func add(
        _ url: URL,
        title: String,
        profileID: EngineProfileID? = nil,
        at date: Date = Date()
    ) -> Bool {
        guard Self.isBookmarkable(url) else { return false }

        if let index = bookmarks.firstIndex(where: { $0.url == url }) {
            // Keep the newest title, but do not duplicate or reorder: the bookmark's identity is the
            // URL and its original save time is the honest "added" date.
            if !title.isEmpty { bookmarks[index].title = title }
            bookmarks[index].profileID = profileID ?? bookmarks[index].profileID
            return true
        }

        bookmarks.insert(Bookmark(url: url, title: title, profileID: profileID, createdAt: date), at: 0)
        if bookmarks.count > limit {
            bookmarks.removeLast(bookmarks.count - limit)
        }
        return true
    }

    /// Removes by URL. Returns whether anything was removed.
    @discardableResult
    public mutating func remove(url: URL) -> Bool {
        let before = bookmarks.count
        bookmarks.removeAll { $0.url == url }
        return bookmarks.count != before
    }

    @discardableResult
    public mutating func remove(id: UUID) -> Bool {
        let before = bookmarks.count
        bookmarks.removeAll { $0.id == id }
        return bookmarks.count != before
    }

    public mutating func removeAll() {
        bookmarks.removeAll()
    }

    // MARK: Querying

    public func contains(_ url: URL) -> Bool {
        bookmarks.contains { $0.url == url }
    }

    /// Every bookmark, newest first — the **person's** unscoped view.
    public func recent(limit: Int = 20) -> [Bookmark] {
        Array(bookmarks.prefix(limit))
    }

    /// One profile's bookmarks, newest first — the safest form for the agent surface.
    public func recent(limit: Int = 20, inProfile profileID: EngineProfileID) -> [Bookmark] {
        Array(bookmarks.lazy.filter { $0.profileID == profileID }.prefix(limit))
    }

    /// Matches title or address, newest first; a title hit outranks an address hit.
    public func search(_ query: String, limit: Int = 20) -> [Bookmark] {
        Self.match(in: bookmarks, query: query, limit: limit)
    }

    public func search(_ query: String, limit: Int = 20, inProfile profileID: EngineProfileID) -> [Bookmark] {
        Self.match(in: bookmarks.filter { $0.profileID == profileID }, query: query, limit: limit)
    }

    private static func match(in bookmarks: [Bookmark], query: String, limit: Int) -> [Bookmark] {
        let needle = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        guard !needle.isEmpty else { return Array(bookmarks.prefix(limit)) }

        var hits: [(index: Int, bookmark: Bookmark, score: Int)] = []
        for (index, bookmark) in bookmarks.enumerated() {
            let title = bookmark.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let url = bookmark.url.absoluteString.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)

            let score: Int
            if title.hasPrefix(needle) { score = 400 }
            else if title.contains(needle) { score = 300 }
            else if url.hasPrefix(needle) { score = 200 }
            else if url.contains(needle) { score = 100 }
            else { continue }
            hits.append((index, bookmark, score))
        }

        hits.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return hits.prefix(limit).map(\.bookmark)
    }

    /// Whether a URL is worth saving. Same boundary as history: an engine placeholder is not a page.
    public static func isBookmarkable(_ url: URL) -> Bool {
        HistoryStore.isRecordable(url)
    }

    // MARK: Persistence

    public func save() throws {
        guard canSave else { throw StoreError.writeFailed(loadError ?? "Bookmark writing is unavailable.") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(Snapshot(bookmarks: bookmarks))
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }

    /// Re-points stored rows at this launch's profile ids, mirroring `HistoryStore.remapProfiles`:
    /// profile ids are minted per launch, so a bookmark saved last launch names a profile this launch
    /// does not have, and a scoped read would answer "nothing" while a re-save would duplicate.
    @discardableResult
    public mutating func remapProfiles(_ mapping: [EngineProfileID: EngineProfileID]) -> Int {
        guard !mapping.isEmpty else { return 0 }
        var changed = 0
        for index in bookmarks.indices {
            guard let id = bookmarks[index].profileID, let fresh = mapping[id] else { continue }
            bookmarks[index].profileID = fresh
            changed += 1
        }
        return changed
    }
}
