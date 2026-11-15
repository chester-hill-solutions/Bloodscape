import BaseKit
import CryptoKit
import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// The sidecar that answers "who is holding the agent socket, since when, and how do I get it back?"
///
/// `agent-surface.json` is a **map**: it changes rarely and clients poll it to find the port and the
/// socket. This record is a **snapshot of a moment**: it changes on every connection and every tool
/// call, so it lives beside the map rather than inside it. Mixing the two would churn the file a
/// client uses to discover the browser, and a half-written map is worse than no map.
///
/// It is written `0600`, atomically, next to the discovery file, and it never contains the bearer
/// token, page text, URLs, titles, or argument values. A client name is untrusted display text and is
/// sanitised before it is stored (`displayName`).
///
/// **A missing file is not "no client".** It means this build does not publish status — an older
/// build, or a launch that has not reached the publish yet. Readers must use
/// ``loadResult(from:)`` and keep `missing`/`unreadable` distinct from an available record with
/// `stdioClient == nil`.
public struct AgentStatus: Codable, Sendable, Equatable {

    /// Written into the application-support directory next to the workspace.
    public static let fileName = "agent-status.json"

    /// Bumped only for a shape change a reader cannot tolerate. Every field added so far is optional
    /// on decode, so an older record still reads.
    public static let schemaVersion = 1

    public struct Host: Codable, Sendable, Equatable {
        /// The browser process that wrote the record. Cross-checked by `crab doctor` against the
        /// discovery file, so a snapshot from a dead launch is not mistaken for the live one.
        public var pid: Int32
        public var startedAt: Date
        /// The idle lease (WS-U2) in seconds, `0` when off. A reader seeing a host close clients
        /// can tell whether the launch asked for eviction rather than guessing. Optional on
        /// decode: an older record has no such key, and must still decode (`AgentStatusTests`
        /// pins that shape).
        public var idleTimeout: TimeInterval

        public init(pid: Int32, startedAt: Date, idleTimeout: TimeInterval = 0) {
            self.pid = pid
            self.startedAt = startedAt
            self.idleTimeout = idleTimeout
        }

        enum CodingKeys: String, CodingKey {
            case pid
            case startedAt = "started_at"
            case idleTimeout = "idle_timeout"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.pid = try container.decode(Int32.self, forKey: .pid)
            self.startedAt = try container.decode(Date.self, forKey: .startedAt)
            self.idleTimeout = try container.decodeIfPresent(TimeInterval.self, forKey: .idleTimeout) ?? 0
        }
    }

    public struct Listener: Codable, Sendable, Equatable {
        /// `listening` or `unavailable`. The second is a real state: a socket that failed to bind is
        /// still a browser, and a status record that omitted the listener would make it look healthy.
        public var state: String
        public var socketPath: String
        /// The permissions actually on the socket file, e.g. `0600`. Never assumed.
        public var mode: String
        /// The socket file's inode, so a path reused by a later launch is detectable.
        public var inode: UInt64?

        public init(state: String, socketPath: String, mode: String, inode: UInt64? = nil) {
            self.state = state
            self.socketPath = socketPath
            self.mode = mode
            self.inode = inode
        }

        enum CodingKeys: String, CodingKey {
            case state
            case socketPath = "socket_path"
            case mode
            case inode
        }
    }

    /// The one stdio client the surface serves at a time. Its peer identity is kernel-reported, not
    /// client-supplied: a client cannot name itself as another process in this record.
    public struct StdioClient: Codable, Sendable, Equatable {
        public var sessionID: String
        /// The MCP `clientInfo.name`, sanitised. `nil` before `initialize`, when the name is not yet
        /// known — an empty string would be a claim, and the wrong one.
        public var name: String?
        public var transport: String
        public var peerPid: Int32?
        public var peerExecutable: String?
        public var peerStartedAt: Date?
        public var connectedAt: Date
        public var lastRequestAt: Date?
        public var capabilities: [String]
        public var readOnly: Bool
        /// The MCP revision this connection negotiated at `initialize`. `nil` before the handshake or
        /// when the record predates the field; a silent downgrade is exactly what this makes visible.
        public var protocolVersion: String?

