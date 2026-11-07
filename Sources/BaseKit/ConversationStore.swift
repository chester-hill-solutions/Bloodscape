import Foundation

public enum ConversationStoreError: Error, CustomStringConvertible {
    case unsupportedVersion(Int), corrupt, writeFailed
    public var description: String {
        switch self {
        case .unsupportedVersion(let version): "Saved conversations use unsupported version \(version). The original archive was preserved; saving is disabled."
        case .corrupt: "Saved conversations could not be read safely. The original archive was preserved; saving is disabled."
        case .writeFailed: "Saved conversations could not be written. The existing archive was preserved; saving is disabled."
        }
    }
}

/// Refuses destructive repair. Every write rechecks an existing file before atomically replacing it.
///
/// **Ownership:** this is a whole-file store. It must be written through the one
/// `SharedConversations` value every window uses, which applies each window's records to the union
/// and writes that. A per-window copy that never loaded another window's conversation would delete
/// it on the next save.
public struct ConversationStore: Sendable {
    public static let schemaVersion = 1
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() throws -> ConversationArchive {
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        let data: Data
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= ConversationArchive.maximumEncodedBytes else { throw ConversationStoreError.corrupt }
            data = try Data(contentsOf: url)
            guard data.count <= ConversationArchive.maximumEncodedBytes else { throw ConversationStoreError.corrupt }
        } catch { throw ConversationStoreError.corrupt }
        struct Probe: Decodable { var schemaVersion: Int }
        guard let version = try? JSONDecoder().decode(Probe.self, from: data).schemaVersion else { throw ConversationStoreError.corrupt }
        guard version == Self.schemaVersion else { throw ConversationStoreError.unsupportedVersion(version) }
        do {
            let archive = try JSONDecoder().decode(StoreEnvelope<ConversationArchive>.self, from: data).document
            return try archive.publicSnapshot(restoring: true)
        } catch { throw ConversationStoreError.corrupt }
    }

    public func save(_ archive: ConversationArchive) throws {
        // A valid in-memory snapshot never gives permission to overwrite an unreadable disk file.
        if FileManager.default.fileExists(atPath: url.path) { _ = try load() }
        let snapshot = try archive.publicSnapshot()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(StoreEnvelope(schemaVersion: Self.schemaVersion, document: snapshot))
        guard data.count <= ConversationArchive.maximumEncodedBytes else { throw ConversationArchiveError.tooLarge }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { throw ConversationStoreError.writeFailed }
    }
}
