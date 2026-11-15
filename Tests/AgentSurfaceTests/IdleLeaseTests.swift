import BaseKit
import Darwin
import EngineBridge
import Foundation
import XCTest

@testable import AgentSurface

/// The idle lease (WS-U2): a connected stdio client may sit longer than `idleTimeout` only
/// without being evicted, never with a call in flight.
final class IdleLeaseTests: XCTestCase {

    // MARK: The launch knob

    func testConfigurationParsesTheIdleTimeout() {
        XCTAssertNil(AgentSurfaceHost.Configuration.idleTimeout(from: [:]))
        XCTAssertNil(AgentSurfaceHost.Configuration.idleTimeout(from: ["CRAB_IDLE_TIMEOUT": "0"]))
        XCTAssertNil(AgentSurfaceHost.Configuration.idleTimeout(from: ["CRAB_IDLE_TIMEOUT": "soon"]))
        XCTAssertEqual(AgentSurfaceHost.Configuration.idleTimeout(from: ["CRAB_IDLE_TIMEOUT": "240"]), 240)
        XCTAssertEqual(AgentSurfaceHost.Configuration.idleTimeout(from: ["CRAB_IDLE_TIMEOUT": "1.5"]), 1.5)
        XCTAssertNil(AgentSurfaceHost.Configuration(supportDirectory: URL(fileURLWithPath: "/tmp"), waitForCDPPort: false).idleTimeout,
                     "opt-in: unset means off by default")
    }

    // MARK: End to end over a real socket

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

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("crab-idle-\(UUID().uuidString)")
    }

    private func wait(for condition: @escaping () -> Bool, deadline: Duration,
                      _ message: String) async throws {
        let end = ContinuousClock.now + deadline
        while !condition() {
            guard ContinuousClock.now < end else { XCTFail(message); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// With the lease on, a client that only ever said `initialize` is swept once it has been
    /// idle past the timeout — four idle MCP reconnectors must not hold four slots forever
    /// (`FIELD-NOTES-12.md` §1).
    func testIdleTimeoutSweepsAClientThatNeverCalled() async throws {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-idle-\(UUID().uuidString.prefix(16)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory, socketPath: socketPath,
                                 waitForCDPPort: false, idleTimeout: 0.5),
            stateProvider: { state }
        )
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }
        let client = try UnixSocketListener.connect(path: socketPath, queue: DispatchQueue(label: "crab.test.idle"))
        defer { client.close() }
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)

        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        try await wait(for: { AgentStatus.load(from: statusURL)?.stdioClients.count == 1 }, deadline: .seconds(10),
                       "the idle client must register")
        try await wait(for: { AgentStatus.load(from: statusURL)?.stdioClients.count == 0 }, deadline: .seconds(15),
                       "the lease must sweep the idle client and publish the empty slot")
    }

    /// A call in flight for longer than the timeout must not lose its response: the client stays
    /// registered throughout, and is swept only after the call has completed and idleness
    /// resumes.
    func testIdleTimeoutNeverEvictsAnInFlightCall() async throws {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-idle-\(UUID().uuidString.prefix(16)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory, socketPath: socketPath,
                                 waitForCDPPort: false, idleTimeout: 0.5),
            stateProvider: { state },
            pageReader: SlowPageReader()
        )
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }
        let client = try RawSocketClient(socketPath: socketPath)
        defer { client.close() }
        try await client.initialize(name: "crab repl")

        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        try await wait(for: { AgentStatus.load(from: statusURL)?.stdioClients.count == 1 }, deadline: .seconds(10),
                       "the client must register")

        // A 3-second read, against a 0.5-second timeout. Without the in-flight guard this
        // connection is swept while its call is still blocked and the response is lost.
        let call = Task {
            try await client.callText(tool: "get_page_text", arguments: ["tab_id": "si_1"])
        }
        try await Task.sleep(for: .milliseconds(1500))
        let midStatus = AgentStatus.load(from: statusURL)
        XCTAssertEqual(midStatus?.stdioClients.count, 1,
                       "a client mid-call must not be swept at 3× the timeout")

        let text = try await call.value
        XCTAssertTrue(text.contains("slow page"), "the in-flight call must get its response: \(text)")

        try await wait(for: { AgentStatus.load(from: statusURL)?.stdioClients.count == 0 }, deadline: .seconds(15),
                       "after the call ends and idleness resumes, the client is swept")
    }

    /// The default is off, and stays off: without `CRAB_IDLE_TIMEOUT` an idle client is kept.
    func testNoIdleTimeoutKeepsIdleClients() async throws {
        let directory = temporaryDirectory()
        let socketPath = "/tmp/crab-idle-\(UUID().uuidString.prefix(16)).sock"
        let state = makeState(directory: directory)
        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: directory, socketPath: socketPath, waitForCDPPort: false),
            stateProvider: { state }
        )
        host.start()
        defer {
            host.stop()
            try? FileManager.default.removeItem(atPath: socketPath)
            try? FileManager.default.removeItem(at: directory)
        }
        let client = try UnixSocketListener.connect(path: socketPath, queue: DispatchQueue(label: "crab.test.idle-off"))
        defer { client.close() }
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"crab repl"}}}"#)

        let statusURL = directory.appendingPathComponent(AgentStatus.fileName)
        try await wait(for: { AgentStatus.load(from: statusURL)?.stdioClients.count == 1 }, deadline: .seconds(10),
                       "the client must register")
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(AgentStatus.load(from: statusURL)?.stdioClients.count, 1,
                       "without the knob, idle stays connected")
    }
}

