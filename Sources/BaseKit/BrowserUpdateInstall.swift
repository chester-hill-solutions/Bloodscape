import CryptoKit
import Foundation
import Security

/// Everything that can go wrong between "a release is offered" and "the new app is on disk".
///
/// Every case is a sentence a person can act on, because the update panel has nowhere else to send
/// them: a bare `OSStatus` or a `CocoaError` in that panel reads as a broken app.
public enum UpdateInstallError: Error, Sendable, Equatable, CustomStringConvertible {
    case insecureDownload
    case missingDigest
    case downloadFailed(String)
    case downloadTooLarge(Int)
    case digestMismatch(expected: String, actual: String)
    case archiveUnreadable(String)
    case ambiguousArchive(Int)
    case notAnApplication
    case wrongBundleIdentifier(expected: String, actual: String?)
    case invalidBundleVersion
    case notNewer(current: String, candidate: String)
    case signerUnavailable
    case signatureInvalid(Int32)
    case notRunningFromAnApplication
    case installLocationNotWritable(String)
    case installFailed(String)

    public var description: String {
        switch self {
        case .insecureDownload:
            "The update download is not a credential-free HTTPS address, so it was refused."
        case .missingDigest:
            "This release does not publish a SHA-256 digest, so it cannot be verified. Use Download Update instead."
        case .downloadFailed(let reason):
            "The update could not be downloaded: \(reason)"
        case .downloadTooLarge(let limit):
            "The update is larger than the \(limit / 1_048_576) MB limit."
        case .digestMismatch:
            "The downloaded update does not match the published digest. It was discarded and nothing was installed."
        case .archiveUnreadable(let reason):
            "The downloaded update could not be unpacked: \(reason)"
        case .ambiguousArchive(let count):
            "The update archive contains \(count) applications; exactly one is expected."
        case .notAnApplication:
            "The update archive does not contain an application."
        case .wrongBundleIdentifier(let expected, let actual):
            "The update is \(actual ?? "an unknown application"), not \(expected)."
        case .invalidBundleVersion:
            "The update has no readable version."
        case .notNewer(let current, let candidate):
            "The update is version \(candidate), which is not newer than the installed \(current)."
        case .signerUnavailable:
            "This build has no Apple signing team, so it cannot verify an update. Download the release instead."
        case .signatureInvalid:
            "The update's signature is not valid for this app's signing identity. It was refused."
        case .notRunningFromAnApplication:
            "Updates can only be installed into a CrabScape.app bundle, not a development build."
        case .installLocationNotWritable:
            "CrabScape cannot replace itself where it is installed. Move it to Applications, or download the release manually."
        case .installFailed(let reason):
            "The update could not be installed: \(reason)"
        }
    }
}

/// A verified download, ready to unpack.
public struct UpdateArchive: Sendable, Equatable {
    public let fileURL: URL
    public let sha256: String
    public let byteCount: Int

    public init(fileURL: URL, sha256: String, byteCount: Int) {
        self.fileURL = fileURL
        self.sha256 = sha256
        self.byteCount = byteCount
    }

    /// Removes the downloaded archive. Called after staging, on both success and failure: a verified
    /// archive left in `TMPDIR` is a copy of the app the person did not ask to keep.
    public func discard() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// Downloads a release archive and refuses it unless the bytes match the published digest.
///
/// The digest is not a formality: the feed and the archive are separate HTTPS requests, so a feed
/// that is compromised (or a CDN that serves the wrong file) would otherwise hand the installer an
/// arbitrary bundle. The signature check downstream is the second lock; this is the first.
public struct UpdateDownloader: Sendable {
    public static let maximumBytes = 400 * 1024 * 1024

    public init() {}

