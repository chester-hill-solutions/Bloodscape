import EngineBridge
import Foundation

/// One download, as the product sees it.
public struct DownloadItem: Identifiable, Sendable, Codable, Equatable {
    public enum State: String, Sendable, Codable {
        case inProgress
        case completed
        case failed
        case canceled
    }

    /// Product identity, minted when the download is allowed. Distinct from `engineID` because
    /// the engine's identifier is per-process and is meaningless after a relaunch — the same
    /// distinction as `SidebarItemID` vs `EngineTabID`.
    public let id: UUID
    /// Engine-assigned identifier, used only to match progress updates while running.
    public var engineID: UInt32
    public var fileName: String
    public var sourceURL: URL?
    public var destination: URL?
    public var receivedBytes: Int64
    public var totalBytes: Int64
    public var state: State
    public var startedAt: Date

    /// The profile the download was started in, when one was recorded.
    ///
    /// Optional on purpose, and `nil` is a *real value* rather than "unknown": it means the download
    /// is **unattributed** — written before this was tracked, or started by a tab whose profile
    /// nobody could name. Unattributed downloads belong to no one in particular, so the
    /// profile-scoped query (``DownloadStore/recent(limit:inProfile:)``) never returns them. The
    /// same rule and the same direction as ``HistoryEntry/profileID`` (`AGENT-SURFACE.md` §6, SR-9):
    /// a scoped reader sees *less*, never a guess.
    public var profileID: EngineProfileID?

    public init(
        id: UUID = UUID(),
        engineID: UInt32,
        fileName: String,
        sourceURL: URL? = nil,
        destination: URL? = nil,
        receivedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        state: State = .inProgress,
        profileID: EngineProfileID? = nil,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.engineID = engineID
        self.fileName = fileName
        self.sourceURL = sourceURL
        self.destination = destination
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
        self.state = state
        self.profileID = profileID
        self.startedAt = startedAt
    }

    /// 0…1, or `nil` when the length is unknown — "unknown" and "not started" must not look
    /// identical in the UI.
    public var fractionCompleted: Double? {
        guard totalBytes > 0 else { return nil }
        return min(1, max(0, Double(receivedBytes) / Double(totalBytes)))
    }

    public var isActive: Bool { state == .inProgress }
}

/// Choosing where a download lands.
///
/// Two rules, both of which are about not trusting the server:
///
///   * **A suggested filename must not escape the directory.** `Content-Disposition` is
///     attacker-controlled, so `../../.ssh/authorized_keys` is a real attack, not a theoretical
///     one. Path separators are stripped, traversal is impossible, and dotfiles are refused.
///   * **An existing file must not be silently destroyed.** `report.pdf` downloaded twice
///     becomes `report (1).pdf`.
public enum DownloadDestination {

    /// Reduces a server-suggested name to a single, safe filename.
    public static func sanitise(_ suggested: String) -> String {
        // Last component of either separator — handles `../x`, `a/b`, and Windows-style paths.
        //
        // Note the `?? ""`: a name that is *entirely* separators (e.g. `/`) splits into no
        // components at all, so it must fall through to the default rather than survive as a
        // bare separator. The first version of this returned `/`, which the test caught.
        let name = suggested
            .split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .last
            .map(String.init) ?? ""

        var cleaned = name
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // No hidden files: a download that lands as `.bashrc` is a surprise, and dotfiles are
        // how a surprising file becomes a dangerous one.
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }

        if cleaned.isEmpty { cleaned = "download" }
        return String(cleaned.prefix(200))
    }

    /// A path that does not collide with an existing file.
    ///
    /// `exists` is injected so this is testable without touching the filesystem.
    public static func unique(
        in directory: URL,
        preferredName: String,
        exists: (URL) -> Bool
    ) -> URL {
        let name = sanitise(preferredName)
        let candidate = directory.appendingPathComponent(name)
        guard exists(candidate) else { return candidate }

        let nsName = name as NSString
        let ext = nsName.pathExtension
        let base = nsName.deletingPathExtension
        for index in 1...10_000 {
            let suffixed = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let next = directory.appendingPathComponent(suffixed)
            if !exists(next) { return next }
        }
        return candidate
    }
}

/// A bounded, most-recent-first download list.
///
/// Persisted, because "where did that file go?" is a question asked *after* relaunching. Items
/// that were still in progress when the app quit are marked failed on load: a download cannot
/// survive the process that was writing it, and silently showing it as in-progress forever
/// would be a lie.
public struct DownloadStore: Sendable {

    public struct Snapshot: Codable, Sendable {
        public var items: [DownloadItem]
        public init(items: [DownloadItem]) { self.items = items }
    }

