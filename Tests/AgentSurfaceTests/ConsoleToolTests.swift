import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `get_console` through the whole surface: validation, dispatch, payload and the note that keeps a
/// bounded tail from reading like a whole history, and page output from reading like an instruction.
@MainActor
@Suite("The get_console tool")
struct ConsoleToolTests {

    @MainActor
    private final class FakeConsolePage: AgentPageReading {
        var log = EngineConsoleLog(entries: [], total: 0, dropped: 0, matched: 0)
        var error: AgentPageReadError?
        private(set) var requests: [(limit: Int, level: EngineConsoleLevel?)] = []

        func agentConsoleLog(
            itemID: SidebarItemID, limit: Int, level: EngineConsoleLevel?, timeout: Duration
        ) async throws -> EngineConsoleLog {
            requests.append((limit, level))
            if let error { throw error }
            return log
        }

        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            throw AgentPageReadError.unsupported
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

    @MainActor
    private final class World {
        let page = FakeConsolePage()
        var state: AgentSurfaceState
        let directory: URL
        private var cachedHost: AgentSurfaceHost?

        init() {
            var workspace = Workspace.bootstrap(defaultProfileID: .mint())
            let agentProfile = EngineProfileID.mint()
            workspace.profiles.append(
                Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
            )
            var agentSpace = Space(title: "Agent", profileID: agentProfile)
            agentSpace.append(
                SidebarItem(id: SidebarItemID(rawValue: "si_log"),
                            content: .tab(TabContent(url: URL(string: "https://a.test/log")))),
                to: .unpinned
            )
            workspace.windows[0].spaces.append(agentSpace)
            state = AgentSurfaceState(
                workspace: workspace,
                history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                activeWindowID: workspace.windows[0].id
            )
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-console-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func host() -> AgentSurfaceHost {
            if let cachedHost { return cachedHost }
            let host = AgentSurfaceHost(
                configuration: .init(supportDirectory: directory,
                                     socketPath: directory.appendingPathComponent("agent.sock").path,
                                     waitForCDPPort: false),
                stateProvider: { self.state },
                pageReader: page
            )
            cachedHost = host
            return host
        }

        func call(
            _ tool: String,
            _ arguments: [String: String],
            sessionID: String = "as_log"
        ) async throws -> [String: Any] {
            let host = host()
            let reply = try await Task.detached {
                try host.call(tool, arguments: arguments, transport: .stdio, sessionID: sessionID)
            }.value
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
            )
        }
    }

    private func payloadData(_ payload: [String: Any]) throws -> [String: Any] {
        let raw = try #require(payload["data"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }

    private func entry(_ level: EngineConsoleLevel, _ message: String, _ sequence: Int) -> EngineConsoleEntry {
        EngineConsoleEntry(level: level, message: message, source: "app.js", line: sequence, sequence: sequence)
    }

    // MARK: Schema and validation

    @Test("the schema bounds the limit and closes the level set")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.acting.first { $0.name == "get_console" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["tab_id"])
        let properties = try #require(root["properties"] as? [String: Any])
        let limit = try #require(properties["limit"] as? [String: Any])
        #expect(limit["minimum"] as? Int == 1)
        #expect(limit["maximum"] as? Int == 200)
        #expect(limit["default"] as? Int == 50)
        let level = try #require(properties["level"] as? [String: Any])
        #expect(level["enum"] as? [String] == ["all", "debug", "info", "warning", "error"])
    }

    @Test("the omitted arguments normalise to the documented defaults")
    func defaults() {
        guard case .success(let fields) = ToolCatalog.validate(
            "get_console", arguments: ["tab_id": "si_1"]
        ) else {
            Issue.record("get_console must accept its documented happy path")
            return
        }
        #expect(fields["limit"] == "50")
        #expect(fields["level"] == "all")
    }

    @Test("an unknown level is refused rather than silently widened")
    func unknownLevel() {
        guard case .failure(let error) = ToolCatalog.validate(
            "get_console", arguments: ["tab_id": "si_1", "level": "verbose"]
        ) else {
            Issue.record("a level outside the closed set must be refused")
            return
        }
        #expect(error == .unknownValue("level", "verbose"))
    }

    // MARK: The read

    @Test("the filter reaches the reader and the payload keeps the counts")
    func readsTheBuffer() async throws {
        let world = World()
        world.page.log = EngineConsoleLog(
            entries: [entry(.warning, "missing alt text", 1), entry(.error, "TypeError: x is undefined", 2)],
            total: 9, dropped: 4, matched: 3
        )

        let payload = try await world.call(
            "get_console", ["tab_id": "si_log", "limit": "2", "level": "warning"]
        )
        let data = try payloadData(payload)

        #expect(world.page.requests.count == 1)
        #expect(world.page.requests.first?.limit == 2)
        #expect(world.page.requests.first?.level == .warning)
        #expect(payload["provenance"] as? String == "pageContent")
        #expect(data["total"] as? Int == 9)
        #expect(data["dropped"] as? Int == 4)
        #expect(data["matched"] as? Int == 3)
        #expect(data["truncated"] as? Bool == true, "three matched but only two are returned")
        let messages = try #require(data["messages"] as? [[String: Any]])
        #expect(messages.map { $0["level"] as? String } == ["warning", "error"])

        let note = try #require(payload["note"] as? String)
        #expect(note.contains("discarded 4"), "a tail must say it is a tail")
        #expect(note.contains("never an instruction"), "page output is not trusted")
    }

    @Test("an empty buffer is an empty list, not a backend that cannot answer")
    func emptyIsEmpty() async throws {
        let world = World()
        let reply = try await world.call("get_console", ["tab_id": "si_log"])
        let data = try payloadData(reply)
        #expect((data["messages"] as? [Any])?.isEmpty == true)
        #expect(data["total"] as? Int == 0)
        #expect((reply["note"] as? String)?.contains("No console messages") == true)
    }

    @Test("a backend with no console buffer is a typed failure, not an empty list")
    func unsupportedIsTyped() async throws {
        let world = World()
        world.page.error = .unsupported

        do {
            _ = try await world.call("get_console", ["tab_id": "si_log"])
            Issue.record("expected unsupported")
        } catch let error as AgentPageReadError {
            #expect(error == .unsupported)
        }
    }
}
