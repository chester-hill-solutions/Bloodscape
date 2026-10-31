import BaseKit
import EngineBridge
import Foundation

/// Everything a local client needs in order to reach a running crab-browser.
///
/// **Three endpoints matter and no two of them are the same port** (`AGENT-SURFACE.md` §7, "The
/// second port nobody remembers"), and they are not interchangeable:
///
/// - the **CDP** endpoint is unauthenticated by design and exists for page-level tooling — off
///   unless explicitly asked for;
/// - the **agent surface** over a Unix-domain socket, whose boundary is filesystem permissions
///   (`0600`), needs no token because the socket *is* the credential;
/// - the **agent HTTP** endpoint, whose boundary has to be an explicit token because TCP carries no
///   filesystem permission with it.
///
/// None of them is discoverable by guessing on a real machine, so all three are published here.
///
/// The point of this file is to remove a guess. A fixed CDP port means "whoever gets there first",
/// and this project watched that go wrong: a real Chrome held `127.0.0.1:9222` (IPv4) while crab
/// held `[::1]:9222` (IPv6), both binds succeeded, and a client pointed at IPv4 silently drove
/// Chrome. Reading a published port instead of assuming one is the whole mitigation.
///
/// **The bearer token is deliberately absent from this file.** §7's second non-negotiable forbids
/// persisting it across a restart, and this file is readable by every process the user runs — a
/// secret here would be readable by exactly the thing tier 2 adds a token to defend against.
public struct AgentSurfaceDiscovery: Codable, Sendable, Equatable {
    /// Written into the application-support directory next to the workspace.
    public static let fileName = "agent-surface.json"

    /// The address the CDP listener actually bound. IPv6 loopback is spelled `[::1]` — brackets
    /// included, because that is what goes in a URL.
    public var cdpAddress: String
    public var cdpPort: Int
    /// Absolute path of the socket the agent surface listens on.
    public var mcpSocketPath: String
    /// Absolute path of the **read-only** socket, or `""` when this build does not serve one.
    ///
    /// A second, read-only connection lets a person or agent inspect the browser while the writer
    /// holds `mcpSocketPath` (FIELD-NOTES-6 N5). It carries `read:sidebar` and `read:page` and none of
    /// the mutating capabilities; it is not a second writer.
    public var readOnlySocketPath: String
    /// The address the **agent HTTP** listener bound, or `""` when it is not running. Only ever
    /// `127.0.0.1`: a non-loopback bind is refused outright (§4 S7).
    public var agentHTTPAddress: String
    /// The agent HTTP port, or `0` when the listener is not running.
    public var agentHTTPPort: Int
    /// Whether the agent HTTP listener is up *right now*.
    ///
    /// Distinct from `agentHTTPPort != 0`, and deliberately so: the port is a fact about the
    /// process's whole life while this flag is a fact about this moment. The kill switch turns the
    /// listener off without the port becoming meaningless, and a client that only checked the port
    /// would keep knocking on a door that has been closed and re-published as closed.
    public var agentHTTPListening: Bool
    /// The process that wrote this, so a stale file can be told from a live one.
    public var pid: Int32
    public var startedAt: Date

    public init(
        cdpAddress: String,
        cdpPort: Int,
        mcpSocketPath: String,
        readOnlySocketPath: String = "",
        agentHTTPAddress: String = "",
        agentHTTPPort: Int = 0,
        agentHTTPListening: Bool = false,
        pid: Int32,
        startedAt: Date
    ) {
        self.cdpAddress = cdpAddress
        self.cdpPort = cdpPort
        self.mcpSocketPath = mcpSocketPath
        self.readOnlySocketPath = readOnlySocketPath
        self.agentHTTPAddress = agentHTTPAddress
        self.agentHTTPPort = agentHTTPPort
        self.agentHTTPListening = agentHTTPListening
        self.pid = pid
        self.startedAt = startedAt
    }

    /// Decoded by hand, with a default for every key, for the same reason `BrowserSettings` is: the
    /// synthesized decoder treats a key added in a *later* build as fatal on the older file it is
    /// missing from, and a client reading a discovery file written before tier 2 existed must see
    /// "no HTTP endpoint", not "no browser". A discovery file that fails to parse is worse than one
    /// that is merely old — it sends the client looking for a browser that is actually running.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cdpAddress = try container.decode(String.self, forKey: .cdpAddress)
        cdpPort = try container.decode(Int.self, forKey: .cdpPort)
        mcpSocketPath = try container.decode(String.self, forKey: .mcpSocketPath)
        readOnlySocketPath = try container.decodeIfPresent(String.self, forKey: .readOnlySocketPath) ?? ""
        agentHTTPAddress = try container.decodeIfPresent(String.self, forKey: .agentHTTPAddress) ?? ""
        agentHTTPPort = try container.decodeIfPresent(Int.self, forKey: .agentHTTPPort) ?? 0
        agentHTTPListening = try container.decodeIfPresent(Bool.self, forKey: .agentHTTPListening) ?? false
        pid = try container.decode(Int32.self, forKey: .pid)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
    }

    /// The base a CDP client should talk to, e.g. `http://[::1]:41234`.
    public var cdpBaseURL: String { "http://\(cdpAddress):\(cdpPort)" }

    /// The base an MCP-over-HTTP client should talk to, e.g. `http://127.0.0.1:41234`, or `nil`
    /// when the listener is not up. `nil` rather than a URL built from a zero port, because a
    /// plausible-looking address that answers nothing is precisely the failure this record exists to
    /// prevent — the same reason `cdpBaseURL` is allowed to be meaningless when CDP is off.
    public var agentHTTPBaseURL: String? {
        guard agentHTTPListening, agentHTTPPort != 0, !agentHTTPAddress.isEmpty else { return nil }
        return "http://\(agentHTTPAddress):\(agentHTTPPort)"
    }

    /// The default location, alongside `workspace.json`.
    ///
    /// Derived from `SupportDirectory` rather than recomputed, so `crab-mcp` and the app agree on
    /// where the file is — including when `CRAB_SUPPORT_DIR` relocates the support directory for a
    /// scratch launch. A client looking in the real directory while the browser wrote to a scratch
    /// one would report "no browser running" against a browser that is running.
    public static func defaultURL() -> URL {
        SupportDirectory.resolved.appendingPathComponent(fileName)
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

    /// Removes a `DevToolsActivePort` left by a previous launch.
    ///
    /// When CDP is **disabled** this build writes nothing, so the file is neither updated nor removed
    /// by the engine. A client keyed on the documented file then finds a **dead port owned by a
    /// previous launch** — the field measured one 17 hours old, while `agent-surface.json` correctly
    /// said `cdpPort: 0`. Removing it at launch makes "no file" mean "no CDP", which is the truth,
    /// instead of leaving the two discovery paths disagreeing.
    public static func removeDevToolsActivePort(cacheDirectory: URL) {
        try? FileManager.default.removeItem(at: devToolsActivePortURL(cacheDirectory: cacheDirectory))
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
