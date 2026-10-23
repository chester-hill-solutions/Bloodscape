import EngineBridge
import Foundation

public enum StoreError: Error, Equatable {
    case unsupportedVersion(Int)
    case corrupt(String)
    case writeFailed(String)
}

/// On-disk envelope. The schema version lives *outside* the document so it can be read without
/// decoding a payload that may no longer be decodable — which is the whole point of having one.
public struct StoreEnvelope<Document: Codable & Sendable>: Codable, Sendable {
    public var schemaVersion: Int
    public var document: Document

    public init(schemaVersion: Int, document: Document) {
        self.schemaVersion = schemaVersion
        self.document = document
    }
}

private struct VersionProbe: Codable {
    var schemaVersion: Int
}

public enum WorkspaceSchema {
    /// v1 — spaces had `pinned` + `unpinned`, and "favourite" was a boolean *on the item*.
    /// v2 — three explicit tiers (`topApps` / `pinned` / `unpinned`); the boolean is gone. The tiers
    ///      mirror the real `Arc.sdef` `location` enum (`topApp | pinned | unpinned`).
    /// v3 — the panes moved from `Window` onto `Space`. This is the version that makes a space a
    ///      separate instance: before it, switching spaces swapped the sidebar and left the content
    ///      showing the previous space's tabs, because the window owned the one set of panes.
    ///
    /// Versions exist so a transformation is **exercised by a test rather than assumed** — which is
    /// why the two that genuinely transform data (v1 → v2, v2 → v3) have migrations, and the
    /// additive fields do not.
    public static let current = 3
}

/// Loads and saves the workspace, migrating older schemas forward.
public struct WorkspaceStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() throws -> Workspace {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw StoreError.corrupt("cannot read \(url.path): \(error)")
        }

        let version: Int
        do {
            version = try JSONDecoder().decode(VersionProbe.self, from: data).schemaVersion
        } catch {
            throw StoreError.corrupt("no readable schemaVersion: \(error)")
        }

        switch version {
        case WorkspaceSchema.current:
            do {
                return try JSONDecoder().decode(StoreEnvelope<Workspace>.self, from: data).document
            } catch {
                throw StoreError.corrupt("v\(version) decode failed: \(error)")
            }
        case 2:
            return try WorkspaceMigration.migrateV2(data: data)
        case 1:
            return try WorkspaceMigration.migrateV1(data: data)
        default:
            // Refuse rather than guess. A *newer* file from a newer build must not be silently
            // downgraded into data loss.
            throw StoreError.unsupportedVersion(version)
        }
    }

    public func save(_ workspace: Workspace) throws {
        let envelope = StoreEnvelope(schemaVersion: WorkspaceSchema.current, document: workspace)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(envelope)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            // Atomic: a crash mid-write must never leave a half-written workspace behind.
            try data.write(to: url, options: .atomic)
        } catch {
            throw StoreError.writeFailed("\(error)")
        }
    }
}

// MARK: - v1 → v2

/// The v1 shape, kept only so it can be read and migrated.
private enum WorkspaceV1 {
    struct Item: Codable {
        var id: SidebarItemID
        var content: SidebarItemContent
        var isFavorite: Bool
        var customTitle: String?
        var customIconName: String?
        var isArchived: Bool
    }

    struct Space: Codable {
        var id: SpaceID
        var title: String
        var profileID: EngineProfileID
        var theme: SpaceTheme?
        var pinned: [Item]
        var unpinned: [Item]
    }

    struct Window: Codable {
        var id: WindowID
        var mode: WindowMode
        var spaces: [Space]
        var activeSpaceID: SpaceID?
    }

    struct Document: Codable {
        var profiles: [Profile]
        var windows: [Window]
    }
}

// MARK: - v2 → v3

/// The v2 shape, kept only so it can be read and migrated.
private enum WorkspaceV2 {
    struct Space: Codable {
        var id: SpaceID
        var title: String
        var profileID: EngineProfileID
        var theme: SpaceTheme?
        var topApps: [SidebarItem]
        var pinned: [SidebarItem]
        var unpinned: [SidebarItem]
    }

