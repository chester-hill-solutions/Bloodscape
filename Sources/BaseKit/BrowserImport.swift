import Foundation
import SQLite3

/// One bookmark a browser profile offers to import.
public struct BrowserImportBookmark: Sendable, Equatable, Identifiable {
    public var id: String { url.absoluteString }
    public var url: URL
    public var title: String

    public init(url: URL, title: String) {
        self.url = url
        self.title = title
    }
}

/// One history row a browser profile offers to import.
public struct BrowserImportHistoryEntry: Sendable, Equatable, Identifiable {
    public var id: String { url.absoluteString }
    public var url: URL
    public var title: String
    public var visitedAt: Date
    public var visitCount: Int

    public init(url: URL, title: String, visitedAt: Date, visitCount: Int) {
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
        self.visitCount = visitCount
    }
}

/// One browser profile found on disk.
public struct BrowserImportProfile: Sendable, Equatable, Identifiable {
    public var id: String
    public var browserName: String
    public var profileName: String
    public var bookmarks: [BrowserImportBookmark]
    public var history: [BrowserImportHistoryEntry]
    public var warnings: [String]

    public init(
        id: String,
        browserName: String,
        profileName: String,
        bookmarks: [BrowserImportBookmark],
        history: [BrowserImportHistoryEntry],
        warnings: [String] = []
    ) {
        self.id = id
        self.browserName = browserName
        self.profileName = profileName
        self.bookmarks = bookmarks
        self.history = history
        self.warnings = warnings
    }

    public var displayName: String { "\(browserName) — \(profileName)" }
}

/// What an import would do, before it does anything. The dry run is the product promise: a person
/// sees the counts and the duplicates before a single tab or history row is written.
public struct BrowserImportPreview: Sendable, Equatable {
    public var profile: BrowserImportProfile
    public var newBookmarks: [BrowserImportBookmark]
    public var newHistory: [BrowserImportHistoryEntry]
    public var duplicateBookmarkCount: Int
    public var duplicateHistoryCount: Int
    public var warnings: [String]

    public init(
        profile: BrowserImportProfile,
        newBookmarks: [BrowserImportBookmark],
        newHistory: [BrowserImportHistoryEntry],
        duplicateBookmarkCount: Int,
        duplicateHistoryCount: Int,
        warnings: [String]
    ) {
        self.profile = profile
        self.newBookmarks = newBookmarks
        self.newHistory = newHistory
        self.duplicateBookmarkCount = duplicateBookmarkCount
        self.duplicateHistoryCount = duplicateHistoryCount
        self.warnings = warnings
    }

    public var hasChanges: Bool { !newBookmarks.isEmpty || !newHistory.isEmpty }
}

/// What an import actually did.
public struct BrowserImportResult: Sendable, Equatable {
    public var importedBookmarks: Int
    public var importedHistory: Int
    public var skippedBookmarks: Int
    public var skippedHistory: Int
    public var spaceID: SpaceID?

    public init(
        importedBookmarks: Int,
        importedHistory: Int,
        skippedBookmarks: Int,
        skippedHistory: Int,
        spaceID: SpaceID?
    ) {
        self.importedBookmarks = importedBookmarks
        self.importedHistory = importedHistory
        self.skippedBookmarks = skippedBookmarks
        self.skippedHistory = skippedHistory
        self.spaceID = spaceID
    }
}

/// Reads Chrome/Chromium-family profile data from disk.
///
/// The source is deliberately **read-only and copied**: Chrome holds its `History` SQLite file open
/// while running, so opening the live file can fail or block. The reader copies the database (and
/// its WAL) to a temporary directory, reads the copy, and removes it. Bookmarks are a plain JSON
/// file and need no copy.
public enum BrowserImportReader {

    public struct BrowserRoot: Sendable, Equatable {
        public var name: String
        public var url: URL
        public init(name: String, url: URL) {
            self.name = name
            self.url = url
        }
    }

    /// The browsers this build knows how to read. Chrome first; the others share its on-disk shape.
    public static func roots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [BrowserRoot] {
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        return [
            BrowserRoot(name: "Google Chrome", url: support.appendingPathComponent("Google/Chrome", isDirectory: true)),
            BrowserRoot(name: "Chromium", url: support.appendingPathComponent("Chromium", isDirectory: true)),
            BrowserRoot(name: "Brave", url: support.appendingPathComponent("BraveSoftware/Brave-Browser", isDirectory: true)),
            BrowserRoot(name: "Microsoft Edge", url: support.appendingPathComponent("Microsoft Edge", isDirectory: true)),
        ]
    }