    public let fileURL: URL
    public let limit: Int
    public private(set) var items: [DownloadItem]

    public init(fileURL: URL, limit: Int = 500, items: [DownloadItem] = []) {
        self.fileURL = fileURL
        self.limit = limit
        self.items = items
    }

    public static func load(from fileURL: URL, limit: Int = 500) -> DownloadStore {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data)
        else {
            return DownloadStore(fileURL: fileURL, limit: limit)
        }

        // Anything that was mid-flight when the process died is not still running.
        let reconciled = snapshot.items.map { item -> DownloadItem in
            var copy = item
            if copy.state == .inProgress { copy.state = .failed }
            return copy
        }
        return DownloadStore(
            fileURL: fileURL, limit: limit,
            items: Array(reconciled.sorted { $0.startedAt > $1.startedAt }.prefix(limit))
        )
    }

    // MARK: Mutating

    /// Records an allowed download. Returns the new item's product identity.
    ///
    /// `profileID` is optional only so that a caller with no profile to name does not have to invent
    /// one; the app always has one and always passes it. An item recorded without one is
    /// unattributed and will not appear in a profile-scoped read — the safe direction.
    @discardableResult
    public mutating func begin(
        engineID: UInt32,
        fileName: String,
        sourceURL: URL?,
        destination: URL?,
        profileID: EngineProfileID? = nil,
        at date: Date = Date()
    ) -> UUID {
        let item = DownloadItem(
            engineID: engineID,
            fileName: fileName,
            sourceURL: sourceURL,
            destination: destination,
            profileID: profileID,
            startedAt: date
        )
        items.insert(item, at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
        return item.id
    }

    /// Applies a progress report. Returns `false` when no running download matches, which
    /// happens legitimately (a stale engine id, or a report for something already finished) and
    /// must not create a phantom entry.
    @discardableResult
    public mutating func applyProgress(
        engineID: UInt32,
        receivedBytes: Int64,
        totalBytes: Int64,
        isComplete: Bool,
        isCanceled: Bool,
        destination: URL?
    ) -> Bool {
        guard let index = items.firstIndex(where: { $0.engineID == engineID && $0.isActive })
        else { return false }

        items[index].receivedBytes = receivedBytes
        if totalBytes > 0 { items[index].totalBytes = totalBytes }
        if let destination { items[index].destination = destination }
        if let destination { items[index].fileName = destination.lastPathComponent }

        if isComplete {
            items[index].state = .completed
            // Trust the byte count over the reported total: a completed download is complete.
            if items[index].totalBytes > 0 { items[index].receivedBytes = items[index].totalBytes }
        } else if isCanceled {
            items[index].state = .canceled
        }
        return true
    }

    public mutating func removeAll() {
        items.removeAll()
    }

    /// Re-points stored rows at this launch's profile ids. Same rule and reason as
    /// ``HistoryStore/remapProfiles(_:)``: the id is written per launch and must be resolved before
    /// the agent's scoped reads can see the row.
    @discardableResult
    public mutating func remapProfiles(_ mapping: [EngineProfileID: EngineProfileID]) -> Int {
        guard !mapping.isEmpty else { return 0 }
        var changed = 0
        for index in items.indices {
            guard let id = items[index].profileID, let fresh = mapping[id] else { continue }
            items[index].profileID = fresh
            changed += 1
        }
        return changed
    }

    // MARK: Querying

    public func recent(limit: Int = 50) -> [DownloadItem] {
        Array(items.prefix(limit))
    }

    /// One profile's downloads, newest first — the **scoped** view, and the only one an agent gets.
    ///
    /// This mirrors ``HistoryStore/recent(limit:inProfile:)`` and exists for the same reason
    /// (`SECURITY-REVIEW.md` SR-9's rule, applied to the other product-wide store): every download
    /// was written to one log and read back unscoped, so a session bound to its own profile could
    /// enumerate the person's downloads — reading a `source_url` the page chose and a `file_name`
    /// the server suggested, both page-authored, through a capability every session holds.
    ///
    /// Unattributed downloads (`profileID == nil`) are **not** returned: they predate attribution,
    /// so nobody can say whose they are, and the safe answer for a scoped reader is to see nothing
    /// rather than guess.
    public func recent(limit: Int = 50, inProfile profileID: EngineProfileID) -> [DownloadItem] {
        Array(items.lazy.filter { $0.profileID == profileID }.prefix(limit))
    }

    public var activeCount: Int {
        items.count { $0.isActive }
    }

    // MARK: Persistence

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(Snapshot(items: items))
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }
}
