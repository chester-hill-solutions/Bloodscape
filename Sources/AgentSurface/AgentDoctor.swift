import BaseKit
import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// What `crab doctor` found, without connecting to the socket.
///
/// **Not connecting is the design.** A doctor that opened the socket would take the single client
/// slot, or contend for it, and would reproduce the exact failure it exists to diagnose. It reads the
/// discovery file and the status sidecar, cross-checks them, and reports.
public struct AgentDoctorReport: Sendable, Equatable {

    /// The four states `crab doctor` distinguishes. Each maps to one exit code.
    public enum Health: String, Sendable, Equatable {
        /// Browser live, socket free, status readable and current.
        case healthy
        /// No discovery file, or the pid it names is not running.
        case noBrowser = "no_browser"
        /// Browser live, but the socket is held or unavailable.
        case contended
        /// Browser live, but the status sidecar is missing, unreadable, or from another launch.
        case stale
    }

    public var health: Health
    public var discoveryPath: String
    public var statusPath: String
    public var discovery: AgentSurfaceDiscovery?
    public var status: AgentStatus?
    public var discoveryProblem: String?
    public var statusProblem: String?
    public var socketPath: String?
    public var socketExists: Bool
    public var socketMode: String?
    public var socketInode: UInt64?
    public var repair: String

    /// `0` healthy, `1` no live browser, `2` contended/unavailable, `3` stale status.
    public var exitCode: Int32 {
        switch health {
        case .healthy: 0
        case .noBrowser: 1
        case .contended: 2
        case .stale: 3
        }
    }

