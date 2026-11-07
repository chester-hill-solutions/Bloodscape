import BaseKit
import EngineBridge
import Foundation
import Testing

#if canImport(Darwin)
import Darwin
#endif

@testable import AgentSurface

private final class PersonTurnInbox: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let predicate: @Sendable (String) -> Bool
        let continuation: CheckedContinuation<String, Never>
    }

    private let lock = NSLock()
    private var lines: [String] = []
    private var waiters: [Waiter] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        var resumed: [CheckedContinuation<String, Never>] = []
        waiters.removeAll { waiter in
            guard waiter.predicate(line) else { return false }
            resumed.append(waiter.continuation)
            return true
        }
        lock.unlock()
        for continuation in resumed { continuation.resume(returning: line) }
    }

    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }

    /// Await the first line that matches, without a wall-clock poll: the socket callback resumes the
    /// continuation when the bytes arrive. A starved main actor can delay the *resumption*, but it can
    /// no longer make a fixed three-second budget expire before the predicate has been checked; a
    /// genuinely lost reply is a hung test, bounded by the suite's time limit.
    func waitForLine(matching predicate: @escaping @Sendable (String) -> Bool) async -> String {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
                lock.lock()
                if let line = lines.first(where: predicate) {
                    lock.unlock()
                    continuation.resume(returning: line)
                    return
                }
                waiters.append(Waiter(id: id, predicate: predicate, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let index = waiters.firstIndex { $0.id == id }
            let waiter = index.map { waiters.remove(at: $0) }
            lock.unlock()
            waiter?.continuation.resume(returning: "")
        }
    }
}

private final class PersonTurnWireCapture: MCPChannel {
    var onLine: ((String) -> Void)?
    var onClose: (() -> Void)?
    var lines: [String] = []
    func send(_ line: String) { lines.append(line) }
}

@MainActor
@Suite("Person turns over the real agent transports", .timeLimit(.minutes(1)))
struct PersonTurnTransportTests {
    private final class Browser: AgentActionPerforming, AgentCooperationAuthorizing, AgentPersonTurnHandling {
        var turns: [PersonTurn] = []
        var isPaused = true
        var answerCount = 0
        var receivedSessionIDs: [String] = []
        var receivedLimits: [Int] = []