    /// The window **did** own the panes at this version — that is the whole reason for the
    /// migration. `content` is optional because it arrived *additively* after v2 was already on
    /// disk, so a v2 file may predate it entirely.
    struct Window: Codable {
        var id: WindowID
        var mode: WindowMode
        var spaces: [Space]
        var activeSpaceID: SpaceID?
        var content: [ContentPane]?
        var activePaneID: PaneID?
    }

    struct Document: Codable {
        var profiles: [Profile]
        var windows: [Window]
        /// Also absent in the oldest v2 files: `archive` arrived additively too.
        var archive: [ArchivedItem]?
    }
}

public enum WorkspaceMigration {
    /// v1 → v3, via the v2 tier change: lift items flagged `isFavorite` out of `pinned` into the
    /// new `topApps` tier, preserving their relative order, and leave everything else where it was.
    ///
    /// v1 predates the panes entirely (they arrived *after* v2 was on disk), so every space it
    /// produces has **no content**. That is a legitimate state now rather than a hole: the window
    /// shows the space's empty state and the first thing a person does is open a tab. Inventing a
    /// pane here would mean guessing which of their tabs they wanted on screen.
    static func migrateV1(data: Data) throws -> Workspace {
        let v1: WorkspaceV1.Document
        do {
            v1 = try JSONDecoder().decode(StoreEnvelope<WorkspaceV1.Document>.self, from: data).document
        } catch {
            throw StoreError.corrupt("v1 decode failed: \(error)")
        }

        func convert(_ item: WorkspaceV1.Item) -> SidebarItem {
            SidebarItem(
                id: item.id,
                content: item.content,
                customTitle: item.customTitle,
                customIconName: item.customIconName,
                isArchived: item.isArchived
            )
        }

        let windows = v1.windows.map { window in
            let spaces = window.spaces.map { space -> Space in
                // The v1 flag is read here, once, and never stored on the v2 model — v2 says
                // "favourite" by putting the item in the `topApps` list, and nothing else.
                let source = space.pinned
                return Space(
                    id: space.id,
                    title: space.title,
                    profileID: space.profileID,
                    theme: space.theme ?? .default,
                    topApps: source.filter(\.isFavorite).map(convert),
                    pinned: source.filter { !$0.isFavorite }.map(convert),
                    unpinned: space.unpinned.map(convert)
                )
            }
            return Window(
                id: window.id,
                mode: window.mode,
                spaces: spaces,
                activeSpaceID: window.activeSpaceID
            )
        }

        return Workspace(profiles: v1.profiles, windows: windows)
    }

    // MARK: v2 → v3

    /// v2 → v3: the panes move off the window and onto a space.
    ///
    /// The window's `content` belongs to whichever space was active, because that is the space the
    /// person was looking at — and it is the only answer that keeps what was on screen on screen.
    /// Every other space starts empty. The active pane id travels with the panes: a pane id naming a
    /// pane that stayed behind would be meaningless. Note that the *space* id needs no migration —
    /// the window already carried `activeSpaceID`, which is what makes this transformation small.
    static func migrateV2(data: Data) throws -> Workspace {
        let v2: WorkspaceV2.Document
        do {
            v2 = try JSONDecoder().decode(StoreEnvelope<WorkspaceV2.Document>.self, from: data).document
        } catch {
            throw StoreError.corrupt("v2 decode failed: \(error)")
        }
        return liftPanes(from: v2)
    }

    private static func liftPanes(from v2: WorkspaceV2.Document) -> Workspace {
        let windows = v2.windows.map { window -> Window in
            let legacyPanes = window.content ?? []
            let activeID = window.activeSpaceID ?? window.spaces.first?.id

            let spaces = window.spaces.map { space -> Space in
                var migrated = Space(
                    id: space.id,
                    title: space.title,
                    profileID: space.profileID,
                    theme: space.theme ?? .default,
                    topApps: space.topApps,
                    pinned: space.pinned,
                    unpinned: space.unpinned
                )
                if space.id == activeID, !legacyPanes.isEmpty {
                    migrated.content = legacyPanes
                    migrated.activePaneID = window.activePaneID ?? legacyPanes.first?.id
                }
                return migrated
            }
            return Window(id: window.id, mode: window.mode, spaces: spaces, activeSpaceID: activeID)
        }
        return Workspace(profiles: v2.profiles, windows: windows, archive: v2.archive ?? [])
    }
}
