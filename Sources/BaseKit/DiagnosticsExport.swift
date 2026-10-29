import Foundation

/// A redacted view of the person's settings. Counts and booleans only.
///
/// Deliberately no homepage, new-tab address, download path, blocked/allowed hosts or site
/// permissions: those name the person's browsing, and a support archive is not the place for them.
/// Secrets (the agent HTTP token) are never in `BrowserSettings` at all.
public struct DiagnosticSettingsSummary: Codable, Sendable, Equatable {
    public var searchEngine: String
    public var blocksAdsAndTrackers: Bool
    public var restoreSessionOnLaunch: Bool
    public var persistSessionCookies: Bool
    public var remoteDebuggingEnabled: Bool
    public var agentHTTPEnabled: Bool
    public var persistAgentSessions: Bool
    public var crashReportsEnabled: Bool
    public var additionalBlockedHostCount: Int
    public var allowedHostCount: Int
    public var sitePermissionCount: Int
    public var hasHomepage: Bool
    public var hasNewTabURL: Bool
    public var hasDownloadsDirectory: Bool
    public var hasSeenWelcome: Bool

    public init(settings: BrowserSettings) {
        searchEngine = settings.searchEngine.rawValue
        blocksAdsAndTrackers = settings.blocksAdsAndTrackers
        restoreSessionOnLaunch = settings.restoreSessionOnLaunch
        persistSessionCookies = settings.persistSessionCookies
        remoteDebuggingEnabled = settings.remoteDebuggingEnabled
        agentHTTPEnabled = settings.agentHTTPEnabled
        persistAgentSessions = settings.persistAgentSessions
        crashReportsEnabled = settings.crashReportsEnabled
        additionalBlockedHostCount = settings.additionalBlockedHosts.count
        allowedHostCount = settings.allowedHosts.count
        sitePermissionCount = settings.sitePermissions.count
        hasHomepage = settings.homepage != nil
        hasNewTabURL = settings.newTabURL != nil
        hasDownloadsDirectory = settings.downloadsDirectory != nil
        hasSeenWelcome = settings.hasSeenWelcome
    }
}

/// One agent connection in the support summary. Names are client-authored, capped and stripped of
/// control characters; no tab, URL or page value is included.
public struct DiagnosticAgentSession: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var startedAt: Date

    public init(_ session: AgentSessionInfo) {
        id = session.id
        name = DiagnosticsService.sanitised(session.name, limit: 64)
        startedAt = session.startedAt
    }
}

/// Everything a support archive contains. The shape is a value so a test can inspect exactly what
/// would be written before any file exists.
public struct DiagnosticsManifest: Codable, Sendable, Equatable {
    public var appVersion: String
    public var build: String
    public var osVersion: String
    public var architecture: String
    public var generatedAt: Date
    public var settings: DiagnosticSettingsSummary
    public var agentSessions: [DiagnosticAgentSession]
    public var logLines: [String]
    public var crashReports: [CrashReport]
}

/// Builds the redacted support archive and, when enabled, keeps local crash reports.
///
/// This is the B5 action. It is one object rather than logic in the view so the redaction is
/// testable without a running window, and so the export and the crash store share one directory.
public struct DiagnosticsService: Sendable {
    public let supportDirectory: URL
    public let crashReports: CrashReportStore
    public let downloadsDirectory: URL

    public init(
        supportDirectory: URL,
        downloadsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads", isDirectory: true)
    ) {
        self.supportDirectory = supportDirectory
        self.crashReports = CrashReportStore(
            directory: supportDirectory.appendingPathComponent("crash-reports", isDirectory: true)
        )
        self.downloadsDirectory = downloadsDirectory
    }

    /// Starts the crash marker for this launch. Called only when the person opted in.
    public func beginCrashSession(appVersion: String, build: String, at date: Date = Date()) throws {
        try crashReports.beginSession(appVersion: appVersion, build: build, at: date)
    }

    /// Collects OS crash reports written since the last launch. Returns how many were new.
    @discardableResult
    public func collectPendingCrashReports() throws -> Int {
        try crashReports.collectPending().count
    }

    public func manifest(
        settings: BrowserSettings,
        agentSessions: [AgentSessionInfo],
        appVersion: String,
        build: String,
        logLines: [String],
        generatedAt: Date = Date()
    ) -> DiagnosticsManifest {
        DiagnosticsManifest(
            appVersion: appVersion,
            build: build,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: Self.architecture,
            generatedAt: generatedAt,
            settings: DiagnosticSettingsSummary(settings: settings),
            agentSessions: agentSessions.map(DiagnosticAgentSession.init),
            logLines: logLines.map { Self.sanitised($0, limit: 2_000) },
            crashReports: crashReports.allReports()
        )
    }

    /// Writes `manifest.json` and `summary.txt` into `directory`. Kept separate from the zip so the
    /// redaction can be tested without a subprocess.
    @discardableResult
    public func write(manifest: DiagnosticsManifest, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(
            to: directory.appendingPathComponent("manifest.json"), options: .atomic
        )
        try summary(manifest).write(
            to: directory.appendingPathComponent("summary.txt"),
            atomically: true, encoding: .utf8
        )
        return directory
    }