        func agentAuthorizeOperation(sessionID: String, tool: String, itemID: SidebarItemID?) throws -> AgentOperationContext {
            if isPaused && !["get_person_turns", "answer_turn", "get_cooperation"].contains(tool) { throw CooperationError.paused }
            return AgentOperationContext(sessionID: sessionID, tool: tool, itemID: itemID)
        }
        func agentCooperationSnapshot(sessionID: String) -> CooperationSnapshot {
            CooperationSnapshot(isPaused: isPaused, sharedTabs: [])
        }
        func agentCooperationSessionEnded(sessionID: String) {
            for index in turns.indices where turns[index].sessionID == sessionID && [.pending, .received].contains(turns[index].state) {
                turns[index].state = .disconnected
            }
        }
        func agentGetPersonTurns(sessionID: String, includeAnswered: Bool, limit: Int) throws -> [PersonTurn] {
            receivedSessionIDs.append(sessionID)
            receivedLimits.append(limit)
            let indices = turns.indices.filter {
                turns[$0].sessionID == sessionID && (includeAnswered || [.pending, .received].contains(turns[$0].state))
            }.prefix(limit)
            for index in indices where turns[index].state == .pending {
                turns[index].state = .received
            }
            return indices.map { turns[$0] }
        }
        func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String) throws -> PersonTurn {
            try agentAnswerPersonTurn(sessionID: sessionID, turnID: turnID, answer: answer, sourceQuotes: [])
        }
        func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String, sourceQuotes: [String]) throws -> PersonTurn {
            guard let index = turns.firstIndex(where: { $0.id == turnID }) else { throw PersonTurnError.unknownTurn }
            guard turns[index].sessionID == sessionID else { throw PersonTurnError.foreignSession }
            guard [.pending, .received].contains(turns[index].state) else { throw PersonTurnError.notWaiting }
            guard sourceQuotes.allSatisfy({ !$0.isEmpty && turns[index].context.text.range(of: $0, options: .literal) != nil }) else {
                throw PersonTurnError.invalidSourceQuote
            }
            turns[index].state = .answered
            turns[index].answer = answer
            turns[index].sourceQuotes = sourceQuotes
            answerCount += 1
            return turns[index]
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
    private let token = String(repeating: "a", count: 64)

    private func fixture(http: Bool = false) throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("turn-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let browser = Browser()
        let reporter = AgentConversationTests.FakeActivityReporter()
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        workspace.profiles.append(Profile(name: "Agent", isIncognito: true, isAgentProfile: true))
        let state = AgentSurfaceState(workspace: workspace,
            history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")), activeWindowID: workspace.windows[0].id)
        let host = AgentSurfaceHost(configuration: .init(supportDirectory: directory,
            socketPath: directory.appendingPathComponent("agent.sock").path, waitForCDPPort: false,
            agentHTTPEnabled: http, agentHTTPToken: token), stateProvider: { state }, actionPerformer: browser)
        host.activityReporter = reporter
        host.start()
        return Fixture(browser: browser, host: host, reporter: reporter, directory: directory)
    }

    private func turn(sessionID: String, text: String = "private-page-excerpt-never-log") -> PersonTurn {
        PersonTurn(conversationID: "conversation-test", sessionID: sessionID,
            question: "person-question-never-log", context: PersonTurnContext(kind: .selection,
                tabID: SidebarItemID(rawValue: "si_person_context"), documentVersion: 7,
                url: "https://private.example.test/address-never-log", text: text))
    }

    private func rpc(_ id: Int, _ method: String, _ params: [String: Any] = [:]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params]), as: UTF8.self)
    }

    private func stdioReply(_ client: UnixSocketChannel, inbox: PersonTurnInbox, id: Int,
                            method: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        client.send(try rpc(id, method, params))
        let line = await inbox.waitForLine { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? Int == id
        }
        return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    private func toolPayload(_ reply: [String: Any]) throws -> ToolResult {
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        return try JSONDecoder().decode(ToolResult.self, from: Data(text.utf8))
    }

    private func data(_ result: ToolResult) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
    }

    @Test("connecting over stdio subscribes the session — an event arrives with no stream to open")
    func stdioSessionIsSubscribedByConnecting() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PersonTurnInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "person-turn-event-stdio"))
        defer { client.close() }
        // Same contract at every `onLine` in this suite: the channel invokes it on its own queue,
        // so the closure must be detached from this suite's MainActor isolation (`@Sendable`) and
        // touch only the lock-protected inbox. See the contract on `UnixSocketChannel.onLine`.
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await stdioReply(client, inbox: inbox, id: 1, method: "initialize",
                                 params: ["clientInfo": ["name": "Event client", "version": "1"]])
        let session = try #require(fixture.reporter.opened.first)

        // No `GET /mcp`, no polling, no instruction to the agent: the connection is the subscription.
        fixture.host.agentEvent(.tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: "si_after_connect"),
            spaceID: SpaceID(rawValue: "sp_agent"),
            profileID: session.profileID
        )))

        _ = await inbox.waitForLine { $0.contains("notifications/crab/tab_closed") }
        let line = try #require(inbox.snapshot().first { $0.contains("notifications/crab/tab_closed") })
        #expect(line.contains("si_after_connect"))
        #expect(!line.contains("event: message"), "stdio must receive a JSON-RPC line, not an SSE frame")
        #expect(line.contains("\"provenance\":\"appState\""))
    }

    @Test("a change in the person's profile never reaches a connected stdio session")
    func userProfileEventIsNotDeliveredToTheAgentSocket() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PersonTurnInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "person-turn-scope-stdio"))
        defer { client.close() }
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await stdioReply(client, inbox: inbox, id: 1, method: "initialize",
                                 params: ["clientInfo": ["name": "Scope client", "version": "1"]])
        let session = try #require(fixture.reporter.opened.first)
        let user = EngineProfileID.mint()
        #expect(user != session.profileID)

        fixture.host.agentEvent(.tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: "si_person_tab"),
            spaceID: SpaceID(rawValue: "sp_person"),
            profileID: user
        )))
        // Give delivery a moment; nothing should appear, and the socket must stay usable afterwards.
        try await Task.sleep(for: .milliseconds(150))
        #expect(!inbox.snapshot().contains { $0.contains("si_person_tab") })
    }

    @Test("stdio pulls consented context while paused, receives an ID-only nudge, and answers as its own session")
    func stdioRoundTripAndAudit() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PersonTurnInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "person-turn-stdio"))
        defer { client.close() }
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await stdioReply(client, inbox: inbox, id: 1, method: "initialize", params: ["clientInfo": ["name": "Turn client", "version": "1"]])
        let sessionID = try #require(fixture.reporter.opened.first?.id)
        let request = turn(sessionID: sessionID)
        fixture.browser.turns = [request]
        fixture.host.personTurnQueued(request)
        _ = await inbox.waitForLine { $0.contains("notifications/crab/person_turn") }
        let nudgeLine = try #require(inbox.snapshot().first { $0.contains("notifications/crab/person_turn") })
        let nudge = try #require(try JSONSerialization.jsonObject(with: Data(nudgeLine.utf8)) as? [String: Any])
        let params = try #require(nudge["params"] as? [String: String])
        #expect(params == ["turn_id": request.id])
        #expect(!nudgeLine.contains(request.context.text))
        #expect(!nudgeLine.contains(request.question))

        let reply = try await stdioReply(client, inbox: inbox, id: 2, method: "tools/call", params: [
            "name": "get_person_turns", "arguments": ["session_id": "as_spoofed"],
        ])
        let payload = try toolPayload(reply)
        #expect(payload.provenance == .pageContent)
        let items = try #require(try data(payload)["turns"] as? [[String: Any]])
        let item = try #require(items.first)
        #expect(item["id"] as? String == request.id)
        #expect(item["state"] as? String == "received")
        #expect(fixture.browser.receivedSessionIDs == [sessionID])
        let provenance = try #require(item["field_provenance"] as? [String: String])
        #expect(provenance["context"] == "pageContent")
        #expect(provenance["answer"] == "agentAuthored")
        #expect(item["context_authorized_by"] as? String == "person")

        let answerReply = try await stdioReply(client, inbox: inbox, id: 3, method: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": request.id, "answer": "agent-answer-never-log"],
        ])
        let answer = try toolPayload(answerReply)
        #expect(answer.provenance == .agentAuthored)
        #expect(try data(answer)["answer"] as? String == "agent-answer-never-log")
        #expect(try data(answer)["context"] == nil)
        #expect(fixture.browser.answerCount == 1)
        let log = AuditLog.load(from: fixture.directory.appendingPathComponent("audit.jsonl"))
        let audit = try #require(log.entries.first { $0.tool == "person_turn" })
        #expect(audit.initiator == .person)
        #expect(audit.transport == .stdio)
        #expect(audit.argumentsDigest == PersonTurnWire.digest(request))
        let rawLog = try String(contentsOf: log.fileURL, encoding: .utf8)
        for secret in [request.context.text, request.context.url, request.question, "agent-answer-never-log"] {
            #expect(!rawLog.contains(secret))
        }
    }

    private struct HTTPReply { var status: Int; var sessionID: String?; var body: Data }

    @Test("wire batch cap reaches the model before any undelivered request is marked received")
    func cappedPullMarksOnlyReturnedRequests() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PersonTurnInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "person-turn-batch"))
        defer { client.close() }
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await stdioReply(client, inbox: inbox, id: 1, method: "initialize")
        let sessionID = try #require(fixture.reporter.opened.first?.id)
        fixture.browser.turns = (0..<15).map { _ in turn(sessionID: sessionID) }
        let reply = try await stdioReply(client, inbox: inbox, id: 2, method: "tools/call", params: [
            "name": "get_person_turns", "arguments": ["limit": 50],
        ])
        let payload = try toolPayload(reply)
        let returned = try #require(try data(payload)["turns"] as? [[String: Any]])
        #expect(returned.count == 6)
        #expect(fixture.browser.receivedLimits == [6])
        #expect(fixture.browser.turns.filter { $0.state == .received }.count == 6)
        #expect(fixture.browser.turns.filter { $0.state == .pending }.count == 9)
    }

    @Test("source quotes reach the handler and their URL comes from captured context, never agent input")
    func sourceQuotesUseCapturedURL() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PersonTurnInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "person-turn-source-quotes"))
        defer { client.close() }
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await stdioReply(client, inbox: inbox, id: 1, method: "initialize")
        let sessionID = try #require(fixture.reporter.opened.first?.id)
        let request = turn(sessionID: sessionID)
        fixture.browser.turns = [request]
        let invalid = try await stdioReply(client, inbox: inbox, id: 2, method: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": request.id, "answer": "Claim", "source_quotes": "[\"fabricated quote\"]"],
        ])
        #expect((invalid["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(fixture.browser.answerCount == 0)
        let reply = try await stdioReply(client, inbox: inbox, id: 3, method: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": request.id, "answer": "Claim",
                "source_quotes": "[\"private-page-excerpt\"]", "source_url": "https://agent-supplied.invalid"],
        ])
        let result = try toolPayload(reply)
        let payload = try data(result)
        #expect(result.provenance == .pageContent)
        #expect(payload["source_quotes"] as? [String] == ["private-page-excerpt"])
        #expect(payload["source_url"] as? String == request.context.url)
        #expect(!result.data.contains("agent-supplied.invalid"))
        #expect(payload["source_check"] as? String == "literal_excerpt_match_only")
        #expect(fixture.browser.answerCount == 1)
    }

    private func http(_ host: AgentSurfaceHost, id: Int = 1, method: String = "POST",
                      rpcMethod: String = "initialize", params: [String: Any] = [:], sessionID: String? = nil) async throws -> HTTPReply {
        let url = try #require(URL(string: "http://127.0.0.1:\(host.agentHTTPPort)/mcp"))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if method == "POST" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(try rpc(id, rpcMethod, params).utf8)
        }
        let (body, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        return HTTPReply(status: http.statusCode, sessionID: http.value(forHTTPHeaderField: "Mcp-Session-Id"), body: body)
    }

    /// HTTP rebuilds its server per request, so the advertised list can follow the **grant**: a verb
    /// that `request_permission` buys becomes visible on the next `tools/list`, and until then it is
    /// not offered at all.
    @Test("HTTP tools/list follows the session grant, including a later approval")
    func httpAdvertisedCatalogueFollowsTheGrant() async throws {
        let fixture = try fixture(http: true)
        defer {
            fixture.host.stop()
            try? FileManager.default.removeItem(at: fixture.directory)
        }
        let initialized = try await http(
            fixture.host,
            params: ["clientInfo": ["name": "Harness", "version": "1"]]
        )
        let sessionID = try #require(initialized.sessionID)

        let before = try await http(
            fixture.host, method: "POST", rpcMethod: "tools/list", sessionID: sessionID
        )
        let beforeBody = String(decoding: before.body, as: UTF8.self)
        #expect(!beforeBody.contains("fill_secret"),
                "an acting grant does not hold use:secret, so the tool cannot be called yet")

        fixture.browser.isPaused = false
        fixture.reporter.replies = [.approved]
        let asked = try await http(
            fixture.host, method: "POST", rpcMethod: "tools/call",
            params: ["name": "request_permission", "arguments": ["capability": "use:secret"]],
            sessionID: sessionID
        )
        let askedObject = try #require(try JSONSerialization.jsonObject(with: asked.body) as? [String: Any])
        let permission = try data(toolPayload(askedObject))
        #expect(permission["approved"] as? Bool == true, "\(permission)")

        let after = try await http(
            fixture.host, method: "POST", rpcMethod: "tools/list", sessionID: sessionID
        )
        let afterBody = String(decoding: after.body, as: UTF8.self)
        #expect(afterBody.contains("fill_secret"),
                "the approval must be visible on the next request, not a reconnect later")
    }

    @Test("HTTP sessions cannot pull or answer each other's turns, and deletion rejects late answers")
    func httpSessionIsolationAndTeardown() async throws {
        let fixture = try fixture(http: true)
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let initializedA = try await http(fixture.host, params: ["clientInfo": ["name": "First", "version": "1"]])
        let initializedB = try await http(fixture.host, params: ["clientInfo": ["name": "Second", "version": "1"]])
        let sessionA = try #require(initializedA.sessionID)
        let sessionB = try #require(initializedB.sessionID)
        let turnA = turn(sessionID: sessionA, text: "First person's excerpt")
        let turnB = turn(sessionID: sessionB, text: "Second person's excerpt")
        fixture.browser.turns = [turnA, turnB]
        fixture.host.personTurnQueued(turnA)
        fixture.host.personTurnQueued(turnB)
        let pulled = try await http(fixture.host, id: 2, rpcMethod: "tools/call", params: [
            "name": "get_person_turns", "arguments": ["session_id": sessionA, "include_answered": true],
        ], sessionID: sessionB)
        let pulledJSON = try #require(try JSONSerialization.jsonObject(with: pulled.body) as? [String: Any])
        let payload = try toolPayload(pulledJSON)
        #expect(!payload.data.contains(turnA.context.text))
        #expect(payload.data.contains(turnB.context.text))
        let wrong = try await http(fixture.host, id: 3, rpcMethod: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": turnA.id, "answer": "wrong-session-answer"],
        ], sessionID: sessionB)
        let wrongJSON = try #require(try JSONSerialization.jsonObject(with: wrong.body) as? [String: Any])
        #expect((wrongJSON["result"] as? [String: Any])?["isError"] as? Bool == true)
        #expect(fixture.browser.answerCount == 0)
        let ended = try await http(fixture.host, method: "DELETE", sessionID: sessionA)
        #expect(ended.status == 204)
        let late = try await http(fixture.host, id: 4, rpcMethod: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": turnA.id, "answer": "too late"],
        ], sessionID: sessionA)
        #expect(late.status == 404)
        #expect(fixture.browser.answerCount == 0)
        #expect(fixture.browser.turns.first { $0.id == turnA.id }?.state == .disconnected)
        let log = AuditLog.load(from: fixture.directory.appendingPathComponent("audit.jsonl"))
        #expect(log.entries.filter { $0.tool == "person_turn" }.allSatisfy { $0.initiator == .person && $0.transport == .http })
    }

    @Test("stdio teardown cancels pending context and the same session cannot answer later")
    func stdioTeardownRejectsLateAnswer() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PersonTurnInbox()
        let client = try UnixSocketListener.connect(path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "person-turn-disconnect"))
        defer { client.close() }
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await stdioReply(client, inbox: inbox, id: 1, method: "initialize")
        let sessionID = try #require(fixture.reporter.opened.first?.id)
        let request = turn(sessionID: sessionID)
        fixture.browser.turns = [request]
        #expect(fixture.host.disconnectAllAgentClients() == 1)
        do {
            _ = try fixture.host.call("answer_turn", arguments: ["turn_id": request.id, "answer": "too late"],
                transport: .stdio, sessionID: sessionID)
            Issue.record("A disconnected session must not answer a pending turn")
        } catch let error as ToolCallError { #expect(error == .sessionEnded) }
        #expect(fixture.browser.turns.first?.state == .disconnected)
        #expect(fixture.browser.answerCount == 0)
    }
}

