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
    /// v4 — a space carries an `arrangement` (`row` | `column`) and each pane an optional `share`.
    ///
    /// Versions exist so a transformation is **exercised by a test rather than assumed**. The two
    /// that genuinely transform data (v1 → v2, v2 → v3) each have a migration doing real work.
    /// **v3 → v4 is the deliberate exception:** its fields are additive and it moves nothing, but it
    /// is still a version because a pane's `share` *round-trips* — a v3-only build decoding a v4 file
    /// would silently ignore the key and then write the file back without it, losing part of the
    /// layout with nothing to show for it. Bumping the version makes an older build **refuse** the
    /// file instead. `migrateV3` therefore has nothing to transform and says so, rather than
    /// inventing a transformation to look busy; the "no visible change" contract is proven by a test
    /// driven from a real v3 payload.
    /// v5 — durable work and person review. Older builds must refuse rather than discard results.
    /// v6 — nested pane placement. Older builds must refuse rather than flatten mixed splits.
    /// v7 — a pane may carry a `customWidth` that overrides its preset for rendering. Additive,
    ///      but it round-trips, so an older build must refuse rather than silently drop it — the
    ///      v3 → v4 `share` argument, applied again.
    public static let current = 7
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
        case 6:
            return try WorkspaceMigration.migrateV6(data: data)
        case 5:
            do {
                return try JSONDecoder().decode(StoreEnvelope<Workspace>.self, from: data).document
            } catch {
                throw StoreError.corrupt("v5 decode failed: \(error)")
            }
        case 4:
            return try WorkspaceMigration.migrateV4(data: data)
        case 3:
            return try WorkspaceMigration.migrateV3(data: data)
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
    /// The new inbox is empty for a v4 file; every existing browser value stays unchanged.
    static func migrateV4(data: Data) throws -> Workspace {
        do {
            return try JSONDecoder().decode(StoreEnvelope<Workspace>.self, from: data).document
        } catch {
            throw StoreError.corrupt("v4 decode failed: \(error)")
        }
    }

    // MARK: - v6 → v7

    /// v6 → v7: identity, by construction — the same argument `migrateV3` makes for v4.
    ///
    /// v7 adds one field, a pane's optional `customWidth`, and moves nothing. Every v6 pane
    /// already *means* "no custom width" — that is exactly what every pane did before the field
    /// existed — so the whole transformation is the `decodeIfPresent` in `ContentPane.init(from:)`,
    /// which reads an absent key as `nil`. Decoding through the **current** model is what makes
    /// that hold by construction rather than by luck: a v6 file is a v7 file that omits one key,
    /// and the file's version is what tells `load()` to expect the omission.
    ///
    /// The version bump is the half that does the work. The field round-trips, so a v6-only build
    /// decoding this file would silently ignore the key and write the file back without it, losing
    /// the width with nothing to show for it — the exact loss the v3 → v4 `share` bump refuses on
    /// behalf of an additive-but-durable field, which is why the precedent applies and
    /// `Workspace.swift:278`'s "additive optionals need no bump" does not.
    static func migrateV6(data: Data) throws -> Workspace {
        do {
            return try JSONDecoder().decode(StoreEnvelope<Workspace>.self, from: data).document
        } catch {
            throw StoreError.corrupt("v6 decode failed: \(error)")
        }
    }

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

    // MARK: v3 → v4

    /// v3 → v4: identity, by construction.
    ///
    /// Unlike v1 → v2 (favourites moved between tiers) and v2 → v3 (panes moved between owners), this
    /// version adds two fields and changes no structure. Every v3 pane already *means* `.row` with no
    /// share — that is exactly what the content area did before either field existed — so the whole
    /// transformation is the two tolerant defaults in `Space.init(from:)` and `ContentPane.init(from:)`,
    /// which read an absent `arrangement` as `.row` and an absent `share` as `nil`.
    ///
    /// Writing a private `WorkspaceV3` shape to re-spell those keys would be a second decoder for an
    /// answer the model already gives, and this repo deletes second paths rather than adding them.
    /// Decoding through the **current** model is also what makes the contract hold by construction
    /// rather than by luck: a v3 file is a v4 file that simply omits two keys, and the file's version
    /// is what tells `load()` to expect the omission.
    static func migrateV3(data: Data) throws -> Workspace {
        do {
            return try JSONDecoder().decode(StoreEnvelope<Workspace>.self, from: data).document
        } catch {
            throw StoreError.corrupt("v3 decode failed: \(error)")
        }
    }
}
