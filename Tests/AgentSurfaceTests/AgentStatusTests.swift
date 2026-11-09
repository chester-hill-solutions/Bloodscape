import BaseKit
import Darwin
import EngineBridge
import Foundation
import XCTest

@testable import AgentSurface

/// A real socket peer that initializes normally but deliberately never answers a tool call.
private final class StalledCLIEndpoint: @unchecked Sendable {
    private let lock = NSLock()
    private var channels: [UnixSocketChannel] = []
    private var methods: [String] = []

    func accept(_ channel: UnixSocketChannel) {
        lock.lock(); channels.append(channel); lock.unlock()
        channel.onLine = { [weak self, weak channel] line in
            guard let self, let data = line.data(using: .utf8),
                  let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = request["method"] as? String else { return }
            self.lock.lock(); self.methods.append(method); self.lock.unlock()
            if method == "initialize", let id = request["id"] {
                let response: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": [:]]
                if let bytes = try? JSONSerialization.data(withJSONObject: response),
                   let reply = String(data: bytes, encoding: .utf8) { channel?.send(reply) }
            }
            // Deliberately never answer tools/call, modelling the native-popup stall.
        }
    }

    func observedMethods() -> [String] { lock.lock(); defer { lock.unlock() }; return methods }
    func close() { lock.lock(); let copy = channels; channels = []; lock.unlock(); copy.forEach { $0.close() } }
}

/// A raw writer-socket client that speaks enough MCP to model one CLI connection: initialize under
/// a chosen name, await the replies, then close. The one-shot lifecycle (connect → `initialize` →
/// one call → the socket closes) is FIELD-NOTES-13 §4's exact shape, so the reserved-slot tests
/// drive it directly rather than through a subprocess they cannot hold open.
private final class RawCLIClient: @unchecked Sendable {
    private let lock = NSLock()
    private let channel: UnixSocketChannel
    private var responses: [[String: Any]] = []
    private var closed = false
    private var nextID = 0

    init(socketPath: String, label: String) throws {
        channel = try UnixSocketListener.connect(
            path: socketPath, queue: DispatchQueue(label: "crab.test.raw-cli-\(label)")
        )
        // `@Sendable` per the channel's contract: the handler runs on the channel's queue, never
        // the test's.
        channel.onLine = { @Sendable [weak self] line in
            guard let self, let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.lock.lock()
            self.responses.append(object)
            self.lock.unlock()
        }
        channel.onClose = { @Sendable [weak self] in
            self?.lock.lock()
            self?.closed = true
            self?.lock.unlock()
        }
    }

    /// Sends `initialize` under `name` and awaits its reply. Throws when the host closes the
    /// connection instead of answering — the shape a refused fifth connection sees.
    @discardableResult
    func initialize(name: String) async throws -> [String: Any] {
        let id = try send("initialize", params: [
            "protocolVersion": "2024-11-05",
            "capabilities": [:],
            "clientInfo": ["name": name, "version": "1"],
        ])
        return try await awaitResponse(id: id)
    }

    /// Sends `initialize` without waiting for the reply — for the connection a refused handshake
    /// closes, where the answer is an EOF, not a line.
    func handshake(name: String) throws {
        _ = try send("initialize", params: [
            "protocolVersion": "2024-11-05",
            "capabilities": [:],
            "clientInfo": ["name": name, "version": "1"],
        ])
    }

    /// One `tools/call` with no arguments, awaited.
    @discardableResult
    func call(_ tool: String) async throws -> [String: Any] {
        let id = try send("tools/call", params: ["name": tool, "arguments": [:]])
        return try await awaitResponse(id: id)
    }

    @discardableResult
    private func send(_ method: String, params: [String: Any]) throws -> Int {
        lock.lock()
        nextID += 1
        let id = nextID
        lock.unlock()
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: object)
        channel.send(String(decoding: data, as: UTF8.self))
        return id
    }

    private func awaitResponse(id: Int) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            // The locked reads live in the synchronous accessors: `NSLock` is unavailable in an
            // async context, and copying the array out is the whole synchronisation needed here.
            if let response = receivedResponses().first(where: { ($0["id"] as? Int) == id }) {
                return response
            }
            if isClosed { throw NSError(domain: "RawCLIClient", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "the browser closed the connection"]) }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "RawCLIClient", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "no response before the deadline"])
    }

    /// Every response that arrived. Empty for a connection the host closed at the handshake.
    func receivedResponses() -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return responses
    }

    var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    /// Waits for the host to close the connection — the observable half of a refusal at
    /// `initialize`, where no reply ever arrives.
    func awaitClosed() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if isClosed { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "RawCLIClient", code: 3,
            userInfo: [NSLocalizedDescriptionKey: "the browser did not close the connection"])
    }

    func close() { channel.close() }
}

/// Pins live/stale status distinctions, safe reclaim and the CLI's socket lifecycle.
final class AgentStatusTests: XCTestCase {

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-status-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private let hostStart = Date(timeIntervalSince1970: 1_700_000_000)

    private func sampleStatus(
        socketPath: String = "/tmp/crab/agent.sock",
        client: AgentStatus.StdioClient? = nil,
        clients: [AgentStatus.StdioClient] = [],
        stdioReservedCapacity: Int = 0,
        reservedStdioClient: AgentStatus.StdioClient? = nil,
        hostPID: Int32 = getpid()
    ) -> AgentStatus {
        AgentStatus(
            host: .init(pid: hostPID, startedAt: hostStart),
            listener: .init(state: "listening", socketPath: socketPath, mode: "0600", inode: 42),
            stdioClient: client,
            stdioClients: clients,
            reservedStdioClient: reservedStdioClient,
            stdioReservedCapacity: stdioReservedCapacity,
            http: .init(listening: false, port: 0, sessions: []),
            cdp: .init(enabled: false, address: "", port: 0),
            build: .init(
                version: "1.0",
                number: "1",
                toolCount: ToolCatalog.all.count,
                toolDigest: AgentStatus.toolDigest(ToolCatalog.all.map(\.name))
            )
        )
    }

    /// A pid the kernel has already reaped, for the "registration whose process is gone" tests.
    private func deadPID() throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exit 0"]
        try process.run()
        process.waitUntilExit()
        let pid = process.processIdentifier
        for _ in 0..<100 where kill(pid, 0) == 0 {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return pid
    }