    /// Reads both files and classifies the state. Pure apart from two file reads and a `kill(pid, 0)`
    /// liveness probe; no socket is opened.
    public static func inspect(
        discoveryURL: URL,
        statusURL: URL,
        now: Date = Date()
    ) -> AgentDoctorReport {
        let discovery = AgentSurfaceDiscovery.load(from: discoveryURL)
        let statusResult = AgentStatus.loadResult(from: statusURL)

        guard let discovery else {
            let problem = FileManager.default.fileExists(atPath: discoveryURL.path)
                ? "the discovery file exists but could not be decoded"
                : "no discovery file"
            return AgentDoctorReport(
                health: .noBrowser,
                discoveryPath: discoveryURL.path,
                statusPath: statusURL.path,
                discovery: nil,
                status: statusResult.status,
                discoveryProblem: problem,
                statusProblem: statusResult.problem,
                socketPath: nil,
                socketExists: false,
                socketMode: nil,
                socketInode: nil,
                repair: "Start crab-browser, then run `crab doctor` again."
            )
        }

        // `kill(pid, 0)` performs the permission and existence check without sending a signal.
        let hostAlive = kill(discovery.pid, 0) == 0
        let facts = socketFacts(path: discovery.mcpSocketPath)

        guard hostAlive else {
            return AgentDoctorReport(
                health: .noBrowser,
                discoveryPath: discoveryURL.path,
                statusPath: statusURL.path,
                discovery: discovery,
                status: statusResult.status,
                discoveryProblem: "the discovery file names pid \(discovery.pid), which is not running",
                statusProblem: statusResult.problem,
                socketPath: discovery.mcpSocketPath,
                socketExists: facts.exists,
                socketMode: facts.mode,
                socketInode: facts.inode,
                repair: facts.exists
                    ? "The discovery file names pid \(discovery.pid), which is not running. "
                        + "The socket file is present but no browser is serving it. Relaunch crab-browser."
                    : "The discovery file is stale. Relaunch crab-browser."
            )
        }

        guard let status = statusResult.status else {
            return AgentDoctorReport(
                health: .stale,
                discoveryPath: discoveryURL.path,
                statusPath: statusURL.path,
                discovery: discovery,
                status: nil,
                discoveryProblem: nil,
                statusProblem: statusResult.problem,
                socketPath: discovery.mcpSocketPath,
                socketExists: facts.exists,
                socketMode: facts.mode,
                socketInode: facts.inode,
                repair: "The browser is running but its status record is unavailable. "
                    + "Relaunch crab-browser to publish it."
            )
        }

        // A status file from a previous launch can name a holder that is long gone. Cross-check the
        // host identity before saying anything about the client.
        let hostMismatch = status.host.pid != discovery.pid
            || abs(status.host.startedAt.timeIntervalSince(discovery.startedAt)) > 2
        let socketMismatch = status.listener.socketPath != discovery.mcpSocketPath
        if hostMismatch || socketMismatch {
            return AgentDoctorReport(
                health: .stale,
                discoveryPath: discoveryURL.path,
                statusPath: statusURL.path,
                discovery: discovery,
                status: status,
                discoveryProblem: nil,
                statusProblem: "the status record belongs to another launch",
                socketPath: discovery.mcpSocketPath,
                socketExists: facts.exists,
                socketMode: facts.mode,
                socketInode: facts.inode,
                repair: "Relaunch crab-browser so the discovery and status files agree."
            )
        }

        if status.listener.state != "listening" || !facts.exists {
            return AgentDoctorReport(
                health: .contended,
                discoveryPath: discoveryURL.path,
                statusPath: statusURL.path,
                discovery: discovery,
                status: status,
                discoveryProblem: nil,
                statusProblem: statusResult.problem,
                socketPath: discovery.mcpSocketPath,
                socketExists: facts.exists,
                socketMode: facts.mode,
                socketInode: facts.inode,
                repair: "The browser is running but its agent socket is unavailable. "
                    + "Relaunch crab-browser."
            )
        }

        if status.isAtStdioCapacity {
            // The reservation wording appears only when the record has one, so an older record's
            // repair text is unchanged — and the truly-full claim is only ever made here, in the
            // one state where every slot, reserved included, is taken.
            let reservedTaken = status.stdioReservedCapacity > 0
                ? " and its reserved one-shot slot is taken" : ""
            return AgentDoctorReport(
                health: .contended,
                discoveryPath: discoveryURL.path,
                statusPath: statusURL.path,
                discovery: discovery,
                status: status,
                discoveryProblem: nil,
                statusProblem: nil,
                socketPath: discovery.mcpSocketPath,
                socketExists: true,
                socketMode: facts.mode,
                socketInode: facts.inode,
                repair: "The writer socket already serves \(status.stdioClients.count) agents "
                    + "(capacity \(status.stdioCapacity))\(reservedTaken). Close one, attach with "
                    + "`--read-only`, or reclaim with `crab doctor --reclaim --all`."
            )
        }

        return AgentDoctorReport(
            health: .healthy,
            discoveryPath: discoveryURL.path,
            statusPath: statusURL.path,
            discovery: discovery,
            status: status,
            discoveryProblem: nil,
            statusProblem: nil,
            socketPath: discovery.mcpSocketPath,
            socketExists: true,
            socketMode: facts.mode,
            socketInode: facts.inode,
            repair: "none — the browser is healthy."
        )
    }

    // MARK: Rendering