// MARK: - A raw socket client, trimmed from AgentStatusTests' RawCLIClient

private final class RawSocketClient: @unchecked Sendable {
    private let lock = NSLock()
    private let channel: UnixSocketChannel
    private var responses: [[String: Any]] = []
    private var nextID = 0

    init(socketPath: String) throws {
        channel = try UnixSocketListener.connect(path: socketPath,
                                                  queue: DispatchQueue(label: "crab.test.raw-client"))
        channel.onLine = { @Sendable [weak self] line in
            guard let self, let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            self.lock.lock()
            self.responses.append(object)
            self.lock.unlock()
        }
    }

    func initialize(name: String) async throws -> [String: Any] {
        let id = send("initialize", params: [
            "protocolVersion": "2024-11-05",
            "capabilities": [:],
            "clientInfo": ["name": name, "version": "1"],
        ])
        return try await awaitResponse(id: id)
    }

    func call(tool: String, arguments: [String: String]) async throws -> [String: Any] {
        let id = send("tools/call", params: ["name": tool, "arguments": arguments])
        return try await awaitResponse(id: id)
    }

    /// One `tools/call` whose answer is the response's text payload (Sendable, so a `Task` can
    /// carry it across the in-flight check below).
    func callText(tool: String, arguments: [String: String]) async throws -> String {
        let response = try await call(tool: tool, arguments: arguments)
        let text = ((response["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
        guard let text else { throw NSError(domain: "RawSocketClient", code: 3,
            userInfo: [NSLocalizedDescriptionKey: "no text in response: \(response)"]) }
        return text
    }

    private func send(_ method: String, params: [String: Any]) -> Int {
        lock.lock()
        nextID += 1
        let id = nextID
        lock.unlock()
        let object: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        if let data = try? JSONSerialization.data(withJSONObject: object),
           let line = String(data: data, encoding: .utf8) {
            channel.send(line)
        }
        return id
    }

    private func receivedResponses() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return responses
    }

    private func awaitResponse(id: Int) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let response = receivedResponses().first(where: { ($0["id"] as? Int) == id }) {
                return response
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "RawSocketClient", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "no response before the deadline"])
    }

    func close() { channel.close() }
}

// MARK: - A page reader that blocks for three seconds

@MainActor
private final class SlowPageReader: AgentPageReading {
    func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
        try await Task.sleep(for: .seconds(3))
        return AgentPageText(text: "a slow page", isTruncated: false, title: "Slow", url: "https://slow.example/")
    }
    func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
        throw AgentPageReadError.unsupported
    }
    func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
        throw AgentPageReadError.unsupported
    }
    func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
        throw AgentPageReadError.unsupported
    }
    func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
        throw AgentPageReadError.unsupported
    }
}