    /// Writes a zip into Downloads and returns it. If `ditto` is unavailable the directory is moved
    /// beside the intended zip instead, so the person still gets the archive.
    public func export(
        settings: BrowserSettings,
        agentSessions: [AgentSessionInfo],
        appVersion: String,
        build: String,
        logLines: [String]? = nil,
        at date: Date = Date()
    ) throws -> URL {
        let lines = logLines ?? DiagnosticLog.recent(subsystem: AppLog.subsystem)
        let manifest = manifest(
            settings: settings, agentSessions: agentSessions,
            appVersion: appVersion, build: build, logLines: lines, generatedAt: date
        )
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-diagnostics-\(UUID().uuidString)", isDirectory: true)
        try write(manifest: manifest, to: staging)

        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let stamp = Self.stamp(date)
        let zip = downloadsDirectory.appendingPathComponent("CrabScape-Diagnostics-\(stamp).zip")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [
            "-c", "-k", "--sequesterRsrc", "--keepParent", staging.path, zip.path,
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // Fall through to the directory copy below.
        }
        if process.terminationStatus == 0, FileManager.default.fileExists(atPath: zip.path) {
            try? FileManager.default.removeItem(at: staging)
            return zip
        }

        let fallback = downloadsDirectory.appendingPathComponent("CrabScape-Diagnostics-\(stamp)", isDirectory: true)
        try? FileManager.default.removeItem(at: fallback)
        try FileManager.default.moveItem(at: staging, to: fallback)
        return fallback
    }

    // MARK: Text

    private func summary(_ manifest: DiagnosticsManifest) -> String {
        var lines: [String] = [
            "CrabScape diagnostics",
            "====================",
            "Version: \(manifest.appVersion) (\(manifest.build))",
            "OS: \(manifest.osVersion)",
            "Architecture: \(manifest.architecture)",
            "Generated: \(ISO8601DateFormatter().string(from: manifest.generatedAt))",
            "",
            "Settings",
            "--------",
            "Search engine: \(manifest.settings.searchEngine)",
            "Blocks ads and trackers: \(manifest.settings.blocksAdsAndTrackers)",
            "Restore session: \(manifest.settings.restoreSessionOnLaunch)",
            "Persist cookies: \(manifest.settings.persistSessionCookies)",
            "DevTools enabled: \(manifest.settings.remoteDebuggingEnabled)",
            "Agent HTTP enabled: \(manifest.settings.agentHTTPEnabled)",
            "Persist agent sessions: \(manifest.settings.persistAgentSessions)",
            "Crash reports enabled: \(manifest.settings.crashReportsEnabled)",
            "Additional blocked hosts: \(manifest.settings.additionalBlockedHostCount)",
            "Allowed hosts: \(manifest.settings.allowedHostCount)",
            "Site permissions: \(manifest.settings.sitePermissionCount)",
            "",
            "Agent sessions",
            "--------------",
        ]
        if manifest.agentSessions.isEmpty {
            lines.append("None connected at export time.")
        } else {
            for session in manifest.agentSessions {
                lines.append("- \(session.name) [\(session.id)] since \(ISO8601DateFormatter().string(from: session.startedAt))")
            }
        }
        lines.append("")
        lines.append("Crash reports: \(manifest.crashReports.count)")
        for report in manifest.crashReports {
            lines.append("- \(report.exceptionType) \(report.signal) on \(report.osVersion) at \(ISO8601DateFormatter().string(from: report.capturedAt))")
        }
        lines.append("")
        lines.append("Recent log")
        lines.append("----------")
        lines.append(contentsOf: manifest.logLines.isEmpty ? ["No log lines were available."] : manifest.logLines)
        return lines.joined(separator: "\n") + "\n"
    }

    static func sanitised(_ raw: String, limit: Int) -> String {
        let scalars = raw.unicodeScalars.map { scalar -> Character? in
            CharacterSet.controlCharacters.contains(scalar) ? " " : Character(scalar)
        }
        let collapsed = String(scalars.compactMap { $0 })
            .split(whereSeparator: { $0 == "\t" || $0 == "\n" })
            .joined(separator: " ")
        return collapsed.count <= limit ? collapsed : String(collapsed.prefix(limit))
    }

    private static var architecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

/// Reads the app's recent unified-log lines for a support archive.
///
/// A subprocess rather than an in-process ring buffer: the lines B3 already writes are the ones
/// support needs, and duplicating them into a second store would be a second source of truth. A
/// failure is a sentence in the archive, never a failed export.
public enum DiagnosticLog {
    public static func recent(
        subsystem: String,
        last: String = "30m",
        limit: Int = 200
    ) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        process.arguments = [
            "show", "--last", last, "--style", "compact",
            "--predicate", "subsystem == \"\(subsystem)\"",
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return ["log stream unavailable: \(error.localizedDescription)"]
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            return ["log stream unavailable: log exited \(process.terminationStatus)"]
        }
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        return Array(lines.suffix(max(1, limit)))
    }
}