    /// A terminal report. Deliberately ordered from the outermost fact inward: support directory,
    /// discovery, browser, socket, status, client, HTTP, CDP, then the one-line repair.
    public func text(now: Date = Date()) -> String {
        var lines: [String] = []
        lines.append("crab doctor")
        lines.append("support:   \(URL(fileURLWithPath: discoveryPath).deletingLastPathComponent().path)")
        lines.append("discovery: \(discoveryPath) — \(discoveryProblem ?? "ok")")

        if let discovery {
            lines.append("browser:   pid \(discovery.pid), started "
                + "\(AgentStatus.displayDate(discovery.startedAt)) "
                + "(\(AgentStatus.ageDescription(from: discovery.startedAt, to: now)))")
        }

        if let socketPath {
            let mode = socketMode ?? "unknown"
            let inode = socketInode.map { String($0) } ?? "unknown"
            let state: String
            if health == .noBrowser {
                state = socketExists ? "present, but no browser is serving it" : "missing"
            } else {
                state = socketExists ? "mode \(mode), inode \(inode)" : "missing"
            }
            lines.append("socket:    \(socketPath) — \(state)")
        }

        if let statusProblem {
            lines.append("status:    \(statusProblem)")
        } else if let status {
            lines.append("status:    schema \(status.schemaVersion), listener \(status.listener.state)")
            if let build = status.build {
                lines.append("build:     \(build.version) (\(build.number)), \(build.toolCount) tools")
                if let path = build.bundlePath, !path.isEmpty {
                    lines.append("bundle:    \(path)")
                }
            }
        }
        if let warning = buildWarning {
            lines.append("build:     \(warning)")
        }

        if statusProblem == nil, let status {
            lines.append(contentsOf: clientLines(
                status.stdioClients, label: "clients", capacity: status.stdioCapacity,
                now: now, detailed: true,
                reservedClient: status.reservedStdioClient,
                oneShotStillFits: status.oneShotCLIStillFits
            ))
            if !status.readOnlyClients.isEmpty {
                lines.append(contentsOf: clientLines(
                    status.readOnlyClients, label: "readers", capacity: status.readOnlyCapacity,
                    now: now, detailed: false
                ))
            }
        }

        if let http = status?.http {
            if http.listening {
                lines.append("http:      listening on 127.0.0.1:\(http.port), "
                    + "\(http.sessions.count) session(s)")
                for session in http.sessions {
                    lines.append("           \(session.name ?? "unnamed") — \(session.sessionID)")
                }
            } else {
                lines.append("http:      off")
            }
        }

        if let cdp = status?.cdp {
            if cdp.enabled {
                let attached = cdp.attachedClients.map { "\($0) attached" } ?? "attachment not measured"
                lines.append("cdp:       enabled on \(cdp.address):\(cdp.port) — \(attached), "
                    + "detection \(cdp.detection)")
            } else {
                lines.append("cdp:       off")
            }
        }

        lines.append("repair:    \(repair)")
        return lines.joined(separator: "\n")
    }

    /// One block of client lines, shared by `doctor` and `status`. `status` asks for the compact form;
    /// `doctor` carries the peer, capabilities and transport detail. The reserved one-shot client and
    /// the "still fits" note are writer-socket facts, so they render only in that block.
    private func clientLines(
        _ clients: [AgentStatus.StdioClient],
        label: String,
        capacity: Int,
        now: Date,
        detailed: Bool,
        reservedClient: AgentStatus.StdioClient? = nil,
        oneShotStillFits: Bool = false
    ) -> [String] {
        func summary(_ client: AgentStatus.StdioClient) -> String {
            let name = client.name.map { AgentStatus.displayName($0) } ?? "unnamed"
            var line = "\(name), pid \(client.peerPid.map(String.init) ?? "unknown")"
            line += ", connected \(AgentStatus.displayDate(client.connectedAt))"
            line += " (\(AgentStatus.ageDescription(from: client.connectedAt, to: now)))"
            line += ", \(AgentStatus.idleDescription(lastRequestAt: client.lastRequestAt, connectedAt: client.connectedAt, to: now))"
            if let last = client.lastRequestAt {
                line += "; last request \(AgentStatus.displayDate(last))"
            }
            if client.isStale {
                line += " — stale: pid is gone"
            }
            return line
        }
        guard !clients.isEmpty || reservedClient != nil else { return ["\(label):    none"] }
        let stale = clients.filter(\.isStale).count
        var lines = ["\(label):    \(clients.count)/\(capacity)"
            + (stale > 0 ? " (\(stale) stale)" : "")]
        for client in clients {
            lines.append("           \(summary(client))")
            if detailed {
                if let executable = client.peerExecutable, !executable.isEmpty {
                    lines.append("           executable \(executable)")
                }
                lines.append("           transport \(client.transport); session \(client.sessionID)")
                lines.append("           capabilities "
                    + (client.capabilities.isEmpty ? "none" : client.capabilities.joined(separator: ", ")))
                lines.append("           read-only \(client.readOnly)")
            }
        }
        if let reservedClient {
            // Not one of the four: named on its own line so the count above stays `n/4` — the
            // reservation changes the meaning of "4/4", not the number a reader compares against.
            lines.append("reserved:  \(summary(reservedClient)) — the one-shot CLI slot")
        }
        if oneShotStillFits {
            // The honest rendering of "harness slots full": not contended, because the call a
            // person is about to make still fits. Saying nothing here is how `crab status` came
            // to report contended while `crab exec` succeeded.
            lines.append("reserved:  free — a one-shot CLI call (crab exec) may still connect")
        }
        return lines
    }

