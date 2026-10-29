import BaseKit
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
