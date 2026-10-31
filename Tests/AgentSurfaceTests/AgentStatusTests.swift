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
        hostPID: Int32 = getpid()
    ) -> AgentStatus {
        AgentStatus(
            host: .init(pid: hostPID, startedAt: hostStart),
            listener: .init(state: "listening", socketPath: socketPath, mode: "0600", inode: 42),
            stdioClient: client,
            http: .init(listening: false, port: 0, sessions: []),
            cdp: .init(enabled: false, address: "", port: 0)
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
        XCTAssertTrue(text.contains("client:    none"))
        XCTAssertTrue(text.contains("cdp:       off"))
        XCTAssertFalse(text.contains("repair:"), "a healthy status does not need a repair line")
    }

    func testStatusTextNamesTheHolderAndTheCDPPort() {
        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 56_457,
            mcpSocketPath: "/tmp/crab/agent.sock", pid: getpid(), startedAt: hostStart
        )
        var status = sampleStatus(client: sampleClient())
        status.cdp = .init(enabled: true, address: "127.0.0.1", port: 56_457)
        let text = report(health: .contended, status: status, discovery: discovery)
            .statusText(now: hostStart.addingTimeInterval(120))

        XCTAssertTrue(text.contains("client:    crab repl, pid 86659"))
        XCTAssertTrue(text.contains("cdp:       on 127.0.0.1:56457"))
        XCTAssertTrue(text.contains("repair:"))
    }

    func testStatusTextNamesAReadOnlyObserverBesideTheWriter() {
        let discovery = AgentSurfaceDiscovery(
            cdpAddress: "127.0.0.1", cdpPort: 0,
            mcpSocketPath: "/tmp/crab/agent.sock",
            readOnlySocketPath: "/tmp/crab/agent.sock.read",
            pid: getpid(), startedAt: hostStart
        )
        var status = sampleStatus(client: sampleClient())
        status.readOnlyClient = sampleClient()
        let text = report(health: .healthy, status: status, discovery: discovery)
            .statusText(now: hostStart.addingTimeInterval(120))

        XCTAssertTrue(text.contains("client:    crab repl, pid 86659"))
        XCTAssertTrue(text.contains("reader:    crab repl, pid 86659"))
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
        XCTAssertFalse(loaded.http.listening)
        XCTAssertFalse(loaded.cdp.enabled)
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

    // MARK: Refusal

    func testHolderRefusalNamesTheHolderAndTheRepair() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let status = sampleStatus(client: sampleClient(connectedAt: now.addingTimeInterval(-18 * 3600 - 22 * 60)))
        let message = try XCTUnwrap(
            status.holderRefusalMessage(socketPath: "/tmp/crab/agent.sock", now: now)
        )
        XCTAssertTrue(message.contains("crab repl"), message)
        XCTAssertTrue(message.contains("pid 86659"), message)
        XCTAssertTrue(message.contains("18h 22m ago"), message)
        XCTAssertTrue(message.contains("crab doctor --reclaim"), message)
        XCTAssertTrue(message.contains("/tmp/crab/agent.sock"), message)
    }

    func testHolderRefusalIsSilentWithoutAHolder() {
        XCTAssertNil(sampleStatus().holderRefusalMessage(socketPath: "/tmp/crab/agent.sock"))
    }

    /// A snapshot from a previous launch must not accuse a process that is not holding this socket.
    func testHolderRefusalRefusesAStaleSnapshot() {
        let status = sampleStatus(client: sampleClient(), hostPID: 111)
        XCTAssertNil(
            status.holderRefusalMessage(socketPath: "/tmp/crab/agent.sock", expectedHostPID: 222)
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
        XCTAssertTrue(report.text().contains("client:    none"))
        XCTAssertTrue(report.text().contains("repair:    none"))
    }

    func testDoctorReportsContendedWithTheHolderNamed() throws {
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
        XCTAssertEqual(report.health, .contended)
        XCTAssertEqual(report.exitCode, 2)
        let text = report.text()
        XCTAssertTrue(text.contains("crab repl"), text)
        XCTAssertTrue(text.contains("pid 86659"), text)
        XCTAssertTrue(text.contains("crab doctor --reclaim"), text)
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
        XCTAssertEqual(object["health"] as? String, "contended")
        XCTAssertEqual(object["exit_code"] as? Int, 2)
        XCTAssertEqual((object["client"] as? [String: Any])?["pid"] as? Int, 86_659)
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

    /// FIELD-NOTES-7 N3: the actual stdio bridge must distinguish a held writer slot from a crash.
    /// Keep stdin open throughout: EOF would make the bridge exit before observing the refusal.
    private func refusedBridge(staleLaunch: Bool = false, bufferedHandshake: Bool = false,
                               binary: String = "crab-mcp", arguments: [String] = []) async throws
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
        let holder = try UnixSocketListener.connect(path: socketPath,
            queue: DispatchQueue(label: "crab.test.bridge-holder"))
        defer { holder.close() }
        holder.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)
        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        let deadline = ContinuousClock.now + .seconds(5)
        while AgentStatus.load(from: statusURL)?.stdioClient?.name != "crab repl", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(AgentStatus.load(from: statusURL)?.stdioClient?.name, "crab repl")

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
        process.executableURL = root.appendingPathComponent(".build/debug/" + binary)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["CRAB_SUPPORT_DIR"] = bridgeDirectory.path
        process.environment = environment
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        if bufferedHandshake {
            try input.fileHandleForWriting.write(contentsOf: Data(
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"second host"}}}"#.utf8) + Data([10]))
        }
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        // The host refuses on accept, before an initialize request is needed.
        let exitDeadline = ContinuousClock.now + .seconds(5)
        while process.isRunning, ContinuousClock.now < exitDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard !process.isRunning else {
            XCTFail("The refused bridge did not exit")
            throw NSError(domain: "MCPBridgeTest", code: 1)
        }
        return (process.terminationStatus,
            String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            output.fileHandleForReading.readDataToEndOfFile())
    }

    func testMCPBridgeNamesTheSocketHolder() async throws {
        let result = try await refusedBridge()
        XCTAssertEqual(result.code, 2, result.error)
        XCTAssertTrue(result.error.contains("already serving another client: crab repl, pid \(getpid())"), result.error)
        XCTAssertTrue(result.error.contains("crab doctor --reclaim"), result.error)
        XCTAssertTrue(result.output.isEmpty, "Diagnostics must not pollute the protocol stream")
    }

    func testMCPBridgeRefusalWithBufferedHandshake() async throws {
        let result = try await refusedBridge(bufferedHandshake: true)
        XCTAssertEqual(result.code, 2, result.error)
        XCTAssertTrue(result.error.contains("already serving another client: crab repl"), result.error)
        XCTAssertTrue(result.output.isEmpty)
    }

    func testMCPBridgeDoesNotNameAStaleHolder() async throws {
        let result = try await refusedBridge(staleLaunch: true)
        XCTAssertEqual(result.code, 0, result.error)
        XCTAssertTrue(result.error.contains("the browser closed the connection"), result.error)
        XCTAssertFalse(result.error.contains("crab repl"), result.error)
        XCTAssertTrue(result.output.isEmpty)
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
        XCTAssertFalse(text.contains("client:    crab repl"), text)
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
        XCTAssertFalse(text.contains("client:    crab repl"), text)
        XCTAssertFalse(text.contains("cdp:       on"), text)
    }

    func testCLIReplRefusesAContendedStartupBeforePrintingAPrompt() async throws {
        let result = try await refusedBridge(binary: "crab", arguments: ["repl", "--no-idle-timeout"])
        XCTAssertEqual(result.code, 2, result.error)
        XCTAssertTrue(result.error.contains("crab repl"), result.error)
        XCTAssertFalse(result.error.contains("crab>"), result.error)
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