    /// A compact one-screen answer to "is the browser reachable, and who has it?".
    ///
    /// `doctor` is the diagnostic report; `status` is the question a person or agent asks first.
    /// Both read the discovery and status files and **neither opens the socket**, so asking does not
    /// disturb the session being inspected. Exit codes are the doctor's: 0 healthy, 1 no browser,
    /// 2 contended, 3 stale.
    public func statusText(now: Date = Date()) -> String {
        var lines = ["crab status", "health:    \(health.rawValue)"]

        if let discovery, health != .noBrowser {
            lines.append(
                "browser:   running, pid \(discovery.pid), started "
                + "\(AgentStatus.displayDate(discovery.startedAt)) "
                + "(\(AgentStatus.ageDescription(from: discovery.startedAt, to: now)))"
            )
        } else {
            lines.append("browser:   not running"
                + (discoveryProblem.map { " — \($0)" } ?? ""))
        }

        if health == .noBrowser, let socketPath {
            lines.append("socket:    \(socketPath) — "
                + (socketExists ? "present, but no browser is serving it" : "missing"))
        }
        guard health != .noBrowser else {
            lines.append("repair:    \(repair)")
            return lines.joined(separator: "\n")
        }
        let status = currentStatus
        if let socketPath {
            lines.append("socket:    \(socketPath) — "
                + (socketExists ? "mode \(socketMode ?? "unknown")" : "missing"))
        }

        if let statusProblem {
            lines.append("status:    \(statusProblem)")
        } else if let status {
            if let build = status.build {
                lines.append("build:     \(build.version) (\(build.number)), \(build.toolCount) tools")
                if let path = build.bundlePath, !path.isEmpty {
                    lines.append("bundle:    \(path)")
                }
            }
            lines.append(contentsOf: clientLines(
                status.stdioClients, label: "clients", capacity: status.stdioCapacity,
                now: now, detailed: false,
                reservedClient: status.reservedStdioClient,
                oneShotStillFits: status.oneShotCLIStillFits
            ))
            if !status.readOnlyClients.isEmpty {
                lines.append(contentsOf: clientLines(
                    status.readOnlyClients, label: "readers", capacity: status.readOnlyCapacity,
                    now: now, detailed: false
                ))
            }
        }
        if let warning = buildWarning {
            lines.append("warning:   \(warning)")
        }

        if let cdp = status?.cdp {
            lines.append(cdp.enabled
                ? "cdp:       on \(cdp.address):\(cdp.port)"
                : "cdp:       off")
        }
        if let http = status?.http, http.listening {
            lines.append("http:      on 127.0.0.1:\(http.port)")
        }
        if health != .healthy {
            lines.append("repair:    \(repair)")
        }
        return lines.joined(separator: "\n")
    }

    /// Only validated live records may supply flattened current-client/endpoint facts.
    private var currentStatus: AgentStatus? {
        guard health == .healthy || health == .contended, statusProblem == nil else { return nil }
        return status
    }

    /// The stale-bundle warning (`FIELD-NOTES-9.md` §1): the app publishes the tool set it actually
    /// serves, and a `crab` built from a different catalogue can say the app is older instead of
    /// letting an agent discover it through `Unknown tool`. `nil` when they agree or the record is not
    /// trustworthy; a record with no `build` predates this check and is named as such.
    public var buildWarning: String? {
        guard statusProblem == nil, let status else { return nil }
        let expectedCount = ToolCatalog.all.count
        let expectedDigest = AgentStatus.toolDigest(ToolCatalog.all.map(\.name))
        guard let build = status.build else {
            return "The running app does not publish its tool set (it predates this check). "
                + "Rebuild with ./scripts/bundle.sh."
        }
        guard build.toolDigest != expectedDigest || build.toolCount != expectedCount else { return nil }
        // Naming the bundle is the actionable half: several development bundles share one identifier,
        // and `open`ing a newer one only activates the running app (`FIELD-NOTES-16.md` §8).
        let which = (build.bundlePath?.isEmpty == false)
            ? "The running app (\(build.bundlePath!)) advertises"
            : "The running app advertises"
        return "\(which) \(build.toolCount) tools; this crab expects \(expectedCount). "
            + "That bundle is older than the CLI — quit it and rebuild with ./scripts/bundle.sh."
    }

