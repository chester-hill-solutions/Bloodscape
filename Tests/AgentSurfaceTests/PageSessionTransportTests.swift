import BaseKit
import EngineBridge
import Foundation
import Testing

#if canImport(Darwin)
import Darwin
#endif

@testable import AgentSurface

private final class PageTurnInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

/// A browser double with page sessions, so the host's page routing can be driven over the real
/// stdio transport. The controller's own routing is covered by `PageSessionRoutingTests`; this
/// pins the wire contract: select, read only that page, refuse without a selection, and refuse an
/// answer for another page.
@MainActor
private final class PageBrowser: AgentActionPerforming, AgentPersonTurnHandling, AgentPageSessionRouting {
    var pages: [PageSessionID: PageSession] = [:]
    var turns: [PersonTurn] = []
    var selected: [String: PageSessionID] = [:]

    func agentSelectPageSession(sessionID: String, identifier: String) throws -> AgentPageSessionSummary {
        let page: PageSession
        if identifier.hasPrefix("pt_") {
            guard let turn = turns.first(where: { $0.id == identifier && $0.sessionID == sessionID }),
                  let found = pages.values.first(where: { $0.conversationID == turn.conversationID }) else {
                throw AgentPageSessionError.unknownIdentifier(identifier)
            }
            page = found
        } else if identifier.hasPrefix("ps_") {
            let id = PageSessionID(rawValue: identifier)
            guard let found = pages[id] else { throw AgentPageSessionError.unknownPageSession(id) }
            page = found
        } else if identifier.hasPrefix("si_") {
            let tab = SidebarItemID(rawValue: identifier)
            guard let found = pages.values.first(where: { $0.tabID == tab }) else {
                throw AgentPageSessionError.unknownTab(tab)
            }
            page = found
        } else {
            throw AgentPageSessionError.unknownIdentifier(identifier)
        }
        selected[sessionID] = page.id
        return summary(page)
    }

    func agentCurrentPageSession(sessionID: String) -> AgentPageSessionSummary? {
        guard let id = selected[sessionID], let page = pages[id] else { return nil }
        return summary(page)
    }

    func agentRequirePageSession(sessionID: String) throws -> AgentPageSessionSummary {
        guard let page = agentCurrentPageSession(sessionID: sessionID) else {
            throw AgentPageSessionError.noPageSession
        }
        return page
    }

    private func summary(_ page: PageSession) -> AgentPageSessionSummary {
        AgentPageSessionSummary(
            pageSessionID: page.id, tabID: page.tabID, profileID: page.profileID,
            url: "https://example.test/\(page.tabID.rawValue)", title: page.tabID.rawValue
        )
    }

    func agentGetPersonTurns(sessionID: String, includeAnswered: Bool, limit: Int) throws -> [PersonTurn] {
        try agentGetPersonTurns(sessionID: sessionID, pageSessionID: selected[sessionID] ?? PageSessionID(rawValue: "ps_none"),
                                includeAnswered: includeAnswered, limit: limit)
    }

    func agentGetPersonTurns(
        sessionID: String,
        pageSessionID: PageSessionID,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn] {
        guard let page = pages[pageSessionID], selected[sessionID] == pageSessionID else {
            throw PersonTurnError.noPageSession
        }
        return Array(turns.filter {
            $0.sessionID == sessionID && $0.conversationID == page.conversationID
                && (includeAnswered || [.pending, .received].contains($0.state))
        }.prefix(limit))
    }

    func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String) throws -> PersonTurn {
        try agentAnswerPersonTurn(sessionID: sessionID, turnID: turnID, answer: answer, sourceQuotes: [])
    }

    func agentAnswerPersonTurn(
        sessionID: String,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        try agentAnswerPersonTurn(
            sessionID: sessionID, pageSessionID: selected[sessionID] ?? PageSessionID(rawValue: "ps_none"),
            turnID: turnID, answer: answer, sourceQuotes: sourceQuotes
        )
    }

    func agentAnswerPersonTurn(
        sessionID: String,
        pageSessionID: PageSessionID,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        guard let page = pages[pageSessionID], selected[sessionID] == pageSessionID else {
            throw PersonTurnError.noPageSession
        }
        guard let index = turns.firstIndex(where: { $0.id == turnID }) else { throw PersonTurnError.unknownTurn }
        guard turns[index].sessionID == sessionID else { throw PersonTurnError.foreignSession }
        guard turns[index].conversationID == page.conversationID else { throw PersonTurnError.wrongConversation }
        turns[index].state = .answered
        turns[index].answer = answer
        return turns[index]
    }

    // MARK: AgentActionPerforming — unused by this test.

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