    private func sampleClient(
        connectedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> AgentStatus.StdioClient {
        AgentStatus.StdioClient(
            sessionID: "as_abc",
            name: "crab repl",
            peerPid: 86_659,
            peerExecutable: "/Users/ladmin/.local/bin/crab",
            peerStartedAt: Date(timeIntervalSince1970: 1_699_999_000),
            connectedAt: connectedAt,
            lastRequestAt: connectedAt.addingTimeInterval(60),
            capabilities: ["read:page", "read:sidebar"],
            readOnly: false
        )
    }

    /// The reserved slot's occupant: a one-shot `crab exec`, with the same peer facts a real one
    /// carries (a confirmed `crab` executable, so reclaim may consider it).
    private func oneShotClient(
        connectedAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> AgentStatus.StdioClient {
        var client = sampleClient(connectedAt: connectedAt)
        client.sessionID = "as_exec"
        client.name = "crab exec"
        return client
    }

    /// Four harness clients: every writer slot held, the state the reserved slot exists for.
    private func fourHarnessClients(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> [AgentStatus.StdioClient] {
        (0..<4).map { index in
            var client = sampleClient(connectedAt: now.addingTimeInterval(TimeInterval(-60 * (index + 1))))
            client.sessionID = "as_h\(index)"
            return client
        }
    }

    // MARK: The compact status answer

    private func report(
        health: AgentDoctorReport.Health,
        status: AgentStatus?,
        discovery: AgentSurfaceDiscovery?,
        repair: String = "none"
    ) -> AgentDoctorReport {
        AgentDoctorReport(
            health: health,
            discoveryPath: "/tmp/crab/agent-surface.json",
            statusPath: "/tmp/crab/agent-status.json",
            discovery: discovery,
            status: status,
            discoveryProblem: discovery == nil ? "no discovery file" : nil,
            statusProblem: nil,
            socketPath: discovery?.mcpSocketPath,
            socketExists: discovery != nil,
            socketMode: "0600",
            socketInode: 42,
            repair: repair
        )
    }

    func testStatusTextIsTheOneScreenAnswer() {
        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 56_457,
            mcpSocketPath: "/tmp/crab/agent.sock", pid: getpid(), startedAt: hostStart
        )
        let text = report(health: .healthy, status: sampleStatus(), discovery: discovery)
            .statusText(now: hostStart.addingTimeInterval(120))

        XCTAssertTrue(text.contains("crab status"))
        XCTAssertTrue(text.contains("health:    healthy"))
        XCTAssertTrue(text.contains("browser:   running, pid \(getpid())"))
        XCTAssertTrue(text.contains("socket:    /tmp/crab/agent.sock — mode 0600"))
        XCTAssertTrue(text.contains("clients:    none"))
        XCTAssertTrue(text.contains("cdp:       off"))
        XCTAssertFalse(text.contains("repair:"), "a healthy status does not need a repair line")
    }

    /// The stale-bundle signal: the app publishes the tool set it actually serves. A `crab` built
    /// from a different catalogue can say the app is older instead of letting an agent hit `Unknown
    /// tool` (`FIELD-NOTES-9.md` §1).
    func testBuildWarningIsSilentWhenTheToolSetsAgree() {
        let report = report(health: .healthy, status: sampleStatus(), discovery: nil)
        XCTAssertNil(report.buildWarning)
        XCTAssertFalse(report.statusText().contains("warning:"))
    }

    func testBuildWarningNamesAStaleBundle() {
        var status = sampleStatus()
        status.build = .init(
            version: "0.9", number: "7",
            toolCount: ToolCatalog.all.count - 1, toolDigest: "deadbeef",
            bundlePath: "/Users/person/dist/CrabScape-W1.app"
        )
        let report = report(health: .healthy, status: status, discovery: nil)
        let warning = report.buildWarning ?? ""
        XCTAssertTrue(warning.contains("older than the CLI"), warning)
        XCTAssertTrue(warning.contains("/Users/person/dist/CrabScape-W1.app"),
                      "a stale warning must name which bundle is stale, or a person cannot switch builds")
        XCTAssertTrue(report.statusText().contains("warning:"))
        XCTAssertTrue(report.statusText().contains("bundle:    /Users/person/dist/CrabScape-W1.app"))
        XCTAssertTrue(report.jsonString().contains("build_warning"))
    }

    func testAnOlderRecordWithoutABuildSaysSo() {
        var status = sampleStatus()
        status.build = nil
        let report = report(health: .healthy, status: status, discovery: nil)
        XCTAssertTrue(report.buildWarning?.contains("does not publish its tool set") == true)
    }

    func testStatusTextNamesTheClientsAndTheCDPPort() {        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 56_457,
            mcpSocketPath: "/tmp/crab/agent.sock", pid: getpid(), startedAt: hostStart
        )
        var status = sampleStatus(client: sampleClient())
        status.cdp = .init(enabled: true, address: "127.0.0.1", port: 56_457)
        let text = report(health: .healthy, status: status, discovery: discovery)
            .statusText(now: hostStart.addingTimeInterval(120))

        XCTAssertTrue(text.contains("clients:    1/4"))
        XCTAssertTrue(text.contains("crab repl, pid 86659"))
        XCTAssertTrue(text.contains("cdp:       on 127.0.0.1:56457"))
        XCTAssertFalse(text.contains("repair:"))
    }

    /// A registration whose peer pid is gone is named stale in both verbs, so `4/4` no longer reads
    /// as four live agents (FIELD-NOTES-15 §3).
    func testDoctorAndStatusNameStaleClients() throws {
        let dead = try deadPID()
        var live = sampleClient()
        live.sessionID = "as_live"
        live.peerPid = getpid()
        var stale = sampleClient()
        stale.sessionID = "as_stale"
        stale.name = "crab exec"
        stale.peerPid = dead
        let status = sampleStatus(clients: [live, stale])
        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 0,
            mcpSocketPath: "/tmp/crab/agent.sock", pid: getpid(), startedAt: hostStart
        )
        let report = report(health: .healthy, status: status, discovery: discovery)
        let doctor = report.text(now: hostStart.addingTimeInterval(120))
        let statusText = report.statusText(now: hostStart.addingTimeInterval(120))
        for text in [doctor, statusText] {
            XCTAssertTrue(text.contains("clients:    2/4 (1 stale)"), text)
            XCTAssertTrue(text.contains("crab exec, pid \(dead)"), text)
            XCTAssertTrue(text.contains("stale: pid is gone"), text)
        }

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(report.jsonString().utf8)) as? [String: Any]
        )
        XCTAssertEqual(object["stale_clients"] as? Int, 1)
        let clients = try XCTUnwrap(object["clients"] as? [[String: Any]])
        XCTAssertEqual(clients.filter { $0["stale"] as? Bool == true }.count, 1)
    }

    func testPeerLivenessUsesTheKernel() throws {
        XCTAssertTrue(AgentStatus.peerIsAlive(getpid()))
        XCTAssertFalse(AgentStatus.peerIsAlive(try deadPID()))
        XCTAssertFalse(AgentStatus.peerIsAlive(0))
    }

    func testCapacityRefusalNamesStaleRegistrations() throws {
        var live = sampleClient()
        live.peerPid = getpid()
        var stale = sampleClient()
        stale.sessionID = "as_stale"
        stale.peerPid = try deadPID()
        var status = sampleStatus(clients: [live, stale])
        status.stdioCapacity = 2
        let message = try XCTUnwrap(
            status.capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock")
        )
        XCTAssertTrue(message.contains("1 stale"), message)
        XCTAssertTrue(message.contains("registration(s) name a process that is gone"), message)
    }

    /// "Socket up, browser down" is a real state, and both verbs must name it the same way.
    func testNoBrowserWithASocketSaysSocketUpBrowserDown() throws {
        let directory = temporaryDirectory()
        let discoveryURL = directory.appendingPathComponent(AgentSurfaceDiscovery.fileName)
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let socketPath = directory.appendingPathComponent("agent.sock")
        try Data("stale".utf8).write(to: socketPath)
        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 0,
            mcpSocketPath: socketPath.path, pid: try deadPID(), startedAt: hostStart
        )
        try discovery.save(to: discoveryURL)

        let report = AgentDoctorReport.inspect(discoveryURL: discoveryURL, statusURL: statusURL)
        XCTAssertEqual(report.health, .noBrowser)
        for text in [report.text(), report.statusText()] {
            XCTAssertTrue(
                text.contains("socket:    \(socketPath.path) — present, but no browser is serving it"),
                text
            )
            XCTAssertTrue(text.contains("Relaunch crab-browser"), text)
        }
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(report.jsonString().utf8)) as? [String: Any]
        )
        XCTAssertEqual(object["socket_up_browser_down"] as? Bool, true)
    }

    func testStatusTextNamesAReadOnlyObserverBesideTheWriter() {
        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 0,
            mcpSocketPath: "/tmp/crab/agent.sock",
            readOnlySocketPath: "/tmp/crab/agent.sock.read",
            pid: getpid(), startedAt: hostStart
        )
        var status = sampleStatus(client: sampleClient())
        status.readOnlyClients = [sampleClient()]
        status.readOnlyClient = status.readOnlyClients.first
        let text = report(health: .healthy, status: status, discovery: discovery)
            .statusText(now: hostStart.addingTimeInterval(120))

        XCTAssertTrue(text.contains("clients:    1/4"))
        XCTAssertTrue(text.contains("readers:    1/4"))
        XCTAssertTrue(text.contains("crab repl, pid 86659"))
    }

    func testStatusTextDistinguishesNoBrowserFromStale() {
        let missing = report(health: .noBrowser, status: nil, discovery: nil)
            .statusText(now: hostStart)
        XCTAssertTrue(missing.contains("browser:   not running — no discovery file"))

        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 0,
            mcpSocketPath: "/tmp/crab/agent.sock", pid: getpid(), startedAt: hostStart
        )
        let stale = report(
            health: .stale, status: nil, discovery: discovery,
            repair: "The browser is running but its status record is unavailable."
        ).statusText(now: hostStart)
        XCTAssertTrue(stale.contains("health:    stale"))
        XCTAssertTrue(stale.contains("repair:"))
    }

    // MARK: Round trip and permissions

    func testStatusRoundTripsWithAndWithoutAClient() throws {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent(AgentStatus.fileName)

        let empty = sampleStatus()
        try empty.save(to: url)
        XCTAssertEqual(AgentStatus.loadResult(from: url), .available(empty))

        let held = sampleStatus(client: sampleClient())
        try held.save(to: url)
        let loaded = try XCTUnwrap(AgentStatus.loadResult(from: url).status)
        XCTAssertEqual(loaded, held, "a reader must get back exactly what the host published")
        XCTAssertEqual(loaded.schemaVersion, AgentStatus.schemaVersion)
    }

    /// The record names a client's pid and executable. A group- or world-readable sidecar would leak
    /// that to every process the person runs, so the file is owner-only.
    func testStatusFileIsOwnerOnly() throws {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent(AgentStatus.fileName)
        try sampleStatus().save(to: url)

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(permissions, 0o600)
    }

    /// A missing file is an older build; a corrupt file is a bug. Neither is "no client", and the
    /// reader must be able to say which one it saw.
    func testMissingAndUnreadableAreDistinct() throws {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent(AgentStatus.fileName)
        XCTAssertEqual(AgentStatus.loadResult(from: url), .missing)

        try Data("{ not json".utf8).write(to: url)
        XCTAssertEqual(AgentStatus.loadResult(from: url), .unreadable)
        XCTAssertTrue(AgentStatus.loadResult(from: url).problem?.hasPrefix("status_unreadable") == true)
    }

    /// An older record without the optional keys must still decode: a status file that fails to
    /// parse sends a reader looking for a browser that is actually running.
    func testAnOlderRecordWithoutOptionalKeysStillDecodes() throws {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent(AgentStatus.fileName)
        let json = """
            {
              "schema_version": 1,
              "host": { "pid": \(getpid()), "started_at": "2023-11-14T22:13:20Z" },
              "listener": { "state": "listening", "socket_path": "/tmp/a.sock", "mode": "0600" }
            }
            """
        try Data(json.utf8).write(to: url)
        let loaded = try XCTUnwrap(AgentStatus.load(from: url))
        XCTAssertNil(loaded.stdioClient)
        XCTAssertTrue(loaded.stdioClients.isEmpty)
        XCTAssertFalse(loaded.http.listening)
        XCTAssertFalse(loaded.cdp.enabled)
    }

    /// Multiple clients round-trip, and a legacy record with only the singular key projects into the
    /// array so a newer reader sees the same client an older writer meant.
    func testMultipleClientsRoundTripAndLegacySingularStillDecodes() throws {
        let directory = temporaryDirectory()
        let url = directory.appendingPathComponent(AgentStatus.fileName)
        var second = sampleClient()
        second.sessionID = "as_def"
        second.name = "Claude Desktop"
        second.peerPid = 99_001
        try sampleStatus(clients: [sampleClient(), second]).save(to: url)
        let loaded = try XCTUnwrap(AgentStatus.load(from: url))
        XCTAssertEqual(loaded.stdioClients.map(\.name), ["crab repl", "Claude Desktop"])
        XCTAssertEqual(loaded.stdioClient?.name, "crab repl")
        XCTAssertEqual(loaded.stdioCapacity, 4)

        // The reserved one-shot client round-trips beside the harness list, and the slot's
        // existence round-trips with it — a reader must be able to tell "the slot is free" apart
        // from "this build has no slot".
        try sampleStatus(
            clients: fourHarnessClients(),
            stdioReservedCapacity: 1,
            reservedStdioClient: oneShotClient()
        ).save(to: url)
        let withReserved = try XCTUnwrap(AgentStatus.load(from: url))
        XCTAssertEqual(withReserved.stdioClients.count, 4, "the reserved client is not one of the four")
        XCTAssertEqual(withReserved.reservedStdioClient?.name, "crab exec")
        XCTAssertEqual(withReserved.reservedStdioClient?.sessionID, "as_exec")
        XCTAssertEqual(withReserved.stdioReservedCapacity, 1)
        XCTAssertTrue(withReserved.isAtStdioCapacity, "four harness slots and the reserved slot taken is truly full")

        let legacy = """
            {
              "schema_version": 1,
              "host": { "pid": \(getpid()), "started_at": "2023-11-14T22:13:20Z" },
              "listener": { "state": "listening", "socket_path": "/tmp/a.sock", "mode": "0600" },
              "stdio_client": {
                "session_id": "as_abc", "name": "crab repl", "transport": "stdio",
                "peer_pid": 86659, "connected_at": "2023-11-14T22:13:20Z",
                "capabilities": [], "read_only": false
              }
            }
            """
        try Data(legacy.utf8).write(to: url)
        let old = try XCTUnwrap(AgentStatus.load(from: url))
        XCTAssertEqual(old.stdioClients.map(\.sessionID), ["as_abc"])
        XCTAssertEqual(old.stdioClient?.sessionID, "as_abc")
        XCTAssertNil(old.reservedStdioClient, "an older record has no reserved client")
        XCTAssertEqual(old.stdioReservedCapacity, 0, "an older record's build has no reserved slot")
        XCTAssertTrue(old.isAtStdioCapacity == false, "one client in a four-slot record is not full")
    }

    // MARK: Display rules

    func testClientNamesAreSanitisedBeforeTheyAreStored() {
        XCTAssertEqual(AgentStatus.displayName("crab\nrepl\u{0}"), "crab repl")
        XCTAssertEqual(AgentStatus.displayName("  crab   repl  "), "crab repl")
        let long = String(repeating: "x", count: 120)
        let sanitised = AgentStatus.displayName(long)
        XCTAssertEqual(sanitised.count, 81, "80 characters plus the ellipsis")
        XCTAssertTrue(sanitised.hasSuffix("…"))
    }

    func testAgeDescriptionIsHuman() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(AgentStatus.ageDescription(from: now, to: now), "just now")
        XCTAssertEqual(
            AgentStatus.ageDescription(from: now.addingTimeInterval(-18 * 3600 - 22 * 60), to: now),
            "18h 22m ago"
        )
        XCTAssertEqual(AgentStatus.ageDescription(from: now.addingTimeInterval(-90), to: now), "1m ago")
    }

    // MARK: Capacity refusal

    func testCapacityRefusalNamesEveryClientAndTheRepair() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var second = sampleClient()
        second.sessionID = "as_def"
        second.name = "Claude Desktop"
        second.peerPid = 99_001
        let status = sampleStatus(
            clients: [
                sampleClient(connectedAt: now.addingTimeInterval(-18 * 3600 - 22 * 60)),
                second,
            ]
        )
        var atCapacity = status
        atCapacity.stdioCapacity = 2
        let message = try XCTUnwrap(
            atCapacity.capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock", now: now)
        )
        XCTAssertTrue(message.contains("serves 2 agents (capacity 2)"), message)
        XCTAssertTrue(message.contains("crab repl"), message)
        XCTAssertTrue(message.contains("Claude Desktop"), message)
        XCTAssertTrue(message.contains("18h 22m ago"), message)
        XCTAssertTrue(message.contains("crab doctor --reclaim --all"), message)
        XCTAssertTrue(message.contains("/tmp/crab/agent.sock"), message)
    }

    func testCapacityRefusalIsSilentWithRoom() {
        XCTAssertNil(sampleStatus().capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock"))
        XCTAssertNil(
            sampleStatus(client: sampleClient()).capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock"),
            "one client in a four-slot socket is not a refusal"
        )
    }

    /// A snapshot from a previous launch must not accuse a process that is not holding this socket.
    func testCapacityRefusalRefusesAStaleSnapshot() {
        var status = sampleStatus(client: sampleClient(), hostPID: 111)
        status.stdioCapacity = 1
        XCTAssertNil(
            status.capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock", expectedHostPID: 222)
        )
    }

    // MARK: The reserved one-shot slot (DEC-28)

    /// The whole point of the reserved slot: "4/4" has two meanings, and every reader of the
    /// record must be able to tell them apart. Four harness clients with the reserved slot free is
    /// **not** at capacity — a one-shot CLI call still fits, `doctor` must not say contended, and
    /// no client may print "close one or reclaim" for a call that would work. With the reserved
    /// slot taken too, the socket is truly full and the refusal says so. A record from a build
    /// without the slot keeps the old meaning, because "still fits" must never be claimed about a
    /// host that has nothing to fit into.
    func testCapacityStatesDistinguishTrulyFullFromOneShotStillFits() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let harness = fourHarnessClients(now: now)

        // A build with no reserved slot: four full is full, exactly as before.
        let legacy = sampleStatus(clients: harness)
        XCTAssertTrue(legacy.isAtStdioCapacity, "an older build's four slots are the whole socket")
        XCTAssertFalse(legacy.oneShotCLIStillFits)
        XCTAssertNotNil(legacy.capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock", now: now))

        // This build: the harness slots are full and the reserved slot is free. Not at capacity.
        var stillFits = sampleStatus(clients: harness, stdioReservedCapacity: 1)
        XCTAssertFalse(stillFits.isAtStdioCapacity, "a one-shot CLI call still fits")
        XCTAssertTrue(stillFits.oneShotCLIStillFits)
        XCTAssertNil(
            stillFits.capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock", now: now),
            "no 'close one or reclaim' instruction for a call that would work"
        )

        // Truly full: the reserved slot is taken too.
        stillFits.reservedStdioClient = oneShotClient(connectedAt: now.addingTimeInterval(-30))
        XCTAssertTrue(stillFits.isAtStdioCapacity, "harness slots and the reserved slot, all taken")
        XCTAssertFalse(stillFits.oneShotCLIStillFits)
        let message = try XCTUnwrap(
            stillFits.capacityRefusalMessage(socketPath: "/tmp/crab/agent.sock", now: now)
        )
        XCTAssertTrue(message.contains("serves 4 agents (capacity 4)"), message)
        XCTAssertTrue(message.contains("reserved one-shot slot is taken"), message)
        XCTAssertTrue(message.contains("Truly full"), message)
        XCTAssertTrue(message.contains("crab exec"), message)
        XCTAssertTrue(message.contains("crab repl"), message)
        XCTAssertTrue(message.contains("crab doctor --reclaim --all"), message)

        // Below the harness cap none of this applies: a one-shot takes a normal slot, and saying
        // "still fits" about three free slots would be noise.
        let roomy = sampleStatus(clients: Array(harness.prefix(3)), stdioReservedCapacity: 1)
        XCTAssertFalse(roomy.isAtStdioCapacity)
        XCTAssertFalse(roomy.oneShotCLIStillFits, "the note belongs to 4/4, where it changes a decision")
    }

    // MARK: Reclaim

    func testReclaimAcceptsAConfirmedCrabClient() throws {
        let status = sampleStatus(client: sampleClient())
        let target = try XCTUnwrap(status.reclaimTarget(callerPID: 1))
        XCTAssertTrue(target.isReclaimable)
        XCTAssertEqual(target.pid, 86_659)
        XCTAssertEqual(target.name, "crab repl")
    }

    func testReclaimTargetsEveryWriter() {
        var second = sampleClient()
        second.sessionID = "as_def"
        second.name = "Claude Desktop"
        second.peerPid = 99_001
        let status = sampleStatus(clients: [sampleClient(), second])
        let targets = status.reclaimTargets(callerPID: 1)
        XCTAssertEqual(targets.map(\.pid), [86_659, 99_001])
        XCTAssertEqual(targets.map(\.name), ["crab repl", "Claude Desktop"])
    }

    /// The reserved one-shot client is a real holder and must be reclaimable like any other:
    /// FIELD-NOTES-13 §4 cleared wedged one-shot entries with `crab doctor --reclaim --all --yes`,
    /// and a reservation that could not be reclaimed could wedge the same way.
    func testReclaimTargetsIncludeTheReservedOneShotClient() {
        let status = sampleStatus(
            clients: fourHarnessClients(),
            stdioReservedCapacity: 1,
            reservedStdioClient: oneShotClient()
        )
        let targets = status.reclaimTargets(callerPID: 1)
        XCTAssertEqual(targets.count, 5, "four harness clients plus the reserved one-shot")
        XCTAssertEqual(targets.last?.name, "crab exec", "the reserved client is named, not silently dropped")
        XCTAssertEqual(targets.last?.pid, 86_659)
        XCTAssertTrue(targets.last?.isReclaimable == true, "a confirmed crab executable is reclaimable")
    }

    func testReclaimRefusesAnUnconfirmedExecutable() {
        var client = sampleClient()
        client.peerExecutable = "/bin/zsh"
        let status = sampleStatus(client: client)
        let target = status.reclaimTarget(callerPID: 1)
        XCTAssertEqual(target?.isReclaimable, false)
        XCTAssertTrue(target?.refusal?.contains("not a confirmed crab client") == true)
    }

    func testReclaimRefusesTheBrowserAndTheCaller() {
        let status = sampleStatus(client: sampleClient(), hostPID: 86_659)
        XCTAssertEqual(status.reclaimTarget(callerPID: 1)?.isReclaimable, false)
        XCTAssertEqual(status.reclaimTarget(callerPID: 86_659)?.isReclaimable, false)
    }

    /// The peer identity is the kernel's answer, not a client-supplied name. A socketpair is enough
    /// to prove the read works without trusting anything on the wire.
    func testPeerIdentityIsKernelReported() throws {
        var pair = [Int32](repeating: 0, count: 2)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer {
            Darwin.close(pair[0])
            Darwin.close(pair[1])
        }
        let peer = try XCTUnwrap(PeerIdentity.read(fd: pair[0]))
        XCTAssertEqual(peer.pid, getpid())
        XCTAssertNotNil(peer.executable)
        XCTAssertFalse(peer.executable?.isEmpty ?? true)
        XCTAssertNotNil(peer.startedAt, "the kernel reports when the peer started")
    }

    // MARK: Doctor

    private func writeFixture(
        directory: URL,
        discovery: AgentSurfaceDiscovery,
        status: AgentStatus?
    ) throws -> (discoveryURL: URL, statusURL: URL) {
        let discoveryURL = directory.appendingPathComponent(AgentSurfaceDiscovery.fileName)
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        try discovery.save(to: discoveryURL)
        if let status { try status.save(to: statusURL) }
        // Doctor only checks that the socket path exists; a regular file is enough to model that.
        // Created owner-only so the report's mode assertion is about the file, not the umask.
        _ = FileManager.default.createFile(
            atPath: discovery.mcpSocketPath,
            contents: Data(),
            attributes: [.posixPermissions: 0o600]
        )
        return (discoveryURL, statusURL)
    }

    private func fixtureDiscovery(socketPath: String) -> AgentSurfaceDiscovery {
        AgentSurfaceDiscovery(
            cdpAddress: "",
            cdpPort: 0,
            mcpSocketPath: socketPath,
            pid: getpid(),
            startedAt: hostStart
        )
    }

    func testDoctorReportsHealthyWhenDiscoveryAndStatusAgree() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(
            directory: directory,
            discovery: discovery,
            status: sampleStatus(socketPath: socketPath)
        )

        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .healthy)
        XCTAssertEqual(report.exitCode, 0)
        XCTAssertTrue(report.text().contains("clients:    none"))
        XCTAssertTrue(report.text().contains("repair:    none"))
    }

    func testDoctorIsHealthyWithClientsBelowCapacity() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(
            directory: directory,
            discovery: discovery,
            status: sampleStatus(socketPath: socketPath, client: sampleClient())
        )

        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .healthy)
        XCTAssertEqual(report.exitCode, 0)
        let text = report.text()
        XCTAssertTrue(text.contains("clients:    1/4"), text)
        XCTAssertTrue(text.contains("crab repl"), text)
        XCTAssertTrue(text.contains("pid 86659"), text)
    }

    func testDoctorReportsContendedAtCapacity() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        var status = sampleStatus(socketPath: socketPath, client: sampleClient())
        status.stdioCapacity = 1
        let urls = try writeFixture(directory: directory, discovery: discovery, status: status)

        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .contended)
        XCTAssertEqual(report.exitCode, 2)
        let text = report.text()
        XCTAssertTrue(text.contains("crab repl"), text)
        XCTAssertTrue(text.contains("already serves 1 agents"), text)
        XCTAssertTrue(text.contains("--reclaim --all"), text)
    }

    /// The honest rendering of 4/4: with the reserved slot free, `doctor` is healthy — saying
    /// `contended` here is exactly how `crab status` came to report contention while `crab exec`
    /// succeeded. The count stays `4/4` and the note says a one-shot call may still connect.
    func testDoctorAtFourHarnessClientsWithAFreeReservedSlotIsHealthy() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(
            directory: directory,
            discovery: discovery,
            status: sampleStatus(
                socketPath: socketPath, clients: fourHarnessClients(), stdioReservedCapacity: 1
            )
        )

        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .healthy, "a one-shot CLI call still fits")
        XCTAssertEqual(report.exitCode, 0)
        let text = report.text()
        XCTAssertTrue(text.contains("clients:    4/4"), text)
        XCTAssertTrue(text.contains("may still connect"), text)
        XCTAssertTrue(text.contains("reserved:  free"), text)
        XCTAssertFalse(text.contains("contended"), text)
        let statusText = report.statusText()
        XCTAssertTrue(statusText.contains("clients:    4/4"), statusText)
        XCTAssertTrue(statusText.contains("may still connect"), statusText)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(report.jsonString().utf8)) as? [String: Any]
        )
        XCTAssertEqual(object["one_shot_cli_still_fits"] as? Bool, true)
        XCTAssertNil(object["reserved_client"], "the slot is free")
    }

    /// `crab status` names the reserved slot — its own line beside `clients: 4/4`, so the
    /// denominator keeps its meaning — and `doctor` calls the truly-full state what it is.
    func testDoctorNamesTheReservedSlotWhenTrulyFull() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(
            directory: directory,
            discovery: discovery,
            status: sampleStatus(
                socketPath: socketPath, clients: fourHarnessClients(),
                stdioReservedCapacity: 1, reservedStdioClient: oneShotClient()
            )
        )

        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .contended, "harness slots and the reserved slot, all taken")
        XCTAssertEqual(report.exitCode, 2)
        let text = report.text()
        XCTAssertTrue(text.contains("clients:    4/4"), text)
        XCTAssertTrue(text.contains("reserved:  crab exec"), text)
        XCTAssertTrue(text.contains("the one-shot CLI slot"), text)
        XCTAssertTrue(report.repair.contains("reserved one-shot slot is taken"), report.repair)
        let statusText = report.statusText()
        XCTAssertTrue(statusText.contains("reserved:  crab exec"), statusText)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(report.jsonString().utf8)) as? [String: Any]
        )
        let clients = try XCTUnwrap(object["clients"] as? [[String: Any]])
        XCTAssertEqual(clients.count, 4, "the reserved client is not one of the four harness slots")
        let reserved = try XCTUnwrap(object["reserved_client"] as? [String: Any])
        XCTAssertEqual(reserved["name"] as? String, "crab exec")
        XCTAssertEqual(reserved["reserved"] as? Bool, true, "the JSON carries the reserved marker")
        XCTAssertNil(object["one_shot_cli_still_fits"])
    }

    func testDoctorReportsNoBrowserWhenDiscoveryIsMissing() {
        let directory = temporaryDirectory()
        let report = AgentDoctorReport.inspect(
            discoveryURL: directory.appendingPathComponent(AgentSurfaceDiscovery.fileName),
            statusURL: directory.appendingPathComponent(AgentStatus.fileName)
        )
        XCTAssertEqual(report.health, .noBrowser)
        XCTAssertEqual(report.exitCode, 1)
        XCTAssertTrue(report.text().contains("Start crab-browser"))
    }

    /// A live browser with no status file is an older build, not a healthy browser and not a crash.
    func testDoctorReportsStaleWhenTheStatusFileIsMissing() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(directory: directory, discovery: discovery, status: nil)

        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .stale)
        XCTAssertEqual(report.exitCode, 3)
        XCTAssertTrue(report.statusProblem?.hasPrefix("status_unavailable") == true)
        XCTAssertTrue(report.text().contains("status_unavailable"))
    }

    func testDoctorReportsStaleWhenTheStatusBelongsToAnotherLaunch() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(
            directory: directory,
            discovery: discovery,
            status: sampleStatus(socketPath: socketPath, hostPID: 999_999)
        )
        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        XCTAssertEqual(report.health, .stale)
        XCTAssertTrue(report.statusProblem?.contains("another launch") == true)
    }

    func testDoctorJSONCarriesTheSameFacts() throws {
        let directory = temporaryDirectory()
        let socketPath = directory.appendingPathComponent("agent.sock").path
        let discovery = fixtureDiscovery(socketPath: socketPath)
        let urls = try writeFixture(
            directory: directory,
            discovery: discovery,
            status: sampleStatus(socketPath: socketPath, client: sampleClient())
        )
        let report = AgentDoctorReport.inspect(
            discoveryURL: urls.discoveryURL, statusURL: urls.statusURL
        )
        let data = Data(report.jsonString().utf8)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(object["health"] as? String, "healthy")
        XCTAssertEqual(object["exit_code"] as? Int, 0)
        let clients = try XCTUnwrap(object["clients"] as? [[String: Any]])
        XCTAssertEqual(clients.first?["pid"] as? Int, 86_659)
        XCTAssertEqual(
            (object["client"] as? [String: Any])?["pid"] as? Int, 86_659,
            "the singular key remains the v1 projection of the first client"
        )
        XCTAssertEqual((object["socket"] as? [String: Any])?["mode"] as? String, "0600")
    }

    // MARK: The host actually publishes it

    private func makeState(directory: URL) -> AgentSurfaceState {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        return AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")),
            activeWindowID: workspace.windows[0].id
        )
    }

    /// The unit tests above prove the record's shape. This one proves the host writes it: a real
    /// listener, a real connection, and a status file that names the peer the kernel reported.
    func testTheHostPublishesAHolderAndClearsItOnDisconnect() async throws {
        let directory = temporaryDirectory()
        // `sockaddr_un.sun_path` is 104 bytes on Darwin; a UUID-named directory under the system
        // temporary directory can exceed that, so the socket gets a short path of its own.
        let socketPath = "/tmp/crab-status-\(UUID().uuidString.prefix(8)).sock"
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(
            configuration: .init(
                supportDirectory: directory,
                socketPath: socketPath,
                waitForCDPPort: false
            ),
            stateProvider: { state }
        )
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }

        let queue = DispatchQueue(label: "crab.test.status-client")
        let client = try UnixSocketListener.connect(path: socketPath, queue: queue)
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"crab repl"}}}"#)

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        var holder: AgentStatus.StdioClient?
        while clock.now < deadline {
            if case .available(let status) = AgentStatus.loadResult(from: statusURL),
               let client = status.stdioClient, client.name == "crab repl" {
                holder = client
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let published = try XCTUnwrap(holder, "the host must publish the connected client")
        XCTAssertEqual(published.peerPid, getpid(), "the peer pid is kernel-reported")
        XCTAssertNotNil(published.peerExecutable)
        XCTAssertEqual(published.transport, "stdio")
        XCTAssertTrue(published.capabilities.contains("read:page"))
        XCTAssertEqual(published.protocolVersion, "2025-11-25",
                       "the negotiated revision is observable on the live session, not only in the initialize reply")

        client.close()
        let clearDeadline = clock.now.advanced(by: .seconds(5))
        var cleared = false
        while clock.now < clearDeadline {
            if case .available(let status) = AgentStatus.loadResult(from: statusURL),
               status.stdioClient == nil {
                cleared = true
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(cleared, "a disconnect must remove the holder from the status record")
    }

    /// Two clients coexist in the status record, and losing one leaves the other. This is the host
    /// half of "multiple agents at the same time"; the CLI test below drives the transport half.
    func testTheHostPublishesTwoClientsAndKeepsOneAfterTheOtherLeaves() async throws {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-multi-\(UUID().uuidString.prefix(8)).sock"
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(
            configuration: .init(
                supportDirectory: directory,
                socketPath: socketPath,
                waitForCDPPort: false
            ),
            stateProvider: { state }
        )
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }

        func connect(_ name: String) throws -> UnixSocketChannel {
            let channel = try UnixSocketListener.connect(
                path: socketPath, queue: DispatchQueue(label: "crab.test.multi-\(name)")
            )
            channel.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"\#(name)"}}}"#)
            return channel
        }
        let first = try connect("crab repl")
        let second = try connect("Claude Desktop")
        defer { first.close(); second.close() }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        var names: Set<String> = []
        var firstID: String?
        while clock.now < deadline {
            if let status = AgentStatus.load(from: statusURL), status.stdioClients.count == 2 {
                names = Set(status.stdioClients.compactMap(\.name))
                firstID = status.stdioClients.first(where: { $0.name == "crab repl" })?.sessionID
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(names, ["crab repl", "Claude Desktop"])

        // The explicit per-agent control: end one by its session id, not the other.
        let sessionID = try XCTUnwrap(firstID)
        XCTAssertTrue(host.disconnectAgentClient(sessionID: sessionID))
        XCTAssertFalse(host.disconnectAgentClient(sessionID: sessionID), "an unknown/already-ended id is false")

        let clearDeadline = clock.now.advanced(by: .seconds(5))
        var survived: Set<String> = []
        while clock.now < clearDeadline {
            if let status = AgentStatus.load(from: statusURL), status.stdioClients.count == 1 {
                survived = Set(status.stdioClients.compactMap(\.name))
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(survived, ["Claude Desktop"], "one client leaving must not evict the other")
    }

    /// Starts a host with every writer connection slot held — four idle harness clients **and a
    /// confirmed reserved one-shot**, so the socket is truly full — then runs a real `crab-mcp`
    /// bridge against it. The bridge is the sixth connection, so it is refused at `accept`: the
    /// close its startup diagnostic exists for. With `staleLaunch`, the bridge's support directory
    /// holds a status record from another launch, so the refusal must fall back to the generic
    /// message rather than naming live clients.
    private func bridgeAtTrulyFull(staleLaunch: Bool = false) async throws
        -> (code: Int32, error: String, output: Data) {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-bridge-\(UUID().uuidString.prefix(8)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: socketPath, waitForCDPPort: false), stateProvider: { state })
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }
        var holders: [UnixSocketChannel] = []
        defer { holders.forEach { $0.close() } }
        for index in 0..<AgentSurfaceHost.maximumStdioClients {
            let holder = try UnixSocketListener.connect(path: socketPath,
                queue: DispatchQueue(label: "crab.test.bridge-holder-\(index)"))
            holder.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)
            holders.append(holder)
        }
        // The reserved one-shot, confirmed and held open: `crab exec`'s lifecycle with the exit
        // removed, so the truly-full state lasts exactly as long as the test needs it.
        let reserved = try UnixSocketListener.connect(path: socketPath,
            queue: DispatchQueue(label: "crab.test.bridge-reserved"))
        defer { reserved.close() }
        reserved.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab exec"}}}"#)
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let registered = ContinuousClock.now + .seconds(5)
        while true {
            let status = AgentStatus.load(from: statusURL)
            if status?.stdioClients.count == AgentSurfaceHost.maximumStdioClients,
               status?.reservedStdioClient?.name == "crab exec" { break }
            guard ContinuousClock.now < registered else {
                XCTFail("the holders and the reserved one-shot never registered")
                throw NSError(domain: "MCPBridgeTest", code: 2)
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        var bridgeDirectory = directory
        if staleLaunch {
            bridgeDirectory = directory.appendingPathComponent("stale-reader")
            let discovery = try XCTUnwrap(AgentSurfaceDiscovery.load(from:
                directory.appendingPathComponent(AgentSurfaceDiscovery.fileName)))
            try discovery.save(to: bridgeDirectory.appendingPathComponent(AgentSurfaceDiscovery.fileName))
            var status = try XCTUnwrap(AgentStatus.load(from: statusURL))
            status.host.startedAt = status.host.startedAt.addingTimeInterval(-60)
            try status.save(to: bridgeDirectory.appendingPathComponent(AgentStatus.fileName))
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/crab-mcp")
        var environment = ProcessInfo.processInfo.environment
        environment["CRAB_SUPPORT_DIR"] = bridgeDirectory.path
        process.environment = environment
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        // The host refuses at accept, before an initialize request is needed: harness slots and
        // the reserved slot are all taken, so there is nothing left to provisionally accept.
        let exitDeadline = ContinuousClock.now + .seconds(5)
        while process.isRunning, ContinuousClock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !process.isRunning else {
            XCTFail("The capacity-refused bridge did not exit")
            throw NSError(domain: "MCPBridgeTest", code: 1)
        }
        return (process.terminationStatus,
            String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            output.fileHandleForReading.readDataToEndOfFile())
    }

    func testMCPBridgeIsRefusedWhenTrulyFullAndNamesEveryClient() async throws {
        let result = try await bridgeAtTrulyFull()
        XCTAssertEqual(result.code, 2, result.error)
        XCTAssertTrue(
            result.error.contains("already serves \(AgentSurfaceHost.maximumStdioClients) agents "
                + "(capacity \(AgentSurfaceHost.maximumStdioClients))"),
            result.error
        )
        XCTAssertTrue(result.error.contains("reserved one-shot slot is taken"), result.error)
        XCTAssertTrue(result.error.contains("Truly full"), result.error)
        XCTAssertTrue(result.error.contains("crab repl"), result.error)
        XCTAssertTrue(result.error.contains("crab exec"), result.error)
        XCTAssertTrue(result.output.isEmpty, "Diagnostics must not pollute the protocol stream")
    }

    func testMCPBridgeWhenTrulyFullDoesNotNameAStaleHolder() async throws {
        let result = try await bridgeAtTrulyFull(staleLaunch: true)
        XCTAssertEqual(result.code, 0, result.error)
        XCTAssertTrue(result.error.contains("the browser closed the connection"), result.error)
        XCTAssertFalse(result.error.contains("crab repl"), result.error)
        XCTAssertTrue(result.output.isEmpty)
    }

    // MARK: A second agent works alongside the first

    /// The headline behaviour: a `crab` CLI call is accepted while another client holds a slot.
    func testCLIExecWorksAlongsideAHolder() async throws {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-alongside-\(UUID().uuidString.prefix(8)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: socketPath, waitForCDPPort: false), stateProvider: { state })
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }
        let holder = try UnixSocketListener.connect(path: socketPath,
            queue: DispatchQueue(label: "crab.test.alongside-holder"))
        defer { holder.close() }
        holder.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let deadline = ContinuousClock.now + .seconds(5)
        while AgentStatus.load(from: statusURL)?.stdioClients.count != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/crab")
        process.arguments = ["exec", "list_tabs"]
        var environment = ProcessInfo.processInfo.environment
        environment["CRAB_SUPPORT_DIR"] = directory.path
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let exitDeadline = ContinuousClock.now + .seconds(5)
        while process.isRunning, ContinuousClock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, stderr)
        XCTAssertTrue(stdout.contains("\"count\""), stdout)
    }

    // MARK: The reserved one-shot slot, end to end (DEC-28 / WS-U1)

    /// A scratch host with `holderCount` idle harness clients ("crab repl") attached and
    /// initialized — the `bridgeAtTrulyFull` holder idiom, parameterised for the reserved-slot
    /// tests. The caller owns teardown.
    private func hostWithIdleHolders(_ holderCount: Int) async throws
        -> (host: AgentSurfaceHost, socketPath: String, directory: URL, statusURL: URL, holders: [UnixSocketChannel]) {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-reserved-\(UUID().uuidString.prefix(8)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: socketPath, waitForCDPPort: false), stateProvider: { state })
        host.start()
        var holders: [UnixSocketChannel] = []
        for index in 0..<holderCount {
            let holder = try UnixSocketListener.connect(path: socketPath,
                queue: DispatchQueue(label: "crab.test.reserved-holder-\(index)"))
            holder.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)
            holders.append(holder)
        }
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let deadline = ContinuousClock.now + .seconds(5)
        while AgentStatus.load(from: statusURL)?.stdioClients.count != holderCount,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(AgentStatus.load(from: statusURL)?.stdioClients.count, holderCount,
                       "every idle holder must be registered before the test proper begins")
        return (host, socketPath, directory, statusURL, holders)
    }

    /// The E1 contract, exactly: with four idle harness clients connected, a real `crab exec`
    /// succeeds **without `--reclaim`** — and when it exits, the reserved slot is released rather
    /// than left as the ghost entry FIELD-NOTES-13 §4 recorded.
    func testCLIExecSucceedsWithFourIdleHoldersWithoutReclaim() async throws {
        let harness = try await hostWithIdleHolders(AgentSurfaceHost.maximumStdioClients)
        defer {
            harness.holders.forEach { $0.close() }
            harness.host.stop()
            try? FileManager.default.removeItem(atPath: harness.socketPath)
            try? FileManager.default.removeItem(at: harness.directory)
        }

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/crab")
        process.arguments = ["exec", "list_tabs"]
        var environment = ProcessInfo.processInfo.environment
        environment["CRAB_SUPPORT_DIR"] = harness.directory.path
        process.environment = environment
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let exitDeadline = ContinuousClock.now + .seconds(10)
        while process.isRunning, ContinuousClock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, stderr)
        XCTAssertTrue(stdout.contains("\"count\""), stdout)

        // The release half: the exec's slot must not outlive the exec. Waiting for the process to
        // exit first is what makes this more than a trivial read of an unwritten file.
        let released = ContinuousClock.now + .seconds(5)
        while true {
            let status = AgentStatus.load(from: harness.statusURL)
            if status?.reservedStdioClient == nil, status?.stdioClients.count == AgentSurfaceHost.maximumStdioClients {
                break
            }
            guard ContinuousClock.now < released else {
                XCTFail("the one-shot exec left the reserved slot held after it exited")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// FIELD-NOTES-13 §4's regression: one-shot `crab exec` calls leaking their slot until
    /// `--reclaim` cleared them. Six full cycles — connect, `initialize` as `crab exec`, one real
    /// tool call, close — each waiting for the slot to be *published as taken* and then
    /// *published as free* again. The leak's signature is that a wedged slot makes cycle two
    /// unable to connect at all; the accounting and the sidecar republish are both asserted,
    /// because the field failure showed the host believing the slots were occupied.
    func testOneShotCLICyclesReleaseTheReservedSlotAndRepublish() async throws {
        let harness = try await hostWithIdleHolders(AgentSurfaceHost.maximumStdioClients)
        defer {
            harness.holders.forEach { $0.close() }
            harness.host.stop()
            try? FileManager.default.removeItem(atPath: harness.socketPath)
            try? FileManager.default.removeItem(at: harness.directory)
        }

        for cycle in 0..<6 {
            let client = try RawCLIClient(socketPath: harness.socketPath, label: "cycle-\(cycle)")
            try await client.initialize(name: "crab exec")

            // The accounting publishes the reservation as taken, under the one-shot's own name.
            let taken = ContinuousClock.now + .seconds(5)
            while true {
                let status = AgentStatus.load(from: harness.statusURL)
                if status?.reservedStdioClient?.name == "crab exec" {
                    if cycle == 0 {
                        // The reserved session holds exactly the acting grant — the reservation
                        // adds a slot, never a capability (the grant is minted per call).
                        let granted = try XCTUnwrap(status?.reservedStdioClient?.capabilities)
                        XCTAssertEqual(
                            Set(granted),
                            Set(SessionGrant.acting(profileID: EngineProfileID(rawValue: "pf_x"), transport: .stdio)
                                .capabilities.map(\.rawValue)),
                            "the reserved slot confers no capability beyond the standard acting grant"
                        )
                    }
                    break
                }
                guard ContinuousClock.now < taken else {
                    XCTFail("cycle \(cycle): the reserved slot was not published as taken — it may be wedged by a previous cycle")
                    client.close()
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }

            // A real tool call, completed before the socket closes — the field lifecycle.
            let response = try await client.call("list_tabs")
            XCTAssertFalse(response["error"] != nil, "cycle \(cycle): \(response)")

            client.close()
            // The accounting frees the slot and the sidecar says so: a forced republish, the
            // same discipline as the occupy, so `crab status` cannot lag behind reality.
            let freed = ContinuousClock.now + .seconds(5)
            while true {
                let status = AgentStatus.load(from: harness.statusURL)
                if status?.reservedStdioClient == nil { break }
                guard ContinuousClock.now < freed else {
                    XCTFail("cycle \(cycle): the one-shot's slot was not released and republished as free")
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(harness.host.liveAgentSessionCount, AgentSurfaceHost.maximumStdioClients,
                           "cycle \(cycle): the in-memory table must agree with the sidecar")
        }
    }

    /// A fifth connection naming itself a repl is closed at `initialize` — inside the handshake,
    /// before any tool call can be made — and closing it does not wedge the reservation: the next
    /// one-shot still fits.
    func testAFifthReplIsClosedAtInitializeBeforeAnyToolCall() async throws {
        let harness = try await hostWithIdleHolders(AgentSurfaceHost.maximumStdioClients)
        defer {
            harness.holders.forEach { $0.close() }
            harness.host.stop()
            try? FileManager.default.removeItem(atPath: harness.socketPath)
            try? FileManager.default.removeItem(at: harness.directory)
        }

        let repl = try RawCLIClient(socketPath: harness.socketPath, label: "fifth-repl")
        // Send the handshake and wait for the close: a refused fifth connection gets an EOF, not
        // an initialize answer it could act on.
        try repl.handshake(name: "crab repl")
        try await repl.awaitClosed()
        XCTAssertTrue(repl.receivedResponses().isEmpty,
                      "a refused fifth connection must not receive an initialize answer it could act on")

        let settled = ContinuousClock.now + .seconds(5)
        while true {
            let status = AgentStatus.load(from: harness.statusURL)
            if status?.reservedStdioClient == nil,
               status?.stdioClients.count == AgentSurfaceHost.maximumStdioClients { break }
            guard ContinuousClock.now < settled else {
                XCTFail("the refused repl was not cleared from the record")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // The reservation is no wedged by the refusal: the next one-shot is confirmed.
        let exec = try RawCLIClient(socketPath: harness.socketPath, label: "after-refusal")
        defer { exec.close() }
        try await exec.initialize(name: "crab exec")
        let confirmed = ContinuousClock.now + .seconds(5)
        while true {
            let status = AgentStatus.load(from: harness.statusURL)
            if status?.reservedStdioClient?.name == "crab exec" { break }
            guard ContinuousClock.now < confirmed else {
                XCTFail("the reserved slot did not recover after the refused repl")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The reservation is an **overflow state, not a latch**. A provisional fifth connection that
    /// has not named itself yet must be admitted if a harness slot frees before its `initialize`,
    /// rather than closed because of when it happened to connect.
    func testAProvisionalConnectionIsAdmittedWhenASlotFreesBeforeInitialize() async throws {
        let harness = try await hostWithIdleHolders(AgentSurfaceHost.maximumStdioClients)
        defer {
            harness.holders.forEach { $0.close() }
            harness.host.stop()
            try? FileManager.default.removeItem(atPath: harness.socketPath)
            try? FileManager.default.removeItem(at: harness.directory)
        }

        let provisional = try RawCLIClient(socketPath: harness.socketPath, label: "provisional")
        defer { provisional.close() }
        // Fifth writer: it holds the reservation and has not sent a name yet.
        let reserved = ContinuousClock.now + .seconds(5)
        while AgentStatus.load(from: harness.statusURL)?.reservedStdioClient == nil {
            guard ContinuousClock.now < reserved else {
                XCTFail("the fifth connection did not take the reserved slot")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // A holder leaves before the provisional connection names itself.
        harness.holders[0].close()
        let freed = ContinuousClock.now + .seconds(5)
        while AgentStatus.load(from: harness.statusURL)?.stdioClients.count
                != AgentSurfaceHost.maximumStdioClients - 1 {
            guard ContinuousClock.now < freed else {
                XCTFail("the harness slot did not free")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        // A non-one-shot name is admitted because there is room now. A refusal would be an EOF, so
        // an answer is the property under test — not how long it took.
        let reply = try await provisional.initialize(name: "crab harness")
        XCTAssertNil(reply["error"], "\(reply)")
        XCTAssertNotNil(reply["result"], "the provisional connection must receive an initialize answer")

        let admitted = ContinuousClock.now + .seconds(5)
        while AgentStatus.load(from: harness.statusURL)?.reservedStdioClient != nil {
            guard ContinuousClock.now < admitted else {
                XCTFail("the released reservation must not still be published")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testStatusDoesNotPresentADeadDiscoveryAsRunning() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("agent.sock").path
        var discovery = fixtureDiscovery(socketPath: socket)
        discovery.pid = Int32.max
        var status = sampleStatus(socketPath: socket, client: sampleClient(), hostPID: discovery.pid)
        status.cdp = .init(enabled: true, address: "127.0.0.1", port: 9222)
        let urls = try writeFixture(directory: directory, discovery: discovery, status: status)
        let inspected = AgentDoctorReport.inspect(discoveryURL: urls.discoveryURL, statusURL: urls.statusURL)
        XCTAssertEqual(inspected.health, .noBrowser)
        XCTAssertEqual(inspected.exitCode, 1)
        let text = inspected.statusText()
        XCTAssertTrue(text.contains("browser:   not running"), text)
        XCTAssertFalse(text.contains("browser:   running"), text)
        XCTAssertFalse(text.contains("crab repl"), text)
        XCTAssertFalse(text.contains("cdp:       on"), text)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(inspected.jsonString().utf8)) as? [String: Any])
        XCTAssertNil(object["client"], "Historical status must not be flattened into a current holder")
    }

    func testStaleStatusDoesNotAdvertiseCurrentEndpointsOrHolders() {
        let discovery = fixtureDiscovery(socketPath: "/tmp/current.sock")
        var status = sampleStatus(client: sampleClient(), hostPID: 123)
        status.cdp = .init(enabled: true, address: "127.0.0.1", port: 9222)
        let stale = report(health: .stale, status: status, discovery: discovery)
        var checked = stale
        checked.statusProblem = "the status record belongs to another launch"
        let text = checked.statusText()
        XCTAssertTrue(text.contains("browser:   running"), text)
        XCTAssertTrue(text.contains("status:    the status record belongs to another launch"), text)
        XCTAssertFalse(text.contains("crab repl"), text)
        XCTAssertFalse(text.contains("cdp:       on"), text)
    }

    func testCLIReplExitsOnDisconnectWhileItsInputWriterStaysOpen() async throws {
        let directory = temporaryDirectory()
        let socket = "/tmp/crab-idle-\(UUID().uuidString.prefix(8)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: socket, waitForCDPPort: false), stateProvider: { state })
        host.start()
        defer { host.stop(); try? FileManager.default.removeItem(at: directory) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/crab")
        process.arguments = ["repl", "--no-idle-timeout"]
        var environment = ProcessInfo.processInfo.environment
        environment["CRAB_SUPPORT_DIR"] = directory.path
        process.environment = environment
        let input = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = Pipe()
        process.standardError = errors
        try process.run()
        defer { try? input.fileHandleForWriting.close(); if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(5)
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        while AgentStatus.load(from: statusURL)?.stdioClient?.name != "crab repl", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(AgentStatus.load(from: statusURL)?.stdioClient?.name, "crab repl")
        _ = host.disconnectAllAgentClients()
        let disconnected = ContinuousClock.now + .seconds(2)
        while process.isRunning, ContinuousClock.now < disconnected { try await Task.sleep(for: .milliseconds(20)) }
        guard !process.isRunning else { XCTFail("A disconnected repl still holds its stdin reader open"); return }
        XCTAssertNotEqual(process.terminationStatus, 0)
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(message.contains("connection lost"), message)
    }

    func testCLIEndsAStalledCallWithoutRunningBufferedCommands() async throws {
        let directory = temporaryDirectory()
        let socket = "/tmp/crab-stall-\(UUID().uuidString.prefix(8)).sock"
        let endpoint = StalledCLIEndpoint()
        let listener = try UnixSocketListener(path: socket, queue: DispatchQueue(label: "crab.test.stall"),
            onConnection: { endpoint.accept($0) })
        listener.start()
        defer { endpoint.close(); listener.stop(); try? FileManager.default.removeItem(at: directory) }
        let discovery = AgentSurfaceDiscovery(cdpAddress: "", cdpPort: 0, mcpSocketPath: socket,
            pid: getpid(), startedAt: Date())
        try discovery.save(to: directory.appendingPathComponent(AgentSurfaceDiscovery.fileName))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let process = Process()
        process.executableURL = root.appendingPathComponent(".build/debug/crab")
        process.arguments = ["repl", "--no-idle-timeout"]
        var environment = ProcessInfo.processInfo.environment
        environment["CRAB_SUPPORT_DIR"] = directory.path
        process.environment = environment
        let input = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = Pipe()
        process.standardError = errors
        try input.fileHandleForWriting.write(contentsOf:
            Data("press_key tab_id=si_test handle=eh_1 key=ArrowDown\ntools\n".utf8))
        let started = ContinuousClock.now
        try process.run()
        defer { try? input.fileHandleForWriting.close(); if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now + .seconds(40)
        while process.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard !process.isRunning else { XCTFail("Stalled call did not respect its transport deadline"); return }
        XCTAssertNotEqual(process.terminationStatus, 0)
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .seconds(29))
        let error = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(error.contains("deadline expired"), error)
        XCTAssertTrue(error.contains("outcome is unknown"), error)
        XCTAssertEqual(endpoint.observedMethods().filter { $0 == "tools/call" }.count, 1)
        XCTAssertFalse(endpoint.observedMethods().contains("tools/list"), "A timed-out write must not release later buffered commands")
    }


    /// The running `.app` is named on the one-screen answer, so a person debugging two development
    /// bundles can tell which one is actually serving (`FIELD-NOTES-16.md` §8).
    func testStatusNamesTheRunningBundle() {
        var status = sampleStatus()
        status.build?.bundlePath = "/Users/person/dist/CrabScape.app"
        let text = report(health: .healthy, status: status, discovery: nil).statusText()
        XCTAssertTrue(text.contains("bundle:    /Users/person/dist/CrabScape.app"), text)
    }

    /// A record written before the field existed decodes with no bundle rather than failing the whole
    /// status read: the absence is honest, and the rest of the record is still useful.
    func testAnOlderBuildRecordWithoutABundlePathStillDecodes() throws {
        let json = #"{"version":"1.0","number":"1","tool_count":1,"tool_digest":"abc"}"#
        let decoded = try JSONDecoder().decode(
            AgentStatus.Build.self, from: Data(json.utf8)
        )
        XCTAssertNil(decoded.bundlePath)
        XCTAssertEqual(decoded.toolCount, 1)
    }
}
