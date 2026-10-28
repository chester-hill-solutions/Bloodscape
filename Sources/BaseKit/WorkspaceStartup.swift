import Foundation

/// Loads durable browser data before applying the independent "reopen tabs" preference.
public struct WorkspaceStartup: Sendable {
    public var workspace: Workspace
    public var store: WorkspaceStore?
    public var isFreshStart: Bool
    public var notice: String?
    public var recoveryURL: URL?

    public static func load(store: WorkspaceStore?, restoringTabs: Bool) -> Self {
        guard let store else { return fresh(store: nil) }
        guard FileManager.default.fileExists(atPath: store.url.path) else { return fresh(store: store) }
        do {
            return prepared(try store.load(), store: store, restoringTabs: restoringTabs)
        } catch {
            // Original bytes remain untouched. Continue autosaving new work to a separate file,
            // and reuse the newest valid recovery on a later launch if the original still fails.
            let directory = store.url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            let prefix = store.url.deletingPathExtension().lastPathComponent + ".recovery-"
            let candidates = (try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let recoveries = candidates.map { directory.appendingPathComponent($0.lastPathComponent) }
                .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "json" }
                .sorted { left, right in
                    let lhs = (try? left.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let rhs = (try? right.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return lhs == rhs ? left.lastPathComponent < right.lastPathComponent : lhs > rhs
                }
            for recovery in recoveries {
                let recoveryStore = WorkspaceStore(url: recovery)
                if let loaded = try? recoveryStore.load() {
                    var state = prepared(loaded, store: recoveryStore, restoringTabs: restoringTabs)
                    state.recoveryURL = recovery
                    state.notice = "The saved workspace could not be opened. Its original file is preserved. New work is saved in " + recovery.lastPathComponent + "."
                    return state
                }
            }
            let recovery = directory.appendingPathComponent(prefix + UUID().uuidString.lowercased() + ".json")
            var state = fresh(store: WorkspaceStore(url: recovery))
            state.recoveryURL = recovery
            state.notice = "The saved workspace could not be opened. Its original file is preserved. New work is saved in " + recovery.lastPathComponent + "."
            return state
        }
    }

    private static func fresh(store: WorkspaceStore?) -> Self {
        Self(workspace: .bootstrap(defaultProfileID: .mint()), store: store, isFreshStart: true)
    }

    private static func prepared(_ loaded: Workspace, store: WorkspaceStore, restoringTabs: Bool) -> Self {
        var workspace = loaded
        if workspace.windows.isEmpty {
            let bootstrap = Workspace.bootstrap(defaultProfileID: workspace.defaultProfileID ?? .mint())
            if workspace.profiles.isEmpty { workspace.profiles = bootstrap.profiles }
            workspace.windows = bootstrap.windows
        }
        guard !restoringTabs else { return Self(workspace: workspace, store: store, isFreshStart: false) }

        // Keep saved work, profiles, space organization, favorites, pins and closed-tab history.
        // Only ordinary open tabs are archived, and no previous pane is loaded automatically.
        var archived = Set(workspace.archive.map(\.id))
        for windowIndex in workspace.windows.indices {
            for spaceIndex in workspace.windows[windowIndex].spaces.indices {
                let space = workspace.windows[windowIndex].spaces[spaceIndex]
                let isPrivate = workspace.profile(space.profileID).map { $0.isIncognito && !$0.isAgentProfile } ?? true
                let openTabs = space.unpinned.filter { if case .tab = $0.content { true } else { false } }
                if !isPrivate {
                    for item in openTabs where archived.insert(item.id).inserted { workspace.archive.append(ArchivedItem(item: item)) }
                }
                workspace.windows[windowIndex].spaces[spaceIndex].unpinned.removeAll { if case .tab = $0.content { true } else { false } }
                workspace.windows[windowIndex].spaces[spaceIndex].content = []
                workspace.windows[windowIndex].spaces[spaceIndex].activePaneID = nil
            }
            if let space = workspace.windows[windowIndex].spaces.first(where: { $0.profileID == workspace.defaultProfileID })
                ?? workspace.windows[windowIndex].spaces.first {
                workspace.windows[windowIndex].activeSpaceID = space.id
                _ = workspace.openTab(url: nil, in: space.id)
            }
        }
        return Self(workspace: workspace, store: store, isFreshStart: true,
                    notice: "Started with a fresh tab. Saved work, pins and archived tabs are preserved.")
    }
}
