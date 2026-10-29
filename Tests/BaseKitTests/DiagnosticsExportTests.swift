import Foundation
import Testing

@testable import BaseKit

/// B5's redacted support archive: versions, safe settings, logs and agent-session summary; no URLs,
/// host lists, secrets or page text.
@Suite("Diagnostics export")
struct DiagnosticsExportTests {

    private func root() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-diagnostics-test-\(UUID().uuidString)", isDirectory: true)
    }

    private func settings() -> BrowserSettings {
        var settings = BrowserSettings.default
        settings.homepage = URL(string: "https://secret-home.example/")
        settings.newTabURL = URL(string: "https://secret-newtab.example/")
        settings.downloadsDirectory = URL(fileURLWithPath: "/Users/secret/Downloads")
        settings.additionalBlockedHosts = ["secret-blocked.example"]
        settings.allowedHosts = ["secret-allowed.example"]
        settings.sitePermissions = ["profile:secret|https://secret-permission.example": true]
        settings.crashReportsEnabled = true
        return settings
    }

    @Test("the manifest carries versions and counts, never URLs, hosts or secrets")
    func redactsSettings() throws {
        let support = root()
        defer { try? FileManager.default.removeItem(at: support) }
        let service = DiagnosticsService(supportDirectory: support)
        let manifest = service.manifest(
            settings: settings(),
            agentSessions: [
                AgentSessionInfo(id: "as_1", name: "Claude Desktop", profileID: .mint()),
            ],
            appVersion: "1.2.3",
            build: "42",
            logLines: ["launch version=1.2.3"]
        )
        let encoded = String(decoding: try JSONEncoder().encode(manifest), as: UTF8.self)
        for secret in [
            "secret-home.example", "secret-newtab.example", "/Users/secret",
            "secret-blocked.example", "secret-allowed.example", "secret-permission.example",
        ] {
            #expect(!encoded.contains(secret), "the manifest leaked \(secret)")
        }
        #expect(manifest.appVersion == "1.2.3")
        #expect(manifest.build == "42")
        #expect(manifest.settings.hasHomepage)
        #expect(manifest.settings.hasNewTabURL)
        #expect(manifest.settings.hasDownloadsDirectory)
        #expect(manifest.settings.additionalBlockedHostCount == 1)
        #expect(manifest.settings.allowedHostCount == 1)
        #expect(manifest.settings.sitePermissionCount == 1)
        #expect(manifest.settings.crashReportsEnabled)
        #expect(manifest.agentSessions.map(\.name) == ["Claude Desktop"])
    }

    @Test("the written summary names the build and contains no setting values")
    func writesRedactedFiles() throws {
        let support = root()
        let target = root()
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: target)
        }
        let service = DiagnosticsService(supportDirectory: support)
        let manifest = service.manifest(
            settings: settings(), agentSessions: [],
            appVersion: "1.2.3", build: "42", logLines: ["launch version=1.2.3"]
        )
        try service.write(manifest: manifest, to: target)
        let json = try String(contentsOf: target.appendingPathComponent("manifest.json"), encoding: .utf8)
        let summary = try String(contentsOf: target.appendingPathComponent("summary.txt"), encoding: .utf8)
        #expect(summary.contains("1.2.3"))
        #expect(summary.contains("42"))
        #expect(summary.contains("launch version=1.2.3"))
        #expect(!json.contains("secret-home.example"))
        #expect(!summary.contains("secret-home.example"))
    }

    @Test("one action writes a readable archive")
    func writesAnArchive() throws {
        let support = root()
        let downloads = root()
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: downloads)
        }
        let service = DiagnosticsService(supportDirectory: support, downloadsDirectory: downloads)
        let url = try service.export(
            settings: settings(), agentSessions: [],
            appVersion: "1.2.3", build: "42", logLines: [],
            at: Date(timeIntervalSince1970: 1_700_000_000)
        )
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(url.lastPathComponent.contains("CrabScape-Diagnostics"))

        guard url.pathExtension == "zip" else {
            // `ditto` unavailable: the fallback directory still has the files.
            #expect(FileManager.default.fileExists(
                atPath: url.appendingPathComponent("manifest.json").path
            ))
            return
        }
        let extract = downloads.appendingPathComponent("extract", isDirectory: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", url.path, extract.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)

        let enumerator = FileManager.default.enumerator(at: extract, includingPropertiesForKeys: nil)
        var manifestURL: URL?
        while let candidate = enumerator?.nextObject() as? URL {
            if candidate.lastPathComponent == "manifest.json" { manifestURL = candidate; break }
        }
        let manifestData = try Data(contentsOf: try #require(manifestURL))
        let object = try #require(
            try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
        )
        #expect(object["appVersion"] as? String == "1.2.3")
    }
}