@Suite("Person-turn provenance, validation and targeted notifications")
struct PersonTurnWireTests {
    @Test("six full-size turns with source quotes and revision targets fit the actual nested MCP response")
    func fullSizeEscapedBatchFitsTransport() throws {
        for pattern in ["\\", "\"", "\u{0001}", "\"\\\n\u{0001}🦀"] {
            func filled(_ bytes: Int) -> String {
                let count = bytes / pattern.utf8.count
                return String(repeating: pattern, count: count) + String(repeating: "x", count: bytes - count * pattern.utf8.count)
            }
            let turns = (0..<6).map { _ in
                PersonTurn(conversationID: "conversation_" + UUID().uuidString, sessionID: "as_" + UUID().uuidString,
                    question: filled(4096), context: PersonTurnContext(kind: .element,
                        tabID: SidebarItemID(rawValue: "si_" + UUID().uuidString), documentVersion: UInt64.max,
                        url: filled(8192), text: filled(8192), elementHandle: filled(512), role: filled(128)),
                    state: .answered, answer: filled(16_384),
                    sourceQuotes: Array(repeating: filled(1024), count: 4),
                    revision: PersonTurnRevision(previousTurnID: "pt_" + UUID().uuidString,
                        startUTF16: 0, lengthUTF16: 16_384, quote: filled(16_384)))
            }
            let result = ToolResult(tool: "get_person_turns", provenance: .pageContent, data: PersonTurnWire.requests(turns))
            let encoded = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
            let server = MCPServer(identity: .init(name: "wire-budget", version: "1", tools: true), tools: ToolCatalog.all) { _, _ in encoded }
            let channel = PersonTurnWireCapture()
            server.attach(channel)
            server.receive(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_person_turns","arguments":{"include_answered":true,"limit":50}}}"#, from: channel)
            let wire = try #require(channel.lines.first)
            #expect(wire.utf8.count + 1 < 4 * 1024 * 1024)
            let decoded = try MCPResponse.decode(wire)
            #expect(decoded.error == nil)
        }
    }

    @Test("the context digest changes with the excerpt and old audit rows default to agent initiation")
    func digestAndAuditCompatibility() throws {
        var turn = PersonTurn(conversationID: "thread", sessionID: "as_example", question: "Question",
            context: PersonTurnContext(kind: .selection, tabID: SidebarItemID(rawValue: "si_example"), documentVersion: 1,
                url: "https://example.test", text: "First excerpt"))
        let original = PersonTurnWire.digest(turn)
        turn.context.text = "Second excerpt"
        #expect(PersonTurnWire.digest(turn) != original)
        let old = #"{"timestamp":"2026-10-25T12:00:00Z","transport":"stdio","tool":"get_tab","argumentsDigest":"abc","targetIDs":[],"outcome":"allowed"}"#
        let decoded = try JSONDecoder().decode(AuditEntry.self, from: Data(old.utf8))
        #expect(decoded.initiator == .agent)
        let encoded = try JSONEncoder().encode(decoded)
        #expect(try JSONDecoder().decode(AuditEntry.self, from: encoded) == decoded)
    }

    @Test("person-turn schemas normalize defaults and bound IDs, limits and UTF-8 answer bytes")
    func validationBoundaries() {
        #expect(ToolCatalog.validate("get_person_turns", arguments: [:]) == .success(["include_answered": "false", "limit": "20"]))
        for limit in ["0", "51", "NaN"] {
            guard case .failure = ToolCatalog.validate("get_person_turns", arguments: ["limit": limit]) else {
                Issue.record("Invalid turn limit accepted"); continue
            }
        }
        let id = "pt_" + UUID().uuidString
        guard case .failure = ToolCatalog.validate("answer_turn", arguments: ["turn_id": id, "answer": String(repeating: "🦀", count: 4097)]) else {
            Issue.record("Answer exceeds 16 KiB"); return
        }
        guard case .failure = ToolCatalog.validate("answer_turn", arguments: ["turn_id": "pt_not-an-app-id", "answer": "text"]) else {
            Issue.record("Malformed turn ID accepted"); return
        }
        #expect(ToolCatalog.validate("answer_turn", arguments: ["turn_id": id, "answer": "  answer\n"]) ==
            .success(["turn_id": id, "answer": "  answer\n"]))
    }