    /// One JSON object for scripts and agents. The same facts as ``text(now:)``, with dates as
    /// ISO-8601 strings and the status/discovery records embedded rather than flattened.
    public func jsonString() -> String {
        var object: [String: Any] = [
            "health": health.rawValue,
            "exit_code": Int(exitCode),
            "discovery_path": discoveryPath,
            "status_path": statusPath,
            "socket_exists": socketExists,
            "repair": repair,
            "browser_running": health != .noBrowser,
            "status_current": currentStatus != nil,
            // Both verbs read the same report, so this is the one place the "socket up, browser
            // down" distinction is named for a script. `socket_exists` alone cannot tell it apart
            // from a healthy browser that happens to have a socket.
            "socket_up_browser_down": health == .noBrowser && socketExists,
        ]
        if let discoveryProblem { object["discovery_problem"] = discoveryProblem }
        if let statusProblem { object["status_problem"] = statusProblem }
        if let warning = buildWarning { object["build_warning"] = warning }
        if let discovery, let encoded = Self.encode(discovery) { object["discovery"] = encoded }
        if let status, let encoded = Self.encode(status) { object["status"] = encoded }
        var socket: [String: Any] = ["exists": socketExists]
        if let socketPath { socket["path"] = socketPath }
        if let socketMode { socket["mode"] = socketMode }
        if let socketInode { socket["inode"] = socketInode }
        object["socket"] = socket
        if let status = currentStatus {
            object["clients"] = status.stdioClients.map { Self.clientObject($0) }
            object["read_only_clients"] = status.readOnlyClients.map { Self.clientObject($0) }
            object["stale_clients"] = status.staleStdioClientCount
            object["stale_read_only_clients"] = status.staleReadOnlyClientCount
            object["stale_reserved_client"] = status.staleReservedClient
            // The singular keys are the v1 shape, kept for readers that predate multiple clients.
            if let client = status.stdioClients.first {
                object["client"] = Self.clientObject(client)
            }
            if let reader = status.readOnlyClients.first {
                object["read_only_client"] = Self.clientObject(reader)
            }
            // The reserved one-shot slot: carried under its own key (and flagged inside the
            // object) rather than appended to `clients`, so a script counting `clients` against
            // `stdio_capacity` keeps comparing like with like.
            if let reserved = status.reservedStdioClient {
                object["reserved_client"] = Self.clientObject(reserved, reserved: true)
            }
            if status.oneShotCLIStillFits {
                object["one_shot_cli_still_fits"] = true
            }
        }
        if let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) {
            return String(decoding: data, as: UTF8.self)
        }
        return "{}"
    }
    private static func encode<T: Encodable>(_ value: T) -> Any? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: date)
    }

    private static func clientObject(
        _ client: AgentStatus.StdioClient, reserved: Bool = false
    ) -> [String: Any] {
        [
            "name": client.name ?? NSNull(),
            "pid": client.peerPid ?? NSNull(),
            "executable": client.peerExecutable ?? NSNull(),
            "connected_at": Self.iso(client.connectedAt),
            "last_request_at": client.lastRequestAt.map(Self.iso) ?? NSNull(),
            "transport": client.transport,
            "session_id": client.sessionID,
            "capabilities": client.capabilities,
            "read_only": client.readOnly,
            "reserved": reserved,
            "stale": client.isStale,
        ]
    }

    private static func socketFacts(path: String) -> (exists: Bool, mode: String?, inode: UInt64?) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else {
            return (false, nil, nil)
        }
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        return (true, String(format: "%04o", permissions & 0o777), inode)
    }
}