    /// Every readable profile under the known browser roots.
    public static func profiles(roots: [BrowserRoot]? = nil) -> [BrowserImportProfile] {
        let roots = roots ?? self.roots()
        var result: [BrowserImportProfile] = []
        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: root.url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { continue }
                let name = entry.lastPathComponent
                guard !["Crashpad", "System Profile", "Guest Profile", "ShaderCache", "GrShaderCache"].contains(name)
                else { continue }
                let bookmarksURL = entry.appendingPathComponent("Bookmarks")
                let historyURL = entry.appendingPathComponent("History")
                guard FileManager.default.fileExists(atPath: bookmarksURL.path)
                    || FileManager.default.fileExists(atPath: historyURL.path) else { continue }

                var warnings: [String] = []
                let bookmarks = readBookmarks(bookmarksURL, warnings: &warnings)
                let history = readHistory(historyURL, warnings: &warnings)
                guard !bookmarks.isEmpty || !history.isEmpty || !warnings.isEmpty else { continue }
                result.append(BrowserImportProfile(
                    id: entry.path,
                    browserName: root.name,
                    profileName: name,
                    bookmarks: bookmarks,
                    history: history,
                    warnings: warnings
                ))
            }
        }
        return result.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// A dry run against one profile. Duplicates are counted, not imported.
    public static func preview(
        profile: BrowserImportProfile,
        workspace: Workspace,
        history: HistoryStore,
        historyLimit: Int = 1_000
    ) -> BrowserImportPreview {
        let existingBookmarks = Set(workspace.allItems.compactMap { $0.url?.absoluteString })
        let existingHistory = Set(history.entries.map { $0.url.absoluteString })

        var seenBookmarks = existingBookmarks
        var newBookmarks: [BrowserImportBookmark] = []
        var duplicateBookmarks = 0
        for bookmark in profile.bookmarks {
            let key = bookmark.url.absoluteString
            if seenBookmarks.contains(key) {
                duplicateBookmarks += 1
            } else {
                seenBookmarks.insert(key)
                newBookmarks.append(bookmark)
            }
        }

        var seenHistory = existingHistory
        var newHistory: [BrowserImportHistoryEntry] = []
        var duplicateHistory = 0
        for entry in profile.history {
            let key = entry.url.absoluteString
            if seenHistory.contains(key) {
                duplicateHistory += 1
            } else {
                seenHistory.insert(key)
                newHistory.append(entry)
            }
        }
        if newHistory.count > historyLimit {
            duplicateHistory += newHistory.count - historyLimit
            newHistory = Array(newHistory.prefix(historyLimit))
        }

        return BrowserImportPreview(
            profile: profile,
            newBookmarks: newBookmarks,
            newHistory: newHistory,
            duplicateBookmarkCount: duplicateBookmarks,
            duplicateHistoryCount: duplicateHistory,
            warnings: profile.warnings
        )
    }

    // MARK: Bookmarks

    private static func readBookmarks(_ url: URL, warnings: inout [String]) -> [BrowserImportBookmark] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = object["roots"] as? [String: Any] else {
            if FileManager.default.fileExists(atPath: url.path) {
                warnings.append("Bookmarks could not be read.")
            }
            return []
        }
        var bookmarks: [BrowserImportBookmark] = []
        var seen = Set<String>()
        for key in roots.keys.sorted() {
            guard let node = roots[key] as? [String: Any] else { continue }
            walkBookmark(node, into: &bookmarks, seen: &seen)
        }
        return bookmarks
    }

    private static func walkBookmark(
        _ node: [String: Any],
        into bookmarks: inout [BrowserImportBookmark],
        seen: inout Set<String>
    ) {
        if let children = node["children"] as? [[String: Any]] {
            for child in children { walkBookmark(child, into: &bookmarks, seen: &seen) }
            return
        }
        guard (node["type"] as? String) == "url",
              let raw = node["url"] as? String,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return }
        let key = url.absoluteString
        guard !seen.contains(key) else { return }
        seen.insert(key)
        bookmarks.append(BrowserImportBookmark(url: url, title: (node["name"] as? String) ?? ""))
    }

    // MARK: History

    private static func readHistory(_ url: URL, warnings: inout [String]) -> [BrowserImportHistoryEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let copy = directory.appendingPathComponent("History")
            try FileManager.default.copyItem(at: url, to: copy)
            for suffix in ["-wal", "-shm"] {
                let sidecar = URL(fileURLWithPath: url.path + suffix)
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    try? FileManager.default.copyItem(
                        at: sidecar,
                        to: URL(fileURLWithPath: copy.path + suffix)
                    )
                }
            }
            return readHistoryDatabase(copy)
        } catch {
            warnings.append("History could not be read (is the browser running?): \(error.localizedDescription)")
            return []
        }
    }

    private static func readHistoryDatabase(_ url: URL) -> [BrowserImportHistoryEntry] {
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database else {
            sqlite3_close(database)
            return []
        }
        defer { sqlite3_close(database) }

        let sql = """
            SELECT url, title, visit_count, last_visit_time
            FROM urls
            WHERE hidden = 0
            ORDER BY last_visit_time DESC
            LIMIT 1000
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            sqlite3_finalize(statement)
            return []
        }
        defer { sqlite3_finalize(statement) }

        var entries: [BrowserImportHistoryEntry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let rawURL = sqlite3_column_text(statement, 0) else { continue }
            let urlString = String(cString: rawURL)
            guard let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host(), !host.isEmpty else { continue }
            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
            let visitCount = Int(sqlite3_column_int64(statement, 2))
            let chromeTime = sqlite3_column_int64(statement, 3)
            entries.append(BrowserImportHistoryEntry(
                url: url,
                title: title,
                visitedAt: chromeDate(chromeTime),
                visitCount: max(1, visitCount)
            ))
        }
        return entries
    }

    /// Chrome stores microseconds since 1601-01-01 UTC.
    private static func chromeDate(_ microseconds: Int64) -> Date {
        guard microseconds > 0 else { return Date(timeIntervalSince1970: 0) }
        return Date(timeIntervalSince1970: Double(microseconds) / 1_000_000 - 11_644_473_600)
    }
}
