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
        hostPID: Int32 = getpid()
    ) -> AgentStatus {
        AgentStatus(
            host: .init(pid: hostPID, startedAt: hostStart),
            listener: .init(state: "listening", socketPath: socketPath, mode: "0600", inode: 42),
            stdioClient: client,
            stdioClients: clients,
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
            toolCount: ToolCatalog.all.count - 1, toolDigest: "deadbeef"
        )
        let report = report(health: .healthy, status: status, discovery: nil)
        let warning = report.buildWarning ?? ""
        XCTAssertTrue(warning.contains("older than the CLI"), warning)
        XCTAssertTrue(report.statusText().contains("warning:"))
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
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)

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

    /// Starts a host with every writer slot filled, then runs a real `crab-mcp` bridge against it.
    /// With `staleLaunch`, the bridge's support directory holds a status record from another launch,
    /// so a capacity close must fall back to the generic message rather than naming live clients.
    private func bridgeAtCapacity(staleLaunch: Bool = false) async throws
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
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let deadline = ContinuousClock.now + .seconds(5)
        while (AgentStatus.load(from: statusURL)?.stdioClients.count ?? 0) < AgentSurfaceHost.maximumStdioClients,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(AgentStatus.load(from: statusURL)?.stdioClients.count,
                       AgentSurfaceHost.maximumStdioClients)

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
        // The host refuses at accept, before an initialize request is needed.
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

    func testMCPBridgeIsRefusedAtCapacityAndNamesTheClients() async throws {
        let result = try await bridgeAtCapacity()
        XCTAssertEqual(result.code, 2, result.error)
        XCTAssertTrue(
            result.error.contains("already serves \(AgentSurfaceHost.maximumStdioClients) agents "
                + "(capacity \(AgentSurfaceHost.maximumStdioClients))"),
            result.error
        )
        XCTAssertTrue(result.error.contains("crab repl"), result.error)
        XCTAssertTrue(result.output.isEmpty, "Diagnostics must not pollute the protocol stream")
    }

    func testMCPBridgeAtCapacityDoesNotNameAStaleHolder() async throws {
        let result = try await bridgeAtCapacity(staleLaunch: true)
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

}