        public init(
            sessionID: String,
            name: String?,
            transport: String = "stdio",
            peerPid: Int32?,
            peerExecutable: String?,
            peerStartedAt: Date?,
            connectedAt: Date,
            lastRequestAt: Date? = nil,
            capabilities: [String] = [],
            readOnly: Bool = true,
            protocolVersion: String? = nil
        ) {
            self.sessionID = sessionID
            self.name = name
            self.transport = transport
            self.peerPid = peerPid
            self.peerExecutable = peerExecutable
            self.peerStartedAt = peerStartedAt
            self.connectedAt = connectedAt
            self.lastRequestAt = lastRequestAt
            self.capabilities = capabilities
            self.readOnly = readOnly
            self.protocolVersion = protocolVersion
        }

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case name
            case transport
            case peerPid = "peer_pid"
            case peerExecutable = "peer_executable"
            case peerStartedAt = "peer_started_at"
            case connectedAt = "connected_at"
            case lastRequestAt = "last_request_at"
            case capabilities
            case readOnly = "read_only"
            case protocolVersion = "protocol_version"
        }

        /// Whether the kernel-reported peer process is gone.
        ///
        /// A registration whose pid no longer exists still occupies a slot in the record, and in the
        /// browser's table until the transport notices the close. Naming it stale is what keeps a
        /// reader from counting a ghost as a live agent (`FIELD-NOTES-15.md` §3). A record with no
        /// pid is `false`, not stale: "unknown" and "gone" are different facts.
        public var isStale: Bool {
            guard let peerPid, peerPid > 0 else { return false }
            return !AgentStatus.peerIsAlive(peerPid)
        }
    }

    public struct HTTPSession: Codable, Sendable, Equatable {
        public var sessionID: String
        public var name: String?
        public var transport: String
        public var connectedAt: Date
        public var lastRequestAt: Date?
        public var capabilities: [String]
        public var readOnly: Bool
        /// The MCP revision this connection negotiated at `initialize`. `nil` before the handshake or
        /// when the record predates the field; a silent downgrade is exactly what this makes visible.
        public var protocolVersion: String?

        public init(
            sessionID: String,
            name: String?,
            transport: String = "http",
            connectedAt: Date,
            lastRequestAt: Date? = nil,
            capabilities: [String] = [],
            readOnly: Bool = true,
            protocolVersion: String? = nil
        ) {
            self.sessionID = sessionID
            self.name = name
            self.transport = transport
            self.connectedAt = connectedAt
            self.lastRequestAt = lastRequestAt
            self.capabilities = capabilities
            self.readOnly = readOnly
        }

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case name
            case transport
            case connectedAt = "connected_at"
            case lastRequestAt = "last_request_at"
            case capabilities
            case readOnly = "read_only"
        }
    }

    public struct HTTP: Codable, Sendable, Equatable {
        public var listening: Bool
        public var port: Int
        public var sessions: [HTTPSession]

        public init(listening: Bool, port: Int, sessions: [HTTPSession]) {
            self.listening = listening
            self.port = port
            self.sessions = sessions
        }
    }

    public struct CDP: Codable, Sendable, Equatable {
        public var enabled: Bool
        public var address: String
        public var port: Int
        /// `nil` is the honest "not measured", and it must not be rendered as zero attached.
        public var attachedClients: Int?
        /// `available`, `unavailable`, or a future measured state.
        public var detection: String

        public init(
            enabled: Bool,
            address: String,
            port: Int,
            attachedClients: Int? = nil,
            detection: String = "unavailable"
        ) {
            self.enabled = enabled
            self.address = address
            self.port = port
            self.attachedClients = attachedClients
            self.detection = detection
        }

        enum CodingKeys: String, CodingKey {
            case enabled
            case address
            case port
            case attachedClients = "attached_clients"
            case detection
        }
    }

    /// The build that wrote this record, and the tool set it actually serves.
    ///
    /// A stale bundle silently lacks a verb the source documents (`FIELD-NOTES-9.md` §1). The tool
    /// count and digest let a newer `crab` compare what the app advertises with the catalogue it was
    /// compiled with, and say "the app is older than the CLI" instead of letting an agent discover it
    /// through `Unknown tool`.
    public struct Build: Codable, Sendable, Equatable {
        public var version: String
        public var number: String
        public var toolCount: Int
        public var toolDigest: String
        /// The `.app` the running process was launched from, when the app could report it.
        ///
        /// A stale-bundle warning is only actionable if it names **which** bundle is stale: several
        /// development bundles share one bundle identifier, so `open` on another one just activates
        /// the running app (`FIELD-NOTES-16.md` §8). Optional because an older record has no answer,
        /// and an empty string is treated as absent rather than printed as a directory.
        public var bundlePath: String?

        public init(
            version: String,
            number: String,
            toolCount: Int,
            toolDigest: String,
            bundlePath: String? = nil
        ) {
            self.version = version
            self.number = number
            self.toolCount = toolCount
            self.toolDigest = toolDigest
            self.bundlePath = bundlePath
        }

        enum CodingKeys: String, CodingKey {
            case version
            case number
            case toolCount = "tool_count"
            case toolDigest = "tool_digest"
            case bundlePath = "bundle_path"
        }
    }

    /// A stable digest of a tool catalogue: sorted names, one per line, SHA-256.
    public static func toolDigest(_ names: [String]) -> String {
        let body = names.sorted().joined(separator: "\n")
        return SHA256.hash(data: Data(body.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    public var schemaVersion: Int
    public var host: Host
    public var listener: Listener
    /// The writer clients attached to the stdio socket, oldest first. More than one is a supported
    /// state: each is its own session and the controller's per-tab ownership rule keeps them apart.
    public var stdioClients: [StdioClient]
    /// The observers attached to the read-only socket, oldest first. They never hold a mutating
    /// capability.
    public var readOnlyClients: [StdioClient]
    /// The first writer, kept for readers written before multiple clients existed. New code reads
    /// ``stdioClients``; this is a compatibility projection, not a second source of truth.
    public var stdioClient: StdioClient?
    /// The first read-only observer, for the same compatibility reason.
    public var readOnlyClient: StdioClient?
    /// The one-shot CLI call occupying the writer socket's **reserved** slot (DEC-28), when one is
    /// attached — `crab exec`, `crab tools` or `crab run`, confirmed at `initialize`. It is not one
    /// of the four harness slots and is not counted in ``stdioClients``: `clients: n/4` keeps
    /// meaning "the harness slots", and this field is how a reader names the reservation without
    /// arithmetic that would make four clients look like five. `nil` while the slot is free.
    public var reservedStdioClient: StdioClient?
    /// The caps the host enforces on each socket, so `crab status` can say `2/4` rather than guess.
    public var stdioCapacity: Int
    /// Whether the writer socket's reserved one-shot slot exists in the build that wrote this
    /// record: `1` from any host with the reservation, `0` (the decode default) from an older
    /// build whose four slots were the whole socket. The distinction is load-bearing: a reader
    /// must not say "a one-shot call still fits" about a host that has no such slot, so an older
    /// record keeps the old capacity meaning everywhere.
    public var stdioReservedCapacity: Int
    public var readOnlyCapacity: Int
    public var http: HTTP
    public var cdp: CDP
    /// The app build and the tool catalogue it serves. Optional on decode: an older record simply
    /// does not publish it, and `doctor` says so rather than guessing a version.
    public var build: Build?

    public init(
        schemaVersion: Int = AgentStatus.schemaVersion,
        host: Host,
        listener: Listener,
        stdioClient: StdioClient? = nil,
        readOnlyClient: StdioClient? = nil,
        stdioClients: [StdioClient] = [],
        reservedStdioClient: StdioClient? = nil,
        readOnlyClients: [StdioClient] = [],
        stdioCapacity: Int = 4,
        stdioReservedCapacity: Int = 0,
        readOnlyCapacity: Int = 4,
        http: HTTP,
        cdp: CDP,
        build: Build? = nil
    ) {
        let writers = stdioClients.isEmpty ? [stdioClient].compactMap { $0 } : stdioClients
        let readers = readOnlyClients.isEmpty ? [readOnlyClient].compactMap { $0 } : readOnlyClients
        self.schemaVersion = schemaVersion
        self.host = host
        self.listener = listener
        self.stdioClients = writers
        self.readOnlyClients = readers
        self.stdioClient = writers.first
        self.readOnlyClient = readers.first
        self.reservedStdioClient = reservedStdioClient
        self.stdioCapacity = max(1, stdioCapacity)
        self.stdioReservedCapacity = max(0, stdioReservedCapacity)
        self.readOnlyCapacity = max(1, readOnlyCapacity)
        self.http = http
        self.cdp = cdp
        self.build = build
    }

    /// Whether the writer socket would refuse **every** further client — the state a refusal and a
    /// `contended` diagnosis are allowed to claim: the harness slots are full **and** the reserved
    /// one-shot slot is taken.
    ///
    /// This is deliberately not "the harness slots are full". A one-shot CLI call still fits in
    /// exactly that state (DEC-28), so the old meaning produced the two field failures this row
    /// exists to fix: `crab status` reporting `contended` while `crab exec` succeeds, and a client
    /// printing "close one or reclaim" for a call that would work. A record from a build with no
    /// reserved slot (`stdioReservedCapacity == 0`) keeps the old meaning — full is full.
    public var isAtStdioCapacity: Bool {
        guard stdioClients.count >= stdioCapacity else { return false }
        guard stdioReservedCapacity > 0 else { return true }
        return reservedStdioClient != nil
    }

    /// The state the old cap could not name: every harness slot is held, **and** a one-shot CLI
    /// call (`crab exec`, `crab tools`, `crab run`) may still connect through the reserved slot.
    /// What `crab status` says instead of `contended`, so a person staring at `4/4` knows the
    /// one-shot call they are about to make will not be refused.
    public var oneShotCLIStillFits: Bool {
        stdioReservedCapacity > 0 && reservedStdioClient == nil && stdioClients.count >= stdioCapacity
    }

    /// Whether a kernel-reported pid still names a running process.
    ///
    /// `kill(pid, 0)` performs the existence and permission check without sending a signal. `EPERM`
    /// is a process that exists but is not ours to signal, so it is **alive**; only `ESRCH` is the
    /// "gone" answer. A pid of `0` or less is not a peer and is never alive.
    public static func peerIsAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Harness-slot clients whose peer process is gone. The reserved one-shot client is separate
    /// because `stdioClients` deliberately excludes it from the `n/4` count.
    public var staleStdioClientCount: Int { stdioClients.filter(\.isStale).count }
    public var staleReservedClient: Bool { reservedStdioClient?.isStale == true }
    public var staleReadOnlyClientCount: Int { readOnlyClients.filter(\.isStale).count }

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case host
        case listener
        case stdioClients = "stdio_clients"
        case readOnlyClients = "read_only_clients"
        case stdioClient = "stdio_client"
        case readOnlyClient = "read_only_client"
        case reservedStdioClient = "reserved_stdio_client"
        case stdioCapacity = "stdio_capacity"
        case stdioReservedCapacity = "stdio_reserved_capacity"
        case readOnlyCapacity = "read_only_capacity"
        case http
        case cdp
        case build
    }

    /// Decoded by hand with a default for every key added after v1, for the same reason
    /// `AgentSurfaceDiscovery` is: an older record read by a newer `crab` must not fail to parse.
    /// The required keys are the ones v1 always wrote; everything else is optional.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        host = try container.decode(Host.self, forKey: .host)
        listener = try container.decode(Listener.self, forKey: .listener)
        let legacyWriter = try container.decodeIfPresent(StdioClient.self, forKey: .stdioClient)
        let legacyReader = try container.decodeIfPresent(StdioClient.self, forKey: .readOnlyClient)
        let writers = try container.decodeIfPresent([StdioClient].self, forKey: .stdioClients)
        let readers = try container.decodeIfPresent([StdioClient].self, forKey: .readOnlyClients)
        stdioClients = writers ?? [legacyWriter].compactMap { $0 }
        readOnlyClients = readers ?? [legacyReader].compactMap { $0 }
        stdioClient = stdioClients.first
        readOnlyClient = readOnlyClients.first
        // Both reservation keys default the way an older record means them: no reserved client,
        // and a build whose four slots were the whole socket. `0` here is what keeps
        // `isAtStdioCapacity` honest for an older host — "still fits" must never be claimed about
        // a build that has no reserved slot to fit into.
        reservedStdioClient = try container.decodeIfPresent(StdioClient.self, forKey: .reservedStdioClient)
        stdioCapacity = max(1, try container.decodeIfPresent(Int.self, forKey: .stdioCapacity) ?? 4)
        stdioReservedCapacity = max(0, try container.decodeIfPresent(Int.self, forKey: .stdioReservedCapacity) ?? 0)
        readOnlyCapacity = max(1, try container.decodeIfPresent(Int.self, forKey: .readOnlyCapacity) ?? 4)
        http = try container.decodeIfPresent(HTTP.self, forKey: .http)
            ?? HTTP(listening: false, port: 0, sessions: [])
        cdp = try container.decodeIfPresent(CDP.self, forKey: .cdp)
            ?? CDP(enabled: false, address: "", port: 0)
        build = try container.decodeIfPresent(Build.self, forKey: .build)
    }

    // MARK: Location and persistence

    /// The default location, alongside `agent-surface.json`. Derived from `SupportDirectory` so the
    /// app and `crab` agree even when `CRAB_SUPPORT_DIR` relocates the launch.
    public static func defaultURL() -> URL {
        SupportDirectory.resolved.appendingPathComponent(fileName)
    }

    /// Writes the record atomically with mode `0600`.
    ///
    /// A plain `Data.write(options: .atomic)` creates its temporary file with the process umask and
    /// renames it into place, so the published file can be group/world-readable for a moment — and
    /// this record names the client's pid and executable. The temporary file is therefore created
    /// with `0600` first and renamed over the destination; the rename is the atomic step.
    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let created = FileManager.default.createFile(
            atPath: temporary.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        )
        guard created else {
            throw CocoaError(.fileWriteUnknown)
        }
        #if canImport(Darwin)
        guard rename(temporary.path, url.path) == 0 else {
            let code = errno
            try? FileManager.default.removeItem(at: temporary)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        #else
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: temporary, to: url)
        #endif
    }

    /// A missing or corrupt file is a state a reader must be able to tell apart from a record with
    /// no client. `nil` (the older convenience) loses that distinction, so this is the API `crab`
    /// and `crab doctor` use.
    public static func loadResult(from url: URL) -> AgentStatusLoad {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let status = try? decoder.decode(AgentStatus.self, from: data) else {
            return .unreadable
        }
        return .available(status)
    }

    /// Convenience for callers that only need the record and treat both failure states as absent.
    public static func load(from url: URL) -> AgentStatus? {
        if case .available(let status) = loadResult(from: url) { return status }
        return nil
    }

    // MARK: Display rules

    /// Client names are untrusted display text. Strip control characters (a newline in a name would
    /// forge a second line in a terminal report), collapse runs of whitespace, and cap the length so
    /// one client cannot fill a log or a status file.
    public static func displayName(_ raw: String, limit: Int = 80) -> String {
        let scalars = raw.unicodeScalars.map { scalar -> Character? in
            if CharacterSet.controlCharacters.contains(scalar) { return " " }
            return Character(scalar)
        }
        let collapsed = String(scalars.compactMap { $0 })
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit)) + "…"
    }

    /// A human age such as `18h 22m ago`, or `just now`. Used by the refusal and by `crab doctor`.
    public static func ageDescription(from: Date, to now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(from)))
        if seconds < 5 { return "just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 48 {
            let remainder = minutes % 60
            return remainder == 0 ? "\(hours)h ago" : "\(hours)h \(remainder)m ago"
        }
        let days = hours / 24
        return "\(days)d ago"
    }

    /// A stable local timestamp for the refusal and doctor output. Deliberately not ISO-8601: a
    /// person reading a terminal is comparing this to "when did I start that repl", not to a log.
    public static func displayDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// Idle time since the last request, or since connect when no request has arrived. Reuses
    /// `ageDescription` so a report reads one vocabulary; `#71` asked for last-activity to be
    /// surfaced so a reclaim choice names the idle holder rather than being a pid lottery.
    public static func idleDescription(
        lastRequestAt: Date?, connectedAt: Date, to now: Date = Date()
    ) -> String {
        let baseline = max(connectedAt, lastRequestAt ?? connectedAt)
        let seconds = max(0, Int(now.timeIntervalSince(baseline)))
        if seconds < 5 { return "idle just now" }
        if seconds < 60 { return "idle \(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "idle \(minutes)m" }
        let hours = minutes / 60
        if hours < 48 {
            let remainder = minutes % 60
            return remainder == 0 ? "idle \(hours)h" : "idle \(hours)h \(remainder)m"
        }
        return "idle \(hours / 24)d"
    }

    // MARK: Refusal and reclaim

    /// The message a client should see when the writer socket is **truly full** — every harness
    /// slot held and the reserved one-shot slot taken (``isAtStdioCapacity``).
    ///
    /// Returns `nil` when there is room — including the "harness slots full but a one-shot CLI call
    /// still fits" state, which is room for exactly that call and must not print a "close one or
    /// reclaim" instruction for it — or when the record does not belong to the browser the caller
    /// found — a stale snapshot must never accuse a process that is not holding *this* socket.
    public func capacityRefusalMessage(
        socketPath: String,
        expectedHostPID: Int32? = nil,
        now: Date = Date()
    ) -> String? {
        guard isAtStdioCapacity else { return nil }
        if let expectedHostPID, host.pid != expectedHostPID { return nil }
        // The reservation exists in this record and the socket is truly full, so the reserved slot
        // is held; naming it is what separates this refusal from the harness-slots-full state.
        let reservedHeld = stdioReservedCapacity > 0 && reservedStdioClient != nil
        let stale = staleStdioClientCount + (staleReservedClient ? 1 : 0)
        var lines: [String] = [
            "the browser already serves \(stdioClients.count) agents (capacity \(stdioCapacity))"
                + (reservedHeld ? ", and the reserved one-shot slot is taken" : "")
                + (stale > 0 ? "; \(stale) stale — their pids are gone" : "")
                + ":"
        ]
        for client in stdioClients + [reservedStdioClient].compactMap({ $0 }) {
            let name = client.name.map { AgentStatus.displayName($0) } ?? "an unnamed client"
            let pidText = client.peerPid.map { "pid \($0)" } ?? "pid unknown"
            var detail = "  \(name), \(pidText), connected \(AgentStatus.displayDate(client.connectedAt))"
                + " (\(AgentStatus.ageDescription(from: client.connectedAt, to: now)))"
            detail += ", \(AgentStatus.idleDescription(lastRequestAt: client.lastRequestAt, connectedAt: client.connectedAt, to: now))"
            if let last = client.lastRequestAt {
                detail += "; last request \(AgentStatus.displayDate(last))"
            }
            lines.append(detail)
        }
        if stale > 0 {
            lines.append("  \(stale) registration(s) name a process that is gone; `crab doctor --reclaim --all` or a relaunch frees the slot.")
        }
        if reservedHeld {
            lines.append("  Truly full: no further connection — one-shot or harness — fits until one of these leaves.")
        }
        lines.append("  socket \(socketPath)")
        lines.append("  Close one, attach with `--read-only`, or reclaim with "
            + "`crab doctor --reclaim --all` (or Disconnect all in the browser's Agent panel).")
        return lines.joined(separator: "\n")
    }

    /// The clients `crab doctor --reclaim` may signal. Deliberately conservative: the pid must be
    /// kernel-reported, must not be the caller, must not be the browser, and the executable must be a
    /// confirmed `crab` or `crab-mcp`. A record written by a build that could not read the executable
    /// is not enough to kill a process on.
    ///
    /// The reserved one-shot client is included: it is a real holder, and FIELD-NOTES-13 §4 is what
    /// happens when a one-shot entry cannot be cleared — a wedged reservation must be reclaimable
    /// like any other slot.
    public func reclaimTargets(callerPID: Int32 = getpid()) -> [AgentReclaimTarget] {
        (stdioClients + [reservedStdioClient].compactMap { $0 }).compactMap { client in
            guard let pid = client.peerPid else { return nil }
            let executable = client.peerExecutable
            let base = executable.map { URL(fileURLWithPath: $0).lastPathComponent }
            var refusal: String?
            if pid == callerPID {
                refusal = "the holder is this process"
            } else if pid == host.pid {
                refusal = "the holder is the browser itself"
            } else if base != "crab" && base != "crab-mcp" {
                refusal = "the holder is not a confirmed crab client"
                    + (base.map { " (executable \($0))" } ?? " (executable unknown)")
            }
            return AgentReclaimTarget(
                pid: pid,
                name: client.name.map { AgentStatus.displayName($0) } ?? "an unnamed client",
                executable: executable,
                refusal: refusal
            )
        }
    }

    /// The first reclaim target, for callers that predate multiple clients.
    public func reclaimTarget(callerPID: Int32 = getpid()) -> AgentReclaimTarget? {
        reclaimTargets(callerPID: callerPID).first
    }
}

/// The result of reading the status sidecar. The distinction between `missing` and `unreadable` is
/// the whole point: both mean "no trustworthy record", but only `missing` can be explained as an
/// older build.
public enum AgentStatusLoad: Sendable, Equatable {
    case missing
    case unreadable
    case available(AgentStatus)

    public var status: AgentStatus? {
        if case .available(let status) = self { return status }
        return nil
    }

    public var problem: String? {
        switch self {
        case .missing:
            "status_unavailable: this browser build does not publish \(AgentStatus.fileName)"
        case .unreadable:
            "status_unreadable: \(AgentStatus.fileName) exists but could not be decoded"
        case .available:
            nil
        }
    }
}

/// A holder `crab doctor --reclaim` has considered. `refusal` is set when the process must not be
/// signalled; the CLI reports it instead of guessing.
public struct AgentReclaimTarget: Sendable, Equatable {
    public var pid: Int32
    public var name: String
    public var executable: String?
    public var refusal: String?

    public init(pid: Int32, name: String, executable: String?, refusal: String? = nil) {
        self.pid = pid
        self.name = name
        self.executable = executable
        self.refusal = refusal
    }

    public var isReclaimable: Bool { refusal == nil }
}