    @Test("source quote schemas reject malformed, oversized and non-string quote arrays")
    func sourceQuoteValidation() throws {
        let id = "pt_" + UUID().uuidString
        for raw in ["", "{}", "[1]", "[\"\"]", "[true]", "[\"a\",\"b\",\"c\",\"d\",\"e\",\"f\"]"] {
            guard case .failure = ToolCatalog.validate("answer_turn", arguments: ["turn_id": id, "answer": "Claim", "source_quotes": raw]) else {
                Issue.record("Malformed quote array accepted"); continue
            }
        }
        for quotes in [[String(repeating: "🦀", count: 257)], Array(repeating: String(repeating: "x", count: 1024), count: 5)] {
            let raw = String(decoding: try JSONEncoder().encode(quotes), as: UTF8.self)
            guard case .failure = ToolCatalog.validate("answer_turn", arguments: ["turn_id": id, "answer": "Claim", "source_quotes": raw]) else {
                Issue.record("Quote byte bounds were ignored"); continue
            }
        }
    }

    @Test("local revision wire requests describe one replacement passage and label source text separately")
    func revisionWireContract() throws {
        let previousID = "pt_" + UUID().uuidString
        let turn = PersonTurn(conversationID: "conversation", sessionID: "session", question: "Shorten this passage",
            context: PersonTurnContext(kind: .selection, tabID: .mint(), documentVersion: 1,
                url: "https://captured.example/source", text: "Original evidence"),
            revision: PersonTurnRevision(previousTurnID: previousID, startUTF16: 2, lengthUTF16: 2, quote: "🦀"))
        let raw = PersonTurnWire.requests([turn])
        let object = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let turns = try #require(object["turns"] as? [[String: Any]])
        let item = try #require(turns.first)
        #expect(item["answer_mode"] as? String == "replace_passage")
        #expect(item["revision_of"] as? String == previousID)
        #expect(item["target_quote"] as? String == "🦀")
        #expect(item["start_utf16"] as? Int == 2)
        let labels = try #require(item["field_provenance"] as? [String: String])
        #expect(labels["context"] == "pageContent")
        #expect(labels["target_quote"] == "agentAuthored")
        #expect(labels["source_quotes"] == "pageContent")
    }