@MainActor
@Suite("Page-session routing over stdio")
struct PageSessionTransportTests {
    private final class Reporter: AgentActivityReporting, @unchecked Sendable {
        var opened: [AgentSessionInfo] = []
        func agentDidOpenSession(_ session: AgentSessionInfo) { opened.append(session) }
        func agentDidCloseSession(id: String) {}
        func agentDidBegin(_ action: AgentInFlightAction) {}
        func agentDidEnd(_ entry: AgentActivityEntry) {}
        func agentDidReportStatus(_ status: AgentStatusUpdate) {}
        func agentRequests(_ request: AgentRequest) async -> AgentRequestReply { .cancelled }
    }

    private struct Fixture {
        var browser: PageBrowser
        var host: AgentSurfaceHost
        var reporter: Reporter
        var directory: URL
    }

    private func fixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("page-routing-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        workspace.profiles.append(Profile(name: "Agent", isIncognito: true, isAgentProfile: true))
        let state = AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: directory.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: directory.appendingPathComponent("downloads.json")),
            activeWindowID: workspace.windows[0].id
        )
        let browser = PageBrowser()
        let reporter = Reporter()
        let host = AgentSurfaceHost(
            configuration: .init(
                supportDirectory: directory,
                socketPath: directory.appendingPathComponent("agent.sock").path,
                waitForCDPPort: false,
                agentHTTPEnabled: false,
                agentHTTPToken: nil
            ),
            stateProvider: { state },
            actionPerformer: browser
        )
        host.activityReporter = reporter
        host.start()
        return Fixture(browser: browser, host: host, reporter: reporter, directory: directory)
    }

    /// A **hang detector**, not a latency budget.
    ///
    /// A real listener answers in milliseconds and the whole test has been measured at six seconds
    /// under a full parallel `check.sh`, because this suite shares the main actor and the socket
    /// queue with every other `@MainActor` suite. A three-second bound therefore measured the
    /// scheduler, not the behaviour — the failure this replaces (`FN14-5`,
    /// `.plan/orchestration-pipeline.md`). Sixty seconds is far past any real answer and still short
    /// enough that a wedged listener fails the run rather than hanging it.
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(60))
        while !predicate(), clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(predicate(), "a wedged listener: the reply never arrived")
    }

    private func rpc(_ id: Int, _ method: String, _ params: [String: Any] = [:]) throws -> String {
        String(decoding: try JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        ), as: UTF8.self)
    }

    private func reply(
        _ client: UnixSocketChannel, inbox: PageTurnInbox, id: Int,
        method: String, params: [String: Any] = [:]
    ) async throws -> [String: Any] {
        client.send(try rpc(id, method, params))
        try await waitUntil {
            inbox.snapshot().contains { line in
                (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? Int == id
            }
        }
        let line = try #require(inbox.snapshot().first { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? Int == id
        })
        return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }

    private func toolText(_ reply: [String: Any]) throws -> String {
        let result = try #require(reply["result"] as? [String: Any])
        let content = try #require(result["content"] as? [[String: Any]])
        return try #require(content.first?["text"] as? String)
    }

    private func turn(sessionID: String, conversation: String, question: String, tab: SidebarItemID) -> PersonTurn {
        PersonTurn(
            conversationID: conversation, sessionID: sessionID, question: question,
            context: PersonTurnContext(
                kind: .page, tabID: tab, documentVersion: 1,
                url: "https://example.test/\(tab.rawValue)", text: "page text"
            )
        )
    }

    @Test("one transport selects A, then B, and each read sees only its own page")
    func oneTransportServesTwoPages() async throws {
        let fixture = try fixture()
        defer { fixture.host.stop(); try? FileManager.default.removeItem(at: fixture.directory) }
        let inbox = PageTurnInbox()
        let client = try UnixSocketListener.connect(
            path: fixture.directory.appendingPathComponent("agent.sock").path,
            queue: DispatchQueue(label: "page-routing-stdio")
        )
        defer { client.close() }
        // `onLine` runs on the channel's own queue, not this suite's actor: a plain closure here
        // would inherit MainActor isolation and the runtime would trap the moment the channel
        // invoked it. `@Sendable` detaches it, and the inbox is lock-protected, which is what the
        // capture check wants. See the contract on `UnixSocketChannel.onLine`.
        client.onLine = { @Sendable line in inbox.append(line) }
        _ = try await reply(client, inbox: inbox, id: 1, method: "initialize",
                            params: ["clientInfo": ["name": "Page client", "version": "1"]])
        let sessionID = try #require(fixture.reporter.opened.first?.id)

        let tabA = SidebarItemID(rawValue: "si_page_a")
        let tabB = SidebarItemID(rawValue: "si_page_b")
        let pageA = PageSession(tabID: tabA, profileID: .mint(), conversationID: "conversation-a")
        let pageB = PageSession(tabID: tabB, profileID: .mint(), conversationID: "conversation-b")
        fixture.browser.pages[pageA.id] = pageA
        fixture.browser.pages[pageB.id] = pageB
        fixture.browser.turns = [
            turn(sessionID: sessionID, conversation: "conversation-a", question: "Question A", tab: tabA),
            turn(sessionID: sessionID, conversation: "conversation-b", question: "Question B", tab: tabB),
        ]

        // No selection yet: the page-scoped read refuses explicitly.
        let refused = try await reply(client, inbox: inbox, id: 2, method: "tools/call", params: [
            "name": "get_person_turns", "arguments": [:],
        ])
        #expect(refused["error"] == nil)
        #expect(try toolText(refused).contains("No page session is selected"))

        let selectedA = try await reply(client, inbox: inbox, id: 3, method: "tools/call", params: [
            "name": "select_page_session", "arguments": ["tab_id": tabA.rawValue],
        ])
        #expect(try toolText(selectedA).contains(pageA.id.rawValue))

        let readA = try await reply(client, inbox: inbox, id: 4, method: "tools/call", params: [
            "name": "get_person_turns", "arguments": ["include_answered": "true"],
        ])
        let textA = try toolText(readA)
        #expect(textA.contains("Question A"))
        #expect(!textA.contains("Question B"))

        let addressedB = try #require(fixture.browser.turns.first { $0.question == "Question B" })
        let selectedB = try await reply(client, inbox: inbox, id: 5, method: "tools/call", params: [
            "name": "select_page_session", "arguments": ["turn_id": addressedB.id],
        ])
        #expect(try toolText(selectedB).contains(pageB.id.rawValue))

        let readB = try await reply(client, inbox: inbox, id: 6, method: "tools/call", params: [
            "name": "get_person_turns", "arguments": ["include_answered": "true"],
        ])
        let textB = try toolText(readB)
        #expect(textB.contains("Question B"))
        #expect(!textB.contains("Question A"))

        // Back to A: the thread is intact, and answering B's turn from A is refused.
        _ = try await reply(client, inbox: inbox, id: 7, method: "tools/call", params: [
            "name": "select_page_session", "arguments": ["page_session_id": pageA.id.rawValue],
        ])
        let backA = try await reply(client, inbox: inbox, id: 8, method: "tools/call", params: [
            "name": "get_person_turns", "arguments": ["include_answered": "true"],
        ])
        #expect(try toolText(backA).contains("Question A"))

        let turnB = try #require(fixture.browser.turns.first { $0.question == "Question B" })
        let wrong = try await reply(client, inbox: inbox, id: 9, method: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": turnB.id, "answer": "wrong page"],
        ])
        #expect(try toolText(wrong).contains("another page's chat"))

        let turnA = try #require(fixture.browser.turns.first { $0.question == "Question A" })
        let right = try await reply(client, inbox: inbox, id: 10, method: "tools/call", params: [
            "name": "answer_turn", "arguments": ["turn_id": turnA.id, "answer": "answer A"],
        ])
        #expect(try toolText(right).contains("answer A"))
    }
}
