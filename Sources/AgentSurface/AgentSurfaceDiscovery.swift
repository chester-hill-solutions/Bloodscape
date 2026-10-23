import EngineBridge
import Foundation

/// Everything a local client needs in order to reach a running crab-browser.
///
/// Two ports matter and they are not the same port (`AGENT-SURFACE.md` §7, "The second port nobody
/// remembers"). The **CDP** endpoint is unauthenticated by design and exists for page-level tooling;
/// the **agent surface** is reached over a Unix-domain socket. Neither is discoverable by guessing
/// on a real machine, so both are published here.
///
/// The point of this file is to remove a guess. A fixed CDP port means "whoever gets there first",
/// and this project watched that go wrong: a real Chrome held `127.0.0.1:9222` (IPv4) while crab
/// held `[::1]:9222` (IPv6), both binds succeeded, and a client pointed at IPv4 silently drove
/// Chrome. Reading a published port instead of assuming one is the whole mitigation.
public struct AgentSurfaceDiscovery: Codable, Sendable, Equatable {
    /// Written into the application-support directory next to the workspace.
    public static let fileName = "agent-surface.json"

    /// The address the CDP listener actually bound. IPv6 loopback is spelled `[::1]` — brackets
    /// included, because that is what goes in a URL.
    public var cdpAddress: String
    public var cdpPort: Int
    /// Absolute path of the socket the agent surface listens on.
    public var mcpSocketPath: String
    /// The process that wrote this, so a stale file can be told from a live one.
    public var pid: Int32
    public var startedAt: Date

    public init(
        cdpAddress: String,
        cdpPort: Int,
        mcpSocketPath: String,
        pid: Int32,
        startedAt: Date
    ) {
        self.cdpAddress = cdpAddress
        self.cdpPort = cdpPort
        self.mcpSocketPath = mcpSocketPath
        self.pid = pid
        self.startedAt = startedAt
    }

    /// The base a CDP client should talk to, e.g. `http://[::1]:41234`.
    public var cdpBaseURL: String { "http://\(cdpAddress):\(cdpPort)" }

    /// The default location, alongside `workspace.json`.
    public static func defaultURL() -> URL {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("crab-browser", isDirectory: true)
        return support.appendingPathComponent(fileName)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
    }

    /// Tolerates a missing or corrupt file by returning `nil` — a client should report "no browser
    /// running", not crash on a half-written file from a build that was killed.
    public static func load(from url: URL) -> AgentSurfaceDiscovery? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(AgentSurfaceDiscovery.self, from: data)
    }

    /// **The port CEF chose is here, not in this file.** CEF publishes an ephemeral port to
    /// `<cache-dir>/DevToolsActivePort`; the app reads that and copies the value across, so this
    /// type stays independent of CEF (see `EngineBridge`'s seam rule).
    public static func devToolsActivePortURL(cacheDirectory: URL) -> URL {
        cacheDirectory.appendingPathComponent("DevToolsActivePort")
    }

    /// CEF writes the port on the first line and the browser's WebSocket path on the second.
    ///
    /// Parsed defensively: the file is written by another process asynchronously, so a client can
    /// legitimately observe it empty or halfway through. Returning `nil` lets the caller retry.
    ///
    /// Splitting on *any* newline rather than on `"\n"` is deliberate: CEF may write CRLF, and
    /// splitting only on LF leaves a stray carriage return glued to the port digits, which makes
    /// `Int(_:)` fail for a file that is perfectly well-formed.
    public static func parseDevToolsActivePort(_ text: String) -> (port: Int, path: String)? {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first, let port = Int(first), (1...65535).contains(port) else {
            return nil
        }
        return (port, lines.count > 1 ? lines[1] : "")
    }

    /// Waits for CEF to publish its port, because CEF writes the file *after* the runtime is up and
    /// a caller that reads exactly once at launch can legitimately find nothing.
    ///
    /// Blocking on purpose: the only caller is the app's launch path, which has to publish the
    /// discovery file before any client can look for it. Returns `nil` on timeout rather than
    /// throwing, because "CDP is not available" is a state the browser can be in, not an error.
    public static func waitForDevToolsActivePort(
        cacheDirectory: URL,
        timeout: TimeInterval = 20
    ) -> Int? {
        let deadline = Date().addingTimeInterval(timeout)
        let url = devToolsActivePortURL(cacheDirectory: cacheDirectory)
        repeat {
            if let text = try? String(contentsOf: url, encoding: .utf8),
               let parsed = parseDevToolsActivePort(text) {
                return parsed.port
            }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return nil
    }
}
