import BaseKit
import EngineBridge
import Foundation
import Observation

/// One history log for every window.
///
/// `HistoryStore` is a value. Handing the same value to two controllers gave each its own copy, so a
/// visit recorded in the second window did not appear in the first until relaunch. This box is the
/// single owner; a controller's `history` property reads and writes through it, and because the box is
/// observable a change made by any window redraws the views that read it.
@MainActor
@Observable
public final class SharedHistory {
    public private(set) var store: HistoryStore

    public init(_ store: HistoryStore) {
        self.store = store
    }

    /// The write-back half of `BrowserController.history`'s computed setter.
    func replace(_ store: HistoryStore) {
        self.store = store
    }
}

/// One download list for every window — the same sharing rule and the same reason as ``SharedHistory``.
@MainActor
@Observable
public final class SharedDownloads {
    public private(set) var store: DownloadStore

    public init(_ store: DownloadStore) {
        self.store = store
    }

    func replace(_ store: DownloadStore) {
        self.store = store
    }
}

/// One bookmark list for every window — the same sharing rule and the same reason as ``SharedHistory``.
///
/// A bookmark saved in one window must appear in the other's omnibox suggestions and Bookmarks panel
/// immediately, not after a relaunch; a value type handed to each controller would be two copies.
@MainActor
@Observable
public final class SharedBookmarks {
    public private(set) var store: BookmarkStore

    public init(_ store: BookmarkStore) {
        self.store = store
    }

    /// The write-back half of `BrowserController.bookmarks`'s computed setter.
    func replace(_ store: BookmarkStore) {
        self.store = store
    }
}

/// One agent-feedback log for every window — the same sharing rule as ``SharedHistory``.
///
/// Feedback is product-level: a report filed by an agent connected in any window should appear in the
/// panel in every window, and the registry records through this box without needing a controller.
@MainActor
@Observable
public final class SharedFeedback {
    public private(set) var store: AgentFeedbackStore

    public init(_ store: AgentFeedbackStore) {
        self.store = store
    }

    /// The write-back half of `BrowserController.feedback`'s computed setter.
    func replace(_ store: AgentFeedbackStore) {
        self.store = store
    }

    /// Appends and persists one report, returning the stored entry.
    ///
    /// One mutation path for both recorders (the registry in the app, a controller in tests): the
    /// store's own validation throws before anything is written, and the file is only rewritten when
    /// the append succeeded.
    @discardableResult
    func record(
        sessionID: String,
        profileID: EngineProfileID?,
        area: AgentFeedback.Area,
        severity: AgentFeedback.Severity,
        message: String,
        tool: String?,
        suggestion: String?,
        environment: String?
    ) throws -> AgentFeedback {
        var copy = store
        let entry = try copy.append(
            sessionID: sessionID, profileID: profileID, area: area, severity: severity,
            message: message, tool: tool, suggestion: suggestion, environment: environment
        )
        try? copy.save()
        replace(copy)
        return entry
    }
}

/// One durable page-session archive for every window.
///
/// `PageSessionRouter` is a value. Two controllers each loaded the whole file at construction and
/// then saved their own copy, so a session created (or evicted) in one window was invisible to the
/// other until relaunch — and the next whole-file save from the older copy deleted it. This box is
/// the single owner; a controller's `pageSessionRouter` reads and writes through it. The archive is
/// global because the tabs it names are: one workspace, one set of page chats.
@MainActor
@Observable
public final class SharedPageSessions {
    public private(set) var router: PageSessionRouter

    public init(_ router: PageSessionRouter) {
        self.router = router
    }

    /// The write-back half of `BrowserController.pageSessionRouter`'s computed setter.
    func replace(_ router: PageSessionRouter) {
        self.router = router
    }
}

/// One saved-conversation archive for every window.
///
/// The live turns and drafts belong to a window's `PersonTurnModel`; the **saved** records do not.
/// Each model used to hold its own copy of the whole file and write only the ids it happened to know,
/// so a conversation saved in one window was deleted by the next save from another. This box holds
/// the one archive and writes the union; a model contributes and removes only its own records.
@MainActor
@Observable
public final class SharedConversations {
    public private(set) var archive: ConversationArchive
    /// Why writing stopped, if it did. A corrupt or future-version file leaves this set and
    /// ``canWrite`` false for every window — the store's "refuse rather than overwrite" rule.
    public private(set) var storageError: String?
    public private(set) var canWrite: Bool
    @ObservationIgnored private let store: ConversationStore?

    public init(store: ConversationStore?) {
        self.store = store
        guard let store else {
            archive = ConversationArchive()
            canWrite = false
            return
        }
        do {
            archive = try store.load()
            canWrite = true
        } catch {
            archive = ConversationArchive()
            storageError = String(describing: error)
            canWrite = false
        }
    }

    /// Applies one window's saved records to the shared archive and writes the result.
    ///
    /// `removing` is the caller's explicit deletion, not "everything it did not mention": a window
    /// that never loaded another window's row must not remove it. Records are upserted by id, so the
    /// tie-break is **last writer wins per conversation** — the chats are page-owned, and a genuine
    /// concurrent edit of the same chat is the one case where that is the only honest rule.
    ///
    /// Order is stable: surviving records keep their place, new ones are appended. A failed write
    /// leaves the in-memory archive untouched, and a store-level failure disables further writes
    /// rather than letting the next window overwrite a file we could not read.
    func upsert(_ records: [ConversationRecord], removing removed: Set<String>) throws {
        guard canWrite, let store else {
            throw ConversationArchiveError.invalid("archive writing is disabled")
        }
        var byID = Dictionary(uniqueKeysWithValues: archive.conversations.map { ($0.id, $0) })
        for id in removed { byID.removeValue(forKey: id) }
        let existing = Set(archive.conversations.map(\.id))
        for record in records { byID[record.id] = record }

        var ordered = archive.conversations.compactMap { byID[$0.id] }
        ordered += records.filter { !existing.contains($0.id) }.compactMap { byID[$0.id] }
        do {
            let snapshot = try ConversationArchive(conversations: ordered).publicSnapshot()
            try store.save(snapshot)
            archive = snapshot
            storageError = nil
        } catch {
            storageError = String(describing: error)
            if error is ConversationStoreError { canWrite = false }
            throw error
        }
    }
}

/// One settings value and one compiled blocklist for every window.
///
/// Settings are bound directly by the Settings view, and the blocklist is derived from them. A
/// per-window copy meant a change in the second window left the first blocking with the old rules
/// until relaunch, which is exactly the kind of silent disagreement a shared owner removes.
@MainActor
@Observable
public final class SharedSettings {
    private var store: SettingsStore?
    public private(set) var settings: BrowserSettings
    /// Compiled once per change, not once per request: the bundled list is not free to rebuild.
    public private(set) var filterList: FilterList

    public init(store: SettingsStore?) {
        self.store = store
        let settings = store?.settings ?? .default
        self.settings = settings
        self.filterList = FilterList.compiled(for: settings)
    }

    /// Replaces the settings, recompiles the blocklist and writes them out.
    ///
    /// The in-memory value changes before the write, matching `SettingsStore.update`: a failed save
    /// must not silently revert what the person just chose. The thrown error is the caller's cue to
    /// say it will not survive a relaunch.
    public func update(_ new: BrowserSettings) throws {
        guard new != settings else { return }
        settings = new
        filterList = FilterList.compiled(for: new)
        try store?.update(new)
    }
}
