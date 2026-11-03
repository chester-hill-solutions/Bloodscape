import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The read-only observer's **call path** (WS-I I3).
///
/// The socket smoke proves the second listener; these tests prove the part that must not depend on
/// which socket a call arrived on: a call marked read-only is judged against the observer grant, so a
/// mutating tool is refused before dispatch even if a future accept path forgets to check.
@MainActor
@Suite("Read-only observer")
struct ReadOnlyObserverTests {

    private func makeState() -> AgentSurfaceState {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        return AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
    }

    /// A short name on purpose: a full UUID pushes the socket path past `sockaddr_un`'s 104-byte
    /// cap, and the host then falls back to the *shared* `$TMPDIR/crab-<uid>.sock` — a collision
    /// with any other test host listening at that moment. See `RunToolTests.makeDirectory`.
    private func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-read-only-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeHost(in directory: URL) -> AgentSurfaceHost {
        AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { [state = makeState()] in state }
        )
    }

    @Test("a read-only call reads the model and is refused every mutating verb")
    func readOnlyCallPathUsesTheObserverGrant() async throws {
        let host = makeHost(in: makeDirectory())

        let listed = try await Task.detached {
            try host.call(
                "list_tabs", arguments: [:], transport: .stdio,
                sessionID: "as_observer", readOnly: true
            )
        }.value
        #expect(listed.contains("count"))

        await #expect(throws: PolicyDenial.self) {
            _ = try await Task.detached {
                try host.call(
                    "open_tab", arguments: ["url": "https://example.com"],
                    transport: .stdio, sessionID: "as_observer", readOnly: true
                )
            }.value
        }
        await #expect(throws: PolicyDenial.self) {
            _ = try await Task.detached {
                try host.call(
                    "ask_user", arguments: ["question": "May I?"],
                    transport: .stdio, sessionID: "as_observer", readOnly: true
                )
            }.value
        }
        await #expect(throws: PolicyDenial.self) {
            _ = try await Task.detached {
                try host.call(
                    "select_page_session", arguments: ["tab_id": "si_observer"],
                    transport: .stdio, sessionID: "as_observer", readOnly: true
                )
            }.value
        }
    }

    @Test("start publishes a separate read-only socket")
    func startPublishesTheReadOnlySocket() async throws {
        let directory = makeDirectory()
        let host = makeHost(in: directory)
        host.start()
        defer { host.stop() }

        var discovery: AgentSurfaceDiscovery?
        for _ in 0..<200 {
            discovery = AgentSurfaceDiscovery.load(
                from: directory.appendingPathComponent(AgentSurfaceDiscovery.fileName)
            )
            if discovery != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let record = try #require(discovery)
        #expect(!record.readOnlySocketPath.isEmpty)
        #expect(record.readOnlySocketPath != record.mcpSocketPath)
        #expect(FileManager.default.fileExists(atPath: record.readOnlySocketPath))
    }
}
