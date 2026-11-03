import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

private final class WorkTransportInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

@MainActor @Suite("Paged work and safe audit targets over stdio")
struct WorkTransportTests {
    private final class Browser: AgentActionPerforming, AgentWorkManaging {
        var workspace: Workspace
        init() {
            workspace = Workspace.bootstrap(defaultProfileID: .mint())
            let profile = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
            workspace.profiles.append(profile)
            let item = SidebarItem(id: SidebarItemID(rawValue: "si_known_agent"), content: .tab(TabContent(url: URL(string: "https://agent.example"))))
            workspace.windows[0].spaces.append(Space(title: "Agent", profileID: profile.id, unpinned: [item]))
        }
        func agentListWork(sessionID: String) -> [WorkItem] { workspace.work(for: sessionID) }
        func agentSubmitWork(sessionID: String, id: String?, title: String, summary: String, tabIDs: [SidebarItemID]) throws -> WorkItem {
            try workspace.submitWork(sessionID: sessionID, id: id, title: title, summary: summary, tabIDs: tabIDs)
        }
        func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID { SidebarItemID(rawValue: "si_unused") }
        func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {}
        func agentReclaimTabs(sessionID: String) {}
        func agentNavigate(itemID: SidebarItemID, to url: URL) throws {}
        func agentCloseTab(itemID: SidebarItemID) throws {}
        func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws {}
        func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws {}
        func agentReload(itemID: SidebarItemID, ignoringCache: Bool) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentStopLoading(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentGoBack(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentGoForward(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            throw AgentActionError.openFailed
        }
        func agentSetZoom(itemID: SidebarItemID, level: Double) throws -> AgentZoomResult {
            throw AgentActionError.openFailed
        }
        func agentSetPaneWidth(itemID: SidebarItemID, width: PaneWidthMode, customWidth: Double?) throws -> AgentPaneWidthResult {
            throw AgentActionError.openFailed
        }
        func agentRestoreLastClosed() throws -> AgentRestoredTab {
            throw AgentActionError.nothingToRestore
        }
    }

    private struct Fixture {
        var browser: Browser
        var host: AgentSurfaceHost
        var reporter: AgentConversationTests.FakeActivityReporter
        var directory: URL
    }
    private func fixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("work-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let browser = Browser(), reporter = AgentConversationTests.FakeActivityReporter()
        let state: @MainActor () -> AgentSurfaceState? = {
            AgentSurfaceState(workspace: browser.workspace,
                history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
                downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")),
                activeWindowID: browser.workspace.windows[0].id)
        }
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: directory.appendingPathComponent("agent.sock").path, waitForCDPPort: false),
            stateProvider: state, actionPerformer: browser)
        host.activityReporter = reporter
        host.start()
        return Fixture(browser: browser, host: host, reporter: reporter, directory: directory)
    }
    private func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }
    private func reply(_ client: UnixSocketChannel, inbox: WorkTransportInbox, id: Int,
                       method: String = "tools/call", params: [String: Any]) async throws -> MCPResponse {
        let request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        client.send(String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self))
        try await waitUntil { inbox.snapshot().contains { (try? MCPResponse.decode($0).id) == .int(id) } }
        let line = try #require(inbox.snapshot().first { (try? MCPResponse.decode($0).id) == .int(id) })
        #expect(line.utf8.count + 1 <= MCPToolWire.maximumMessageBytes)
        return try MCPResponse.decode(line)
    }
    private func payload(_ response: MCPResponse) throws -> ToolResult {
        guard case .object(let result)? = response.result,
              case .array(let content)? = result["content"], case .object(let block)? = content.first,
              case .string(let text)? = block["text"] else { throw MCPDecodeError.malformedJSON }
        #expect(result["isError"] == nil)
        return try JSONDecoder().decode(ToolResult.self, from: Data(text.utf8))
    }

    @Test("150 full-size results traverse real stdio pages without EOF or duplicate membership")
    func fullWorkHistoryPages() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = WorkTransportInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "work-pages-client"))
        client.onLine = { @Sendable line in inbox.append(line) }
        defer { client.close() }
        _ = try await reply(client, inbox: inbox, id: 1, method: "initialize", params: [:])
        let session = try #require(fixture.reporter.opened.first?.id)
        for index in 0..<150 {
            _ = try fixture.browser.workspace.submitWork(sessionID: session, title: "Result \(index)",
                summary: String(repeating: "x", count: 32_768), at: Date(timeIntervalSince1970: Double(index)))
        }
        _ = try fixture.browser.workspace.submitWork(sessionID: "foreign-session", title: "Foreign", summary: "private-other-session")
        struct Page: Decodable { var items: [WorkItem]; var next_cursor: String?; var has_more: Bool }
        var cursor: String?, ids: [String] = []
        var requestID = 2
        repeat {
            var arguments = ["limit": "50"]
            if let cursor { arguments["cursor"] = cursor }
            let response = try await reply(client, inbox: inbox, id: requestID,
                params: ["name": "list_work", "arguments": arguments])
            let result = try payload(response)
            #expect(try MCPToolWire.byteCount(result, id: .int(requestID)) <= WorkPages.maximumResponseBytes)
            let page = try JSONDecoder().decode(Page.self, from: Data(result.data.utf8))
            #expect(page.items.allSatisfy { $0.authorSessionID == session })
            ids += page.items.map(\.id)
            cursor = page.next_cursor
            #expect(page.has_more == (cursor != nil))
            requestID += 1
        } while cursor != nil
        #expect(ids.count == 150 && Set(ids).count == 150)
        #expect(fixture.host.isClientConnected)
        _ = try await reply(client, inbox: inbox, id: requestID, method: "ping", params: [:])
    }

    @Test("failed fabricated IDs never persist raw text, while known app targets remain readable")
    func auditRedactsFabricatedIDs() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = WorkTransportInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "audit-target-client"))
        client.onLine = { @Sendable line in inbox.append(line) }
        defer { client.close() }
        _ = try await reply(client, inbox: inbox, id: 1, method: "initialize", params: [:])
        let sentinel = "si_PAGE_CONTENT_SENTINEL_ACCOUNT_1234"
        for id in 2...3 {
            let response = try await reply(client, inbox: inbox, id: id,
                params: ["name": "get_tab", "arguments": ["tab_id": sentinel]])
            guard case .object(let result)? = response.result else { Issue.record("Missing error"); return }
            #expect(result["isError"] == .bool(true))
        }
        _ = try payload(await reply(client, inbox: inbox, id: 4,
            params: ["name": "get_tab", "arguments": ["tab_id": "si_known_agent"]]))
        let path = fixture.directory.appendingPathComponent("audit.jsonl")
        let raw = try String(contentsOf: path, encoding: .utf8)
        #expect(!raw.contains(sentinel) && !raw.contains("PAGE_CONTENT_SENTINEL"))
        let entries = AuditLog.load(from: path).entries.filter { $0.tool == "get_tab" }
        #expect(entries.contains { $0.targetIDs == ["si_known_agent"] })
        let failed = entries.filter { $0.outcome == .failed }
        #expect(failed.count == 2 && failed[0].targetIDs == failed[1].targetIDs)
        #expect(failed.allSatisfy { $0.targetIDs.first?.hasPrefix("redacted:") == true })
    }

    @Test("disconnect revokes work calls and a replacement session cannot reuse the prior cursor")
    func sessionBoundPages() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let path = fixture.directory.appendingPathComponent("agent.sock").path
        let firstInbox = WorkTransportInbox()
        let first = try UnixSocketListener.connect(path: path, queue: DispatchQueue(label: "work-first-client"))
        first.onLine = { @Sendable line in firstInbox.append(line) }
        defer { first.close() }
        _ = try await reply(first, inbox: firstInbox, id: 1, method: "initialize", params: [:])
        let oldSession = try #require(fixture.reporter.opened.first?.id)
        for index in 0..<2 { _ = try fixture.browser.workspace.submitWork(sessionID: oldSession, title: "Old \(index)", summary: "Old session claim") }
        struct Page: Decodable { var items: [WorkItem]; var next_cursor: String? }
        let response = try payload(await reply(first, inbox: firstInbox, id: 2,
            params: ["name": "list_work", "arguments": ["limit": 1]]))
        let cursor = try #require(JSONDecoder().decode(Page.self, from: Data(response.data.utf8)).next_cursor)
        #expect(fixture.host.disconnectAllAgentClients() == 1)
        let host = fixture.host
        await #expect(throws: ToolCallError.sessionEnded) {
            try await Task.detached {
                try host.call("list_work", arguments: [:], transport: .stdio,
                    sessionID: oldSession, requiresInitializedSession: true)
            }.value
        }
        let nextInbox = WorkTransportInbox()
        let next = try UnixSocketListener.connect(path: path, queue: DispatchQueue(label: "work-next-client"))
        next.onLine = { @Sendable line in nextInbox.append(line) }
        defer { next.close() }
        _ = try await reply(next, inbox: nextInbox, id: 1, method: "initialize", params: [:])
        let nextSession = try #require(fixture.reporter.opened.last?.id)
        #expect(nextSession != oldSession)
        let newWork = try fixture.browser.workspace.submitWork(sessionID: nextSession, title: "New", summary: "New session claim")
        let denied = try await reply(next, inbox: nextInbox, id: 2,
            params: ["name": "list_work", "arguments": ["cursor": cursor]])
        guard case .object(let error)? = denied.result else { Issue.record("Missing cursor refusal"); return }
        #expect(error["isError"] == .bool(true))
        let fresh = try payload(await reply(next, inbox: nextInbox, id: 3,
            params: ["name": "list_work", "arguments": [:]]))
        #expect(try JSONDecoder().decode(Page.self, from: Data(fresh.data.utf8)).items.map(\.id) == [newWork.id])
    }
}
