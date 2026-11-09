import Foundation
import UniformTypeIdentifiers

/// The person's side of an agent upload: a folder the agent may read **named files** from, never a
/// path it chooses.
///
/// The native file chooser stays person-owned (`CefFileDialogSession`). This is the other half of the
/// same decision: when a person wants an agent to put a particular file into a page, they place it in
/// `<support>/agent-uploads` and grant `upload:file`. The agent then names the file. It cannot read
/// anywhere else, cannot traverse out of the folder, and cannot choose a symlink out of it.
///
/// The folder is the approval, not a cache: it persists across sessions, is created `0700`, and is
/// never swept. A file the person put there is there because they put it there.
enum AgentUploadInbox {
    /// The folder name under the support directory. `crab doctor` and the approval prose name it.
    static let folderName = "agent-uploads"

    /// One file is bounded by what the page bridge can carry honestly. The bytes are base64 in the
    /// injected script, so this is a delivery bound as much as a safety one; a caller that needs a
    /// larger file has to choose a smaller one rather than have the bridge stall.
    static let maximumBytes = 1 * 1024 * 1024

    /// The longest file name accepted. File-system components are far shorter; the bound keeps a
    /// pathological name from becoming a path-sized error message.
    static let maximumNameBytes = 255

    static func root(support: URL) -> URL {
        support.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Creates the inbox if it is missing and ensures it is owner-only.
    ///
    /// Idempotent. A folder that already holds the person's files is not emptied or rewritten; only
    /// its mode is enforced, because another account reading an approved upload would defeat the
    /// boundary as surely as a path escape.
    static func ensure(support: URL, fileManager: FileManager = .default) throws {
        let root = root(support: support)
        do {
            try fileManager.createDirectory(
                at: root, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        } catch {
            throw AgentUploadError.unavailable
        }
    }

    struct File: Sendable, Equatable {
        var name: String
        var mimeType: String
        var data: Data
        /// The canonical URL, for the audit/test seam. Never sent to the page.
        var url: URL
    }

    /// Resolves `name` inside the inbox and reads it, bounded.
    ///
    /// A name, not a path: a slash, `..`, a leading dot or a name longer than
    /// ``maximumNameBytes`` is refused before a URL is built. The resolved path must still be inside
    /// the resolved root, which is what catches a symlink the person (or something else) placed.
    static func read(
        name: String,
        support: URL,
        fileManager: FileManager = .default
    ) throws -> File {
        guard !name.isEmpty,
              name.utf8.count <= maximumNameBytes,
              !name.hasPrefix("."),
              !name.contains("/"),
              !name.contains("\\"),
              (name as NSString).lastPathComponent == name
        else {
            throw AgentUploadError.refused("the name must be a plain file name, not a path")
        }
        try ensure(support: support, fileManager: fileManager)

        let root = root(support: support).standardizedFileURL.resolvingSymlinksInPath()
        let candidate = root.appendingPathComponent(name, isDirectory: false)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        guard isInside(resolved, root) else {
            throw AgentUploadError.refused("the file resolves outside the agent uploads inbox")
        }
        let values: URLResourceValues
        do {
            values = try resolved.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
        } catch {
            throw AgentUploadError.notFound(name)
        }
        guard values.isSymbolicLink != true else {
            throw AgentUploadError.refused("a symlink in the inbox is not uploaded")
        }
        guard values.isRegularFile == true else {
            throw AgentUploadError.refused("only a regular file in the inbox can be uploaded")
        }
        let size = values.fileSize ?? 0
        guard size <= maximumBytes else {
            throw AgentUploadError.tooLarge(maximumBytes)
        }
        let data: Data
        do {
            data = try Data(contentsOf: resolved, options: .mappedIfSafe)
        } catch {
            throw AgentUploadError.notFound(name)
        }
        guard data.count <= maximumBytes else {
            throw AgentUploadError.tooLarge(maximumBytes)
        }
        let mimeType = UTType(filenameExtension: resolved.pathExtension)?.preferredMIMEType
            ?? "application/octet-stream"
        return File(name: name, mimeType: mimeType, data: data, url: resolved)
    }

    /// Containment with the separator, so `/a/agent-uploads2` cannot read as inside
    /// `/a/agent-uploads`. Both paths are already standardized and resolved.
    private static func isInside(_ url: URL, _ directory: URL) -> Bool {
        let base = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        return url.path.hasPrefix(base)
    }
}

enum AgentUploadError: Error, Equatable, Sendable {
    case unavailable
    case notFound(String)
    case tooLarge(Int)
    case refused(String)
}