    public func download(_ release: BrowserRelease) async throws -> UpdateArchive {
        guard let expected = release.sha256 else { throw UpdateInstallError.missingDigest }
        guard BrowserUpdateChecker.isHTTPS(release.downloadURL) else {
            throw UpdateInstallError.insecureDownload
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        let session = URLSession(
            configuration: configuration, delegate: HTTPSOnlyRedirects(), delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }

        var request = URLRequest(
            url: release.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60
        )
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")

        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await session.download(for: request)
        } catch {
            throw UpdateInstallError.downloadFailed(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }

        guard let http = response as? HTTPURLResponse,
              let responseURL = http.url, BrowserUpdateChecker.isHTTPS(responseURL) else {
            throw UpdateInstallError.insecureDownload
        }
        guard http.statusCode == 200 else {
            throw UpdateInstallError.downloadFailed("the server returned HTTP \(http.statusCode)")
        }
        if response.expectedContentLength > Int64(Self.maximumBytes) {
            throw UpdateInstallError.downloadTooLarge(Self.maximumBytes)
        }

        let measured: (sha256: String, byteCount: Int)
        do {
            measured = try UpdateDigest.sha256(ofFileAt: temporary, maximumBytes: Self.maximumBytes)
        } catch let error as UpdateInstallError {
            throw error
        } catch {
            throw UpdateInstallError.downloadFailed(error.localizedDescription)
        }
        guard measured.sha256 == expected.lowercased() else {
            throw UpdateInstallError.digestMismatch(expected: expected.lowercased(), actual: measured.sha256)
        }

        // `URLSession` owns the download URL and may remove it when the session is invalidated, so
        // the verified bytes are moved somewhere the caller owns before returning. The `defer`
        // above then finds nothing to delete on the success path.
        let owned = FileManager.default.temporaryDirectory.appendingPathComponent(
            "crab-update-\(UUID().uuidString).zip"
        )
        do {
            try FileManager.default.moveItem(at: temporary, to: owned)
        } catch {
            throw UpdateInstallError.downloadFailed(error.localizedDescription)
        }
        return UpdateArchive(fileURL: owned, sha256: measured.sha256, byteCount: measured.byteCount)
    }
}

public enum UpdateDigest {
    /// Streams the file rather than loading it: an app archive is hundreds of megabytes, and a
    /// digest check that needs the whole file in memory is a memory spike on the update path.
    public static func sha256(
        ofFileAt url: URL, maximumBytes: Int = UpdateDownloader.maximumBytes
    ) throws -> (sha256: String, byteCount: Int) {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch { throw UpdateInstallError.downloadFailed(error.localizedDescription) }
        defer { try? handle.close() }

        var hasher = SHA256()
        var total = 0
        while true {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) }
            catch { throw UpdateInstallError.downloadFailed(error.localizedDescription) }
            guard let chunk, !chunk.isEmpty else { break }
            total += chunk.count
            guard total <= maximumBytes else {
                throw UpdateInstallError.downloadTooLarge(maximumBytes)
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (digest, total)
    }
}

/// What `stage` produced: one verified application, in a directory the caller must clean up.
public struct StagedUpdate: Sendable, Equatable {
    public let appURL: URL
    public let version: String
    public let stagingDirectory: URL

    public init(appURL: URL, version: String, stagingDirectory: URL) {
        self.appURL = appURL
        self.version = version
        self.stagingDirectory = stagingDirectory
    }

    public func discard() {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }
}

/// Verifies and installs a staged update over the running application.
///
/// The order is deliberate and each step is a refusal rather than a warning:
///
/// 1. the archive must contain exactly one `.app`;
/// 2. its bundle identifier must be this app;
/// 3. its version must be newer than the installed one (no downgrades, which is also the rollback
///    rule: a bad release is superseded by a higher version, never by an older one);
/// 4. its signature must satisfy `identifier … and anchor apple generic and certificate
///    leaf[subject.OU] = <team>` — the same team that signed the running app;
/// 5. the replacement is staged **next to the installed app** and swapped atomically, so a failed
///    copy cannot leave half an application in `/Applications`.
public struct UpdateInstaller: Sendable {
    public let currentAppURL: URL
    public let currentVersion: String
    public let expectedBundleIdentifier: String
    public let expectedTeamIdentifier: String?
    /// Test seam. Production always uses ``verify(appAt:expectedBundleIdentifier:expectedTeamIdentifier:)``;
    /// the archive and version rules are worth testing without a Developer ID certificate on the
    /// machine, and the signature rule has its own tests against real ad-hoc and Apple signatures.
    public typealias BundleVerifier = @Sendable (URL, String, String?) throws -> String
    private let verifyBundle: BundleVerifier

