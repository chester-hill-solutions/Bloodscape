import Foundation
import Testing

@testable import BaseKit

@Suite("Browser update download, verification and install")
struct BrowserUpdateInstallTests {
    // MARK: - Fixtures

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A minimal `.app` with a readable Info.plist. No executable: `Bundle(url:)` only needs the
    /// plist for identity and version, and the tests are about those two facts.
    private func makeApp(
        in directory: URL, name: String, identifier: String = "test.crab", version: String
    ) throws -> URL {
        let app = directory.appendingPathComponent("\(name).app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleShortVersionString": version,
            "CFBundlePackageType": "APPL",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0
        )
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        return app
    }

    private func zip(_ app: URL, to archive: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", app.path, archive.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "ditto could not build the fixture archive")
    }

    private func versionReader(_ version: String) -> UpdateInstaller.BundleVerifier {
        { _, _, _ in version }
    }

    // MARK: - Digest

    @Test("the digest is the SHA-256 of the bytes, streamed")
    func digestMatchesKnownSHA256() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("archive.zip")
        try Data("abc".utf8).write(to: file)

        let measured = try UpdateDigest.sha256(ofFileAt: file)

        #expect(measured.sha256
            == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(measured.byteCount == 3)
    }

    @Test("a file over the byte cap is refused rather than hashed")
    func digestRefusesOversizedFiles() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("archive.zip")
        try Data(repeating: 0, count: 32).write(to: file)

        #expect(throws: UpdateInstallError.downloadTooLarge(16)) {
            _ = try UpdateDigest.sha256(ofFileAt: file, maximumBytes: 16)
        }
    }

    @Test("a release with no published digest never starts a download")
    func downloaderRequiresADigest() async throws {
        let release = try BrowserRelease(
            version: "2.0", downloadURL: URL(string: "https://example.test/CrabScape.zip")!
        )
        await #expect(throws: UpdateInstallError.missingDigest) {
            _ = try await UpdateDownloader().download(release)
        }
    }

    // MARK: - Feed metadata

    @Test("a feed may publish a digest and a supported floor, and both are validated")
    func feedCarriesDigestAndFloor() throws {
        let digest = String(repeating: "AB", count: 32)
        let data = try JSONSerialization.data(withJSONObject: [
            "version": "2.0",
            "downloadURL": "https://example.test/CrabScape.zip",
            "sha256": digest,
            "minimumSupportedVersion": "1.0",
        ])
        let release = try #require(
            try BrowserUpdateChecker.decodeRelease(data: data, currentVersion: "1.5")
        )
        #expect(release.sha256 == digest.lowercased())
        #expect(release.minimumSupportedVersion == "1.0")

        for bad in [String(repeating: "a", count: 63), String(repeating: "z", count: 64), "abc"] {
            let malformed = try JSONSerialization.data(withJSONObject: [
                "version": "2.0",
                "downloadURL": "https://example.test/CrabScape.zip",
                "sha256": bad,
            ])
            #expect(throws: BrowserUpdateError.invalidReleaseDigest) {
                _ = try BrowserUpdateChecker.decodeRelease(data: malformed, currentVersion: "1.5")
            }
        }
    }

    @Test("a build below the feed's supported floor is still offered the release it needs")
    func unsupportedBuildIsStillOffered() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "version": "3.0",
            "downloadURL": "https://example.test/CrabScape.zip",
            "minimumSupportedVersion": "2.0",
        ])
        // Offered, not thrown: a message with no button is a dead end. The floor travels with the
        // release so the panel can say "required" instead of "available".
        let below = try BrowserUpdateChecker.decodeRelease(data: data, currentVersion: "1.0")
        #expect(below?.version == "3.0")
        #expect(below?.minimumSupportedVersion == "2.0")
        let current = try BrowserUpdateChecker.decodeRelease(data: data, currentVersion: "2.1")
        #expect(current?.version == "3.0")
    }

    // MARK: - Signature policy

    @Test("the signature requirement pins this app's identifier and team")
    func signatureRequirementNamesIdentifierAndTeam() {
        #expect(UpdateSignature.requirement(identifier: "com.example.crab", teamIdentifier: "ABCDE12345")
            == "identifier \"com.example.crab\" and anchor apple generic"
                + " and certificate leaf[subject.OU] = \"ABCDE12345\"")
    }

    @Test("an unsigned bundle is refused, and an ad-hoc signature is refused with a team expectation")
    func unsignedAndAdHocBundlesAreRefused() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = try makeApp(in: directory, name: "Unsigned", version: "2.0")

        #expect(throws: UpdateInstallError.self) {
            try UpdateSignature.verify(
                appAt: app, identifier: "test.crab", teamIdentifier: "ABCDE12345"
            )
        }

        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        try sign.run()
        sign.waitUntilExit()
        #expect(sign.terminationStatus == 0, "the fixture could not be ad-hoc signed")

        // Ad-hoc has no Apple anchor and no team: both refusals are the honest answer.
        #expect(throws: UpdateInstallError.signerUnavailable) {
            try UpdateSignature.verify(appAt: app, identifier: "test.crab", teamIdentifier: nil)
        }
        #expect(throws: UpdateInstallError.self) {
            try UpdateSignature.verify(
                appAt: app, identifier: "test.crab", teamIdentifier: "ABCDE12345"
            )
        }
        #expect(UpdateSignature.teamIdentifier(ofAppAt: app) == nil)
    }

    // MARK: - Bundle identity and version

    @Test("the verifier refuses another application and reads the version it checked")
    func identityAndVersionAreChecked() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let mine = try makeApp(in: directory, name: "Mine", version: "2.3")
        let other = try makeApp(in: directory, name: "Other", identifier: "other.app", version: "2.3")

        let verifier: UpdateInstaller.BundleVerifier = { url, identifier, team in
            try UpdateInstaller.verify(
                appAt: url, expectedBundleIdentifier: identifier, expectedTeamIdentifier: team
            )
        }
        // The identity check runs before the signature check, so a wrong bundle fails without
        // needing a signed fixture.
        #expect(throws: UpdateInstallError.wrongBundleIdentifier(
            expected: "test.crab", actual: "other.app"
        )) {
            _ = try verifier(other, "test.crab", nil)
        }
        #expect(throws: UpdateInstallError.signerUnavailable) {
            _ = try verifier(mine, "test.crab", nil)
        }
    }

    // MARK: - Staging

    @Test("staging unpacks exactly one app and refuses a version that is not newer")
    func stagingChecksVersionMonotonicity() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = try makeApp(in: directory, name: "Installed", version: "2.0")
        let archiveDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: archiveDirectory) }
        let candidate = try makeApp(in: archiveDirectory, name: "CrabScape", version: "1.9")
        let archiveURL = directory.appendingPathComponent("update.zip")
        try zip(candidate, to: archiveURL)
        let archive = UpdateArchive(fileURL: archiveURL, sha256: "unused", byteCount: 1)

        let installer = UpdateInstaller(
            currentAppURL: installed, currentVersion: "2.0",
            expectedBundleIdentifier: "test.crab", expectedTeamIdentifier: "ABCDE12345",
            verifyBundle: versionReader("1.9")
        )
        #expect(throws: UpdateInstallError.notNewer(current: "2.0", candidate: "1.9")) {
            _ = try installer.stage(archive)
        }

        let newer = UpdateInstaller(
            currentAppURL: installed, currentVersion: "2.0",
            expectedBundleIdentifier: "test.crab", expectedTeamIdentifier: "ABCDE12345",
            verifyBundle: versionReader("2.1")
        )
        let staged = try newer.stage(archive)
        #expect(staged.version == "2.1")
        #expect(FileManager.default.fileExists(atPath: staged.appURL.path))
        staged.discard()
        #expect(!FileManager.default.fileExists(atPath: staged.stagingDirectory.path))
    }

    @Test("an archive with two apps is ambiguous and refused")
    func stagingRefusesAmbiguousArchives() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = try makeApp(in: directory, name: "Installed", version: "1.0")
        let pair = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: pair) }
        _ = try makeApp(in: pair, name: "One", version: "2.0")
        _ = try makeApp(in: pair, name: "Two", version: "2.0")
        let archiveURL = directory.appendingPathComponent("update.zip")
        try zip(pair, to: archiveURL)

        let installer = UpdateInstaller(
            currentAppURL: installed, currentVersion: "1.0",
            expectedBundleIdentifier: "test.crab", expectedTeamIdentifier: "ABCDE12345",
            verifyBundle: versionReader("2.0")
        )
        #expect(throws: UpdateInstallError.ambiguousArchive(2)) {
            _ = try installer.stage(
                UpdateArchive(fileURL: archiveURL, sha256: "unused", byteCount: 1)
            )
        }
    }

    @Test("a development build cannot install into itself")
    func nonBundleInstallIsRefused() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let installer = UpdateInstaller(
            currentAppURL: directory.appendingPathComponent("CrabApp"),
            currentVersion: "1.0", expectedBundleIdentifier: "test.crab",
            expectedTeamIdentifier: "ABCDE12345"
        )
        #expect(throws: UpdateInstallError.notRunningFromAnApplication) {
            _ = try installer.stage(
                UpdateArchive(fileURL: directory, sha256: "unused", byteCount: 1)
            )
        }
    }

    // MARK: - Install

    @Test("install swaps the bundle atomically and leaves no staging or incoming copy")
    func installReplacesTheBundle() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = try makeApp(in: directory, name: "CrabScape", version: "1.0")
        let marker = installed.appendingPathComponent("Contents/old.txt")
        try Data("old".utf8).write(to: marker)

        let stagedRoot = directory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: stagedRoot, withIntermediateDirectories: true)
        let stagedApp = try makeApp(in: stagedRoot, name: "CrabScape", version: "2.0")
        try Data("new".utf8).write(to: stagedApp.appendingPathComponent("Contents/new.txt"))

        let installer = UpdateInstaller(
            currentAppURL: installed, currentVersion: "1.0",
            expectedBundleIdentifier: "test.crab", expectedTeamIdentifier: "ABCDE12345",
            verifyBundle: versionReader("2.0")
        )
        let staged = StagedUpdate(appURL: stagedApp, version: "2.0", stagingDirectory: stagedRoot)
        let result = try installer.install(staged)

        #expect(result == installed)
        #expect(FileManager.default.fileExists(
            atPath: installed.appendingPathComponent("Contents/new.txt").path
        ))
        #expect(!FileManager.default.fileExists(atPath: marker.path),
                "the old bundle must be gone, not merged with the new one")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(!leftovers.contains { $0.hasPrefix(".crab-") },
                "no incoming or staging directory may survive a successful install")
    }

    @Test("a failed copy leaves the installed bundle untouched")
    func failedInstallPreservesTheOldBundle() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let installed = try makeApp(in: directory, name: "CrabScape", version: "1.0")
        let missing = directory.appendingPathComponent("missing.app", isDirectory: true)
        let installer = UpdateInstaller(
            currentAppURL: installed, currentVersion: "1.0",
            expectedBundleIdentifier: "test.crab", expectedTeamIdentifier: "ABCDE12345",
            verifyBundle: versionReader("2.0")
        )
        let staged = StagedUpdate(
            appURL: missing, version: "2.0",
            stagingDirectory: directory.appendingPathComponent("staging", isDirectory: true)
        )
        #expect(throws: UpdateInstallError.self) {
            _ = try installer.install(staged)
        }
        #expect(FileManager.default.fileExists(
            atPath: installed.appendingPathComponent("Contents/Info.plist").path
        ))
    }
}