    @Test("targeted SSE delivery reaches only the selected session")
    func targetedSSE() async throws {
        func pair(_ label: String) throws -> (HTTPEventStream, Int32) {
            var descriptors: [Int32] = [-1, -1]
            try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
            var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
            _ = setsockopt(descriptors[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            let stream = HTTPEventStream(queue: DispatchQueue(label: label), heartbeat: 60, maxLifetime: 60)
            stream.attach(fd: descriptors[0])
            return (stream, descriptors[1])
        }
        let (first, peerA) = try pair("person-turn-sse-first")
        let (second, peerB) = try pair("person-turn-sse-second")
        defer { first.close(); second.close(); Darwin.close(peerA); Darwin.close(peerB) }
        let broadcaster = AgentEventBroadcaster()
        broadcaster.subscribe(sessionID: "as_first", stream: first)
        broadcaster.subscribe(sessionID: "as_second", stream: second)
        let id = "pt_" + UUID().uuidString
        let json = PersonTurnWire.notification(turnID: id)
        broadcaster.publish(notification: json, to: "as_first")
        let received = await Task.detached { () -> String in
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(peerA, &buffer, buffer.count)
            return count > 0 ? String(decoding: buffer.prefix(count), as: UTF8.self) : ""
        }.value
        let otherCount = await Task.detached { () -> Int in
            var buffer = [UInt8](repeating: 0, count: 4096)
            return Darwin.read(peerB, &buffer, buffer.count)
        }.value
        #expect(received.contains(id))
        #expect(otherCount < 0)
        #expect(!received.contains("context"))
    }
}