    public init(
        currentAppURL: URL,
        currentVersion: String,
        expectedBundleIdentifier: String,
        expectedTeamIdentifier: String?,
        verifyBundle: @escaping BundleVerifier = { url, identifier, team in
            try UpdateInstaller.verify(
                appAt: url, expectedBundleIdentifier: identifier, expectedTeamIdentifier: team
            )
        }
    ) {
        self.currentAppURL = currentAppURL
        self.currentVersion = currentVersion
        self.expectedBundleIdentifier = expectedBundleIdentifier
        self.expectedTeamIdentifier = expectedTeamIdentifier
        self.verifyBundle = verifyBundle
    }

    /// Unpacks the archive beside the installed app and verifies the result.
    ///
    /// Unpacking on the destination volume rather than in `TMPDIR` is what makes the later swap a
    /// rename instead of a cross-volume copy: `/Applications` and `/var/folders` are often different
    /// volumes, and `replaceItemAt` across volumes is a copy with a failure window.
    public func stage(_ archive: UpdateArchive) throws -> StagedUpdate {
        guard currentAppURL.pathExtension.lowercased() == "app" else {
            throw UpdateInstallError.notRunningFromAnApplication
        }
        let parent = currentAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateInstallError.installLocationNotWritable(parent.path)
        }
        let staging = parent.appendingPathComponent(
            ".crab-update-\(UUID().uuidString)", isDirectory: true
        )
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw UpdateInstallError.installFailed(error.localizedDescription)
        }

        do {
            try Self.unzip(archive.fileURL, into: staging)
            let apps = try Self.applications(in: staging)
            guard apps.count == 1, let app = apps.first else {
                throw apps.isEmpty
                    ? UpdateInstallError.notAnApplication
                    : UpdateInstallError.ambiguousArchive(apps.count)
            }
            let version = try verifyBundle(
                app, expectedBundleIdentifier, expectedTeamIdentifier
            )
            guard let current = BrowserVersion(currentVersion),
                  let candidate = BrowserVersion(version) else {
                throw UpdateInstallError.invalidBundleVersion
            }
            guard candidate > current else {
                throw UpdateInstallError.notNewer(current: currentVersion, candidate: version)
            }
            return StagedUpdate(appURL: app, version: version, stagingDirectory: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Replaces the installed application with the staged one. Returns the installed app URL.
    ///
    /// A running bundle can be replaced on macOS: the old inode stays alive for this process, and
    /// the next launch reads the new one. `replaceItemAt` is atomic, so a crash mid-install leaves
    /// either the old app or the new one, never a mixture.
    @discardableResult
    public func install(_ staged: StagedUpdate) throws -> URL {
        let parent = currentAppURL.deletingLastPathComponent()
        let incoming = parent.appendingPathComponent(
            ".crab-incoming-\(UUID().uuidString).app", isDirectory: true
        )
        do {
            try FileManager.default.copyItem(at: staged.appURL, to: incoming)
        } catch {
            throw UpdateInstallError.installFailed(error.localizedDescription)
        }

        // The copy is what will be installed, so it is what gets verified. A truncated copy that
        // still has the right plist would otherwise pass on the strength of the staging check.
        do {
            _ = try verifyBundle(incoming, expectedBundleIdentifier, expectedTeamIdentifier)
        } catch {
            try? FileManager.default.removeItem(at: incoming)
            throw error
        }

        do {
            _ = try FileManager.default.replaceItemAt(currentAppURL, withItemAt: incoming)
        } catch {
            try? FileManager.default.removeItem(at: incoming)
            throw UpdateInstallError.installFailed(error.localizedDescription)
        }
        staged.discard()
        return currentAppURL
    }

    // MARK: - Bundle inspection

    /// Finds application bundles in an unpacked archive.
    ///
    /// Not just the top level: `ditto -c -k --keepParent` (and most release scripts) wrap the app
    /// in a folder, so a top-level-only scan would report "no application" for a perfectly good
    /// archive. The walk stops at an `.app` rather than descending into it, so frameworks and
    /// helpers inside the app are never mistaken for a second candidate.
    public static func applications(in directory: URL, depth: Int = 0) throws -> [URL] {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw UpdateInstallError.archiveUnreadable(error.localizedDescription)
        }

        var found: [URL] = []
        for entry in entries {
            if entry.pathExtension.lowercased() == "app" {
                found.append(entry)
            } else if depth < 3,
                      (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                found.append(contentsOf: try applications(in: entry, depth: depth + 1))
            }
        }
        return found
    }

    /// Reads the version and checks the signature. Returns the version it verified.
    @discardableResult
    public static func verify(
        appAt url: URL,
        expectedBundleIdentifier: String,
        expectedTeamIdentifier: String?
    ) throws -> String {
        guard let bundle = Bundle(url: url),
              let identifier = bundle.bundleIdentifier,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else {
            throw UpdateInstallError.notAnApplication
        }
        guard identifier == expectedBundleIdentifier else {
            throw UpdateInstallError.wrongBundleIdentifier(
                expected: expectedBundleIdentifier, actual: identifier
            )
        }
        guard BrowserVersion(version) != nil else {
            throw UpdateInstallError.invalidBundleVersion
        }
        try UpdateSignature.verify(
            appAt: url, identifier: expectedBundleIdentifier,
            teamIdentifier: expectedTeamIdentifier
        )
        return version
    }

    private static func unzip(_ archive: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archive.path, directory.path]
        let errors = Pipe()
        process.standardError = errors
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw UpdateInstallError.archiveUnreadable(error.localizedDescription)
        }
        guard process.terminationStatus == 0 else {
            let data = errors.fileHandleForReading.readDataToEndOfFile()
            let reason = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateInstallError.archiveUnreadable(
                reason.isEmpty ? "ditto exited \(process.terminationStatus)" : reason
            )
        }
    }
}

