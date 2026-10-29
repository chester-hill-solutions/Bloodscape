import Foundation

/// One crash, reduced to the facts support needs.
///
/// **No page content.** The OS report is parsed for the app/build/OS header and the faulting
/// thread's symbols; URLs, titles, page text and even the process's full argument list are never
/// copied into this value. Crash reports are local-only and opt-in.
public struct CrashReport: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var capturedAt: Date
    public var appVersion: String
    public var build: String
    public var osVersion: String
    public var exceptionType: String
    public var signal: String
    public var faultingThread: Int
    public var frames: [String]

    public init(
        id: String,
        capturedAt: Date,
        appVersion: String,
        build: String,
        osVersion: String,
        exceptionType: String,
        signal: String,
        faultingThread: Int,
        frames: [String]
    ) {
        self.id = id
        self.capturedAt = capturedAt
        self.appVersion = appVersion
        self.build = build
        self.osVersion = osVersion
        self.exceptionType = exceptionType
        self.signal = signal
        self.faultingThread = faultingThread
        self.frames = frames
    }
}

/// A local, opt-in crash-report collector.
///
/// macOS already writes a symbolized `.ips` report for an abnormal exit. Re-implementing a signal
/// handler would produce a worse stack and risk corrupting the process on the way out, so this
/// reads the OS's report on the **next launch**, extracts the few fields support needs, and keeps
/// them in the app's own directory. Nothing is uploaded; remote delivery is a separate decision.
public struct CrashReportStore: Sendable {
    public let directory: URL
    /// Where macOS writes `.ips` reports. Injectable so a test can supply a fixture directory.
    public let osReportsDirectory: URL
    public let appName: String

    public init(
        directory: URL,
        osReportsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true),
        appName: String = "CrabApp"
    ) {
        self.directory = directory
        self.osReportsDirectory = osReportsDirectory
        self.appName = appName
    }

    private struct SessionMarker: Codable {
        var startedAt: Date
        var pid: Int32
        var appVersion: String
        var build: String
    }

    private struct CollectedState: Codable {
        var collected: [String] = []
    }

    private var markerURL: URL { directory.appendingPathComponent("session.json") }
    private var stateURL: URL { directory.appendingPathComponent("collected.json") }

    /// Marks this launch as clean-so-far. A later launch compares OS reports against this instant.
    public func beginSession(
        appVersion: String,
        build: String,
        at date: Date = Date()
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = SessionMarker(
            startedAt: date,
            pid: ProcessInfo.processInfo.processIdentifier,
            appVersion: appVersion,
            build: build
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(marker).write(to: markerURL, options: .atomic)
    }

    /// Reads any OS crash report newer than the launch marker and keeps a redacted copy.
    ///
    /// Returns the reports collected **on this call**, so a launch can report "one crash report was
    /// collected" without re-counting the ones already on disk.
    @discardableResult
    public func collectPending() throws -> [CrashReport] {
        guard FileManager.default.fileExists(atPath: markerURL.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let marker = try decoder.decode(SessionMarker.self, from: Data(contentsOf: markerURL))

        var state = (try? decoder.decode(CollectedState.self, from: Data(contentsOf: stateURL)))
            ?? CollectedState()
        let known = Set(state.collected)

        let entries = (try? FileManager.default.contentsOfDirectory(
            at: osReportsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var collected: [CrashReport] = []
        for url in entries where url.pathExtension == "ips" {
            guard url.lastPathComponent.hasPrefix(appName),
                  !known.contains(url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modified = values.contentModificationDate,
                  modified >= marker.startedAt.addingTimeInterval(-5) else { continue }
            guard let data = try? Data(contentsOf: url),
                  let report = Self.parse(data: data, fileName: url.lastPathComponent, at: modified)
            else { continue }

            let target = directory.appendingPathComponent("crash-\(report.id).json")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(report).write(to: target, options: .atomic)
            state.collected.append(url.lastPathComponent)
            collected.append(report)
        }

        if !collected.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(state).write(to: stateURL, options: .atomic)
        }
        return collected
    }

    /// Every redacted crash report this installation has kept, newest first.
    public func allReports() -> [CrashReport] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return entries
            .filter { $0.lastPathComponent.hasPrefix("crash-") && $0.pathExtension == "json" }
            .compactMap { url in
                (try? decoder.decode(CrashReport.self, from: Data(contentsOf: url)))
            }
            .sorted { $0.capturedAt > $1.capturedAt }
    }

    /// Parses the two-object `.ips` format: a one-line header, then the report body.
    public static func parse(data: Data, fileName: String, at date: Date) -> CrashReport? {
        guard let newline = data.firstIndex(of: 0x0A) else { return nil }
        let headerData = data[..<newline]
        let bodyData = data[data.index(after: newline)...]
        guard let header = try? JSONSerialization.jsonObject(with: Data(headerData)) as? [String: Any],
              let body = try? JSONSerialization.jsonObject(with: Data(bodyData)) as? [String: Any]
        else { return nil }

        let exception = body["exception"] as? [String: Any]
        let faultingThread = body["faultingThread"] as? Int ?? 0
        let threads = body["threads"] as? [[String: Any]] ?? []
        let frames = (threads.indices.contains(faultingThread) ? threads[faultingThread]["frames"] : nil)
            as? [[String: Any]] ?? []
        let symbols = frames.prefix(64).map { frame -> String in
            if let symbol = frame["symbol"] as? String, !symbol.isEmpty {
                return Self.sanitised(symbol, limit: 512)
            }
            if let offset = frame["imageOffset"] as? Int {
                return "imageOffset \(offset)"
            }
            return "frame"
        }

        let incident = (header["incident_id"] as? String) ?? UUID().uuidString
        return CrashReport(
            id: Self.sanitised(incident, limit: 128),
            capturedAt: date,
            appVersion: Self.sanitised(header["app_version"] as? String ?? "unknown", limit: 64),
            build: Self.sanitised(header["build_version"] as? String ?? "unknown", limit: 64),
            osVersion: Self.sanitised(header["os_version"] as? String ?? "unknown", limit: 128),
            exceptionType: Self.sanitised(exception?["type"] as? String ?? "unknown", limit: 64),
            signal: Self.sanitised(exception?["signal"] as? String ?? "", limit: 32),
            faultingThread: faultingThread,
            frames: symbols
        )
    }

    private static func sanitised(_ raw: String, limit: Int) -> String {
        let scalars = raw.unicodeScalars.map { scalar -> Character? in
            CharacterSet.controlCharacters.contains(scalar) ? " " : Character(scalar)
        }
        let collapsed = String(scalars.compactMap { $0 })
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .joined(separator: " ")
        return collapsed.count <= limit ? collapsed : String(collapsed.prefix(limit))
    }
}
