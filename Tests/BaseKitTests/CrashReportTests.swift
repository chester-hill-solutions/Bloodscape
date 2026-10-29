import Foundation
import Testing

@testable import BaseKit

/// B4's local, opt-in crash collector. The OS already symbolizes the stack; this reads its `.ips`
/// report on the next launch and keeps only the facts support needs.
@Suite("Crash reports")
struct CrashReportTests {

    private func root() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-crash-\(UUID().uuidString)", isDirectory: true)
    }

    private func fixture(pageText: String = "SECRET PAGE TEXT", url: String = "https://private.example/") -> Data {
        let header = #"{"app_name":"CrabApp","timestamp":"2026-10-29 16:00:00.00 +0000","app_version":"1.2.3","build_version":"42","os_version":"macOS 15.2 (24C101)","bug_type":"309","incident_id":"ABC-123"}"#
        let body = """
        {
          "exception": {"type": "EXC_BAD_INSTRUCTION", "signal": "SIGILL"},
          "faultingThread": 0,
          "threads": [
            {"id": 0, "triggered": true, "frames": [
              {"imageOffset": 123, "symbol": "CrabApp.BrowserController.exportDiagnostics()"},
              {"imageOffset": 456, "symbol": "CrabApp.main"}
            ]},
            {"id": 1, "frames": []}
          ],
          "pageText": "\(pageText)",
          "url": "\(url)"
        }
        """
        return Data((header + "\n" + body).utf8)
    }

    @Test("the OS report is reduced to version, build, OS, exception and faulting stack")
    func parsesTheFacts() throws {
        let report = try #require(CrashReportStore.parse(
            data: fixture(), fileName: "CrabApp-2026.ips",
            at: Date(timeIntervalSince1970: 1_000)
        ))
        #expect(report.id == "ABC-123")
        #expect(report.appVersion == "1.2.3")
        #expect(report.build == "42")
        #expect(report.osVersion == "macOS 15.2 (24C101)")
        #expect(report.exceptionType == "EXC_BAD_INSTRUCTION")
        #expect(report.signal == "SIGILL")
        #expect(report.faultingThread == 0)
        #expect(report.frames == [
            "CrabApp.BrowserController.exportDiagnostics()",
            "CrabApp.main",
        ])
    }

    @Test("page text and URLs in the OS report never enter the kept report")
    func redactsPageContent() throws {
        let report = try #require(CrashReportStore.parse(
            data: fixture(), fileName: "CrabApp-2026.ips", at: Date()
        ))
        let encoded = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        #expect(!encoded.contains("SECRET PAGE TEXT"))
        #expect(!encoded.contains("private.example"))
    }

    @Test("a report newer than the launch marker is collected once")
    func collectsOnce() throws {
        let storeRoot = root()
        let osReports = root()
        defer {
            try? FileManager.default.removeItem(at: storeRoot)
            try? FileManager.default.removeItem(at: osReports)
        }
        try FileManager.default.createDirectory(at: osReports, withIntermediateDirectories: true)
        let reportURL = osReports.appendingPathComponent("CrabApp-2026-10-29.ips")
        try fixture().write(to: reportURL)

        let store = CrashReportStore(directory: storeRoot, osReportsDirectory: osReports)
        try store.beginSession(appVersion: "1.2.3", build: "42", at: Date(timeIntervalSince1970: 0))

        let first = try store.collectPending()
        #expect(first.count == 1)
        #expect(store.allReports().map(\.id) == ["ABC-123"])

        let second = try store.collectPending()
        #expect(second.isEmpty, "the same OS report must not be collected twice")
        #expect(store.allReports().count == 1)
    }

    @Test("a report older than the launch marker is left alone")
    func ignoresOlderReports() throws {
        let storeRoot = root()
        let osReports = root()
        defer {
            try? FileManager.default.removeItem(at: storeRoot)
            try? FileManager.default.removeItem(at: osReports)
        }
        try FileManager.default.createDirectory(at: osReports, withIntermediateDirectories: true)
        let reportURL = osReports.appendingPathComponent("CrabApp-old.ips")
        try fixture().write(to: reportURL)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: reportURL.path
        )

        let store = CrashReportStore(directory: storeRoot, osReportsDirectory: osReports)
        try store.beginSession(appVersion: "1.2.3", build: "42", at: Date())
        #expect(try store.collectPending().isEmpty)
    }

    @Test("the crash-report setting is opt-in and round-trips")
    func settingIsOptIn() throws {
        #expect(BrowserSettings.default.crashReportsEnabled == false)
        var settings = BrowserSettings.default
        settings.crashReportsEnabled = true
        let restored = try JSONDecoder().decode(
            BrowserSettings.self, from: JSONEncoder().encode(settings)
        )
        #expect(restored.crashReportsEnabled)
        let old = Data(#"{"searchEngine":"duckDuckGo"}"#.utf8)
        #expect(try JSONDecoder().decode(BrowserSettings.self, from: old).crashReportsEnabled == false)
    }
}