/// The signature policy for an update. Split out because the requirement string is the security
/// property and it deserves a test that does not need a signed bundle.
public enum UpdateSignature {
    /// `identifier "…" and anchor apple generic and certificate leaf[subject.OU] = "<team>"`.
    ///
    /// `anchor apple generic` means Apple issued the certificate (Developer ID or Apple
    /// Development); the `subject.OU` clause pins it to **this** team, so an Apple-signed app from
    /// another developer cannot be installed over CrabScape. An ad-hoc signature satisfies neither.
    public static func requirement(identifier: String, teamIdentifier: String) -> String {
        // The identifier is a bundle id from our own Info.plist and the team is a 10-character
        // alphanumeric; quoting them keeps the requirement parser honest if either ever changes.
        let safeIdentifier = identifier.replacingOccurrences(of: "\"", with: "")
        let safeTeam = teamIdentifier.replacingOccurrences(of: "\"", with: "")
        return "identifier \"\(safeIdentifier)\" and anchor apple generic"
            + " and certificate leaf[subject.OU] = \"\(safeTeam)\""
    }

    /// The team that signed an application, or `nil` when it has no Apple team (ad-hoc or unsigned).
    public static func teamIdentifier(ofAppAt url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let dictionary = information as? [String: Any],
              let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty
        else { return nil }
        return team
    }

    public static func verify(
        appAt url: URL, identifier: String, teamIdentifier: String?
    ) throws {
        guard let teamIdentifier, !teamIdentifier.isEmpty else {
            throw UpdateInstallError.signerUnavailable
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code else {
            throw UpdateInstallError.signatureInvalid(errSecCSUnsigned)
        }
        var secRequirement: SecRequirement?
        let text = requirement(identifier: identifier, teamIdentifier: teamIdentifier)
        guard SecRequirementCreateWithString(text as CFString, [], &secRequirement) == errSecSuccess,
              let secRequirement else {
            throw UpdateInstallError.signatureInvalid(errSecCSReqInvalid)
        }
        // Nested code matters here: the app ships CEF helpers and `crab`/`crab-mcp`. Checking only
        // the outer seal would accept a bundle whose helpers were replaced after signing.
        let flags = SecCSFlags(
            rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode
        )
        let status = SecStaticCodeCheckValidity(code, flags, secRequirement)
        guard status == errSecSuccess else {
            throw UpdateInstallError.signatureInvalid(status)
        }
    }
}
