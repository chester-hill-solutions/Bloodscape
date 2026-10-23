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
    /// v2 — three explicit tiers (`topApps` / `pinned` / `unpinned`); the boolean is gone.
    ///
    /// This mirrors the real `Arc.sdef` `location` enum (`topApp | pinned | unpinned`), and it
    /// exists so the migration path is exercised by a test rather than assumed.
    public static let current = 2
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

public enum WorkspaceMigration {
    /// v1 → v2: lift items flagged `isFavorite` out of `pinned` into the new `topApps` tier,
    /// preserving their relative order, and leave everything else where it was.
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
}
