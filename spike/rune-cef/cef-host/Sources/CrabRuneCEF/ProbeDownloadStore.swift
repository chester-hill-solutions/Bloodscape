import Foundation

enum ProbeDownloadStoreError: Error, Equatable {
    case rootMustBeFileURL
    case rootMustNotBeSymbolicLink
    case rootMustBeDirectory
    case destinationEscapesRoot
}

/// Allocates private, app-owned destination paths for the disposable CEF probe.
/// It never creates or writes the downloaded file itself.
final class ProbeDownloadStore {
    private struct DownloadKey: Hashable {
        let browserID: Int32
        let downloadID: UInt32
    }

    private let sessionDirectory: URL
    private var destinations: [DownloadKey: URL] = [:]
    private let lock = NSLock()

    init(root: URL) throws {
        guard root.isFileURL else {
            throw ProbeDownloadStoreError.rootMustBeFileURL
        }

        let fileManager = FileManager.default
        let root = root.standardizedFileURL
        if fileManager.fileExists(atPath: root.path) {
            let values = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink != true else {
                throw ProbeDownloadStoreError.rootMustNotBeSymbolicLink
            }
            guard values.isDirectory == true else {
                throw ProbeDownloadStoreError.rootMustBeDirectory
            }
        } else {
            try fileManager.createDirectory(
                at: root,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

        let sessionDirectory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(
            at: sessionDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        self.sessionDirectory = sessionDirectory
    }

    func destination(browserID: Int32, downloadID: UInt32, suggestedName: String) throws -> URL {
        let key = DownloadKey(browserID: browserID, downloadID: downloadID)
        lock.lock()
        defer { lock.unlock() }

        if let existing = destinations[key] {
            return existing
        }

        let name = Self.safeBasename(suggestedName)
        let downloadDirectory = sessionDirectory.appendingPathComponent(
            "browser-\(browserID)-download-\(downloadID)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: downloadDirectory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        let destination = downloadDirectory.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        guard destination.deletingLastPathComponent() == downloadDirectory.standardizedFileURL else {
            // The sanitizer is deliberately strict; keep this as a final containment guard.
            throw ProbeDownloadStoreError.destinationEscapesRoot
        }
        destinations[key] = destination
        return destination
    }

    func lookup(browserID: Int32, downloadID: UInt32) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return destinations[DownloadKey(browserID: browserID, downloadID: downloadID)]
    }

    private static func safeBasename(_ suggestedName: String) -> String {
        let slashNormalized = suggestedName.replacingOccurrences(of: "\\", with: "/")
        let candidate = slashNormalized.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        let allowed = candidate.unicodeScalars.filter { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || (scalar.value >= 0x30 && scalar.value <= 0x39)
                || scalar == "." || scalar == "_" || scalar == "-"
        }
        let basename = String(String.UnicodeScalarView(allowed.prefix(120)))
        guard !basename.isEmpty, basename != ".", basename != ".." else {
            return "download.bin"
        }
        return basename
    }
}
