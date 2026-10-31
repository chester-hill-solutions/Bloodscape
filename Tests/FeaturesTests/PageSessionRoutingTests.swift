import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// WS-H H3: one transport serves one page at a time, and moving between pages never mixes or loses
/// their threads. The host calls these methods for `select_page_session`, `get_person_turns` and
/// `answer_turn`.
@MainActor
@Suite("Agent page-session routing")
struct PageSessionRoutingTests {

    private struct Harness {
        var controller: BrowserController
        var sessionID: String
        var tabA: SidebarItemID
        var tabB: SidebarItemID
        var pageA: PageSession
        var pageB: PageSession
    }

    private func makeHarness() throws -> Harness {
        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine,
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        let agentSpace = try #require(controller.agentSpaceID)
        let agentProfile = try #require(controller.workspace.space(agentSpace)?.profileID)
        let sessionID = "as_page_routing"
        controller.agentActivity.agentDidOpenSession(
            AgentSessionInfo(id: sessionID, name: "Routing test", profileID: agentProfile)
        )
        controller.personTurns.draftSessionID = sessionID

        let tabA = try controller.agentOpenTab(url: URL(string: "https://a.example/one"), spaceID: nil)
        let tabB = try controller.agentOpenTab(url: URL(string: "https://b.example/two"), spaceID: nil)
        let pageA = try #require(controller.ensurePageSession(for: tabA))
        let pageB = try #require(controller.ensurePageSession(for: tabB))
        return Harness(
            controller: controller, sessionID: sessionID,
            tabA: tabA, tabB: tabB, pageA: pageA, pageB: pageB
        )
    }

    private func ask(
        _ harness: Harness,
        tab: SidebarItemID,
        conversation: String,
        question: String
    ) {
        let context = PersonTurnContext(
            kind: .page, tabID: tab, documentVersion: 1,
            url: "https://example.test/\(tab.rawValue)", text: "page text for \(question)"
        )
        #expect(harness.controller.personTurns.prepare(
            context: context, requiresConsent: false,
            sessionID: harness.sessionID, conversationID: conversation
        ))
        harness.controller.personTurns.composer = question
        harness.controller.personTurns.hasConsent = true
        harness.controller.sendPersonTurn()
    }

    @Test("without a selected page session the page-scoped read refuses noPageSession")
    func noPageSessionIsExplicit() throws {
        let harness = try makeHarness()
        #expect(harness.controller.agentCurrentPageSession(sessionID: harness.sessionID) == nil)
        do {
            _ = try harness.controller.agentRequirePageSession(sessionID: harness.sessionID)
            Issue.record("expected noPageSession")
        } catch let error as AgentPageSessionError {
            #expect(error == .noPageSession)
        }
    }

    @Test("one transport serves two pages without losing either thread")
    func oneTransportServesTwoPages() throws {
        let harness = try makeHarness()
        ask(harness, tab: harness.tabA, conversation: harness.pageA.conversationID, question: "Question A")
        ask(harness, tab: harness.tabB, conversation: harness.pageB.conversationID, question: "Question B")

        let selectedA = try harness.controller.agentSelectPageSession(
            sessionID: harness.sessionID, identifier: harness.tabA.rawValue
        )
        #expect(selectedA.pageSessionID == harness.pageA.id)
        #expect(selectedA.tabID == harness.tabA)

        let turnsA = try harness.controller.agentGetPersonTurns(
            sessionID: harness.sessionID, pageSessionID: harness.pageA.id,
            includeAnswered: true, limit: 10
        )
        #expect(turnsA.map(\.question) == ["Question A"])

        let selectedB = try harness.controller.agentSelectPageSession(
            sessionID: harness.sessionID, identifier: harness.pageB.id.rawValue
        )
        #expect(selectedB.pageSessionID == harness.pageB.id)
        let turnsB = try harness.controller.agentGetPersonTurns(
            sessionID: harness.sessionID, pageSessionID: harness.pageB.id,
            includeAnswered: true, limit: 10
        )
        #expect(turnsB.map(\.question) == ["Question B"])

        // Back to A: the thread is intact, and still contains only A's question.
        _ = try harness.controller.agentSelectPageSession(
            sessionID: harness.sessionID, identifier: harness.tabA.rawValue
        )
        let againA = try harness.controller.agentGetPersonTurns(
            sessionID: harness.sessionID, pageSessionID: harness.pageA.id,
            includeAnswered: true, limit: 10
        )
        #expect(againA.map(\.question) == ["Question A"])
        #expect(againA.first?.conversationID == harness.pageA.conversationID)
    }

    @Test("answering another page's turn is refused, and the correct page's turn is accepted")
    func answerIsScopedToThePage() throws {
        let harness = try makeHarness()
        ask(harness, tab: harness.tabA, conversation: harness.pageA.conversationID, question: "Question A")
        _ = try harness.controller.agentSelectPageSession(
            sessionID: harness.sessionID, identifier: harness.pageA.id.rawValue
        )
        let turnA = try #require(try harness.controller.agentGetPersonTurns(
            sessionID: harness.sessionID, pageSessionID: harness.pageA.id,
            includeAnswered: false, limit: 10
        ).first)

        _ = try harness.controller.agentSelectPageSession(
            sessionID: harness.sessionID, identifier: harness.pageB.id.rawValue
        )
        do {
            _ = try harness.controller.agentAnswerPersonTurn(
                sessionID: harness.sessionID, pageSessionID: harness.pageB.id,
                turnID: turnA.id, answer: "Wrong page", sourceQuotes: []
            )
            Issue.record("expected wrongConversation")
        } catch let error as PersonTurnError {
            #expect(error == .wrongConversation)
        }

        _ = try harness.controller.agentSelectPageSession(
            sessionID: harness.sessionID, identifier: harness.pageA.id.rawValue
        )
        let answered = try harness.controller.agentAnswerPersonTurn(
            sessionID: harness.sessionID, pageSessionID: harness.pageA.id,
            turnID: turnA.id, answer: "Answer A", sourceQuotes: []
        )
        #expect(answered.answer == "Answer A")
        #expect(answered.state == .answered)
    }

    @Test("a tab outside the agent's reach cannot be selected")
    func refusesAForeignTab() throws {
        let harness = try makeHarness()
        // The active pane is still the person's own tab; the agent opened its two in its own space.
        let personal = try #require(harness.controller.activePane?.itemID)
        do {
            _ = try harness.controller.agentSelectPageSession(
                sessionID: harness.sessionID, identifier: personal.rawValue
            )
            Issue.record("expected foreignTab")
        } catch let error as AgentPageSessionError {
            #expect(error == .foreignTab(personal))
        }
    }
    @Test("a consented personal excerpt opens only its addressed chat, without live page access")
    func addressedExcerptDoesNotGrantPageAccess() async throws {
        let harness = try makeHarness()
        let c = harness.controller
        let personal = try #require(c.activeItem?.id)
        let page = try #require(c.ensurePageSession(for: personal))
        let context = PersonTurnContext(kind: .selection, tabID: personal, documentVersion: 1,
            url: "https://sent.example/excerpt", text: "Explicitly sent words")
        #expect(c.personTurns.prepare(context: context, requiresConsent: true,
            sessionID: harness.sessionID, conversationID: page.conversationID))
        c.personTurns.composer = "Explain this excerpt"
        c.sendPersonTurn()
        #expect(c.personTurns.turns.isEmpty, "An unconsented draft creates no request authority")
        #expect(throws: AgentPageSessionError.self) {
            try c.agentSelectPageSession(sessionID: harness.sessionID, identifier: "pt_unsent")
        }
        c.personTurns.hasConsent = true
        c.sendPersonTurn()
        let turn = try #require(c.personTurns.turns.last)
        c.navigate(itemID: personal, to: URL(string: "https://private-next.example/secret")!)
        let selected = try c.agentSelectPageSession(sessionID: harness.sessionID, identifier: turn.id)
        #expect(selected.pageSessionID == page.id)
        #expect(selected.url == context.url)
        #expect(selected.title == "Shared excerpt")
        #expect(c.agentCurrentPageSession(sessionID: harness.sessionID)?.url == context.url)
        #expect(throws: AgentPageSessionError.self) {
            try c.agentSelectPageSession(sessionID: harness.sessionID, identifier: personal.rawValue)
        }
        do {
            _ = try await c.agentPageText(itemID: personal, maxBytes: 100, timeout: .seconds(1))
            Issue.record("Chat selection granted live page reading")
        } catch let error as AgentPageReadError {
            #expect(error == .foreignItem(personal))
        } catch { Issue.record("Unexpected page-read refusal: \(error)") }
        do {
            _ = try await c.agentClick(itemID: personal, handle: "eh_1", clickCount: 1)
            Issue.record("Chat selection granted page control")
        } catch let error as AgentPageActionError {
            #expect(error == .foreignItem(personal))
        } catch { Issue.record("Unexpected page-action refusal: \(error)") }
        let turns = try c.agentGetPersonTurns(sessionID: harness.sessionID, pageSessionID: page.id,
            includeAnswered: false, limit: 10)
        #expect(turns.map(\.id) == [turn.id])
        _ = try c.agentAnswerPersonTurn(sessionID: harness.sessionID, pageSessionID: page.id,
            turnID: turn.id, answer: "An excerpt answer", sourceQuotes: [])
        #expect(c.cooperation.sharedTabs.isEmpty)
    }

    @Test("request selection refuses other recipients, unknown requests and cancelled requests")
    func requestSelectionIsRecipientScopedAndRevocable() throws {
        let harness = try makeHarness()
        let c = harness.controller
        let personal = try #require(c.activeItem?.id)
        let page = try #require(c.ensurePageSession(for: personal))
        ask(harness, tab: personal, conversation: page.conversationID, question: "Only my recipient")
        let turn = try #require(c.personTurns.turns.last)
        let profile = try #require(c.workspace.agentProfileID)
        c.agentDidOpenSession(.init(id: "another-session", name: "Other", profileID: profile))
        #expect(throws: AgentPageSessionError.self) {
            try c.agentSelectPageSession(sessionID: "another-session", identifier: turn.id)
        }
        #expect(c.agentCurrentPageSession(sessionID: "another-session") == nil)
        _ = try c.agentSelectPageSession(sessionID: harness.sessionID, identifier: turn.id)
        c.personTurns.cancel(id: turn.id)
        #expect(throws: AgentPageSessionError.self) {
            try c.agentSelectPageSession(sessionID: harness.sessionID, identifier: turn.id)
        }
        #expect(c.agentCurrentPageSession(sessionID: harness.sessionID) == nil)
        ask(harness, tab: personal, conversation: page.conversationID, question: "Expires before selection")
        let expiring = try #require(c.personTurns.turns.last)
        c.personTurns.expire(now: Date().addingTimeInterval(PersonTurnModel.timeout + 1))
        #expect(throws: AgentPageSessionError.self) {
            try c.agentSelectPageSession(sessionID: harness.sessionID, identifier: expiring.id)
        }
        #expect(c.cooperation.sharedTabs.isEmpty)
    }

    @Test("private requests grant only their sent excerpt; tab selection remains refused")
    func privateRequestIsConversationOnly() throws {
        let personal = Profile(name: "Private", isIncognito: true)
        let agent = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://private.example"))))
        let space = Space(title: "Private", profileID: personal.id, unpinned: [item],
            content: [ContentPane(itemID: item.id)])
        let window = Window(spaces: [space, Space(title: "Agent", profileID: agent.id)], activeSpaceID: space.id)
        let c = BrowserController(engine: FakeEngine(),
            workspace: Workspace(profiles: [personal, agent], windows: [window]), windowID: window.id)
        c.agentDidOpenSession(.init(id: "private-recipient", name: "Recipient", profileID: agent.id))
        let page = try #require(c.ensurePageSession(for: item.id))
        let context = PersonTurnContext(kind: .selection, tabID: item.id, documentVersion: 1,
            url: "https://private.example", text: "Private sent excerpt", isPrivate: true)
        #expect(c.personTurns.prepare(context: context, requiresConsent: true,
            sessionID: "private-recipient", conversationID: page.conversationID))
        c.personTurns.composer = "Explain the sent words"
        c.personTurns.hasConsent = true
        c.sendPersonTurn()
        let turn = try #require(c.personTurns.turns.last)
        let selected = try c.agentSelectPageSession(sessionID: "private-recipient", identifier: turn.id)
        #expect(selected.isPrivate && selected.url == context.url)
        #expect(throws: AgentPageSessionError.self) {
            try c.agentSelectPageSession(sessionID: "private-recipient", identifier: item.id.rawValue)
        }
        #expect(c.cooperation.sharedTabs.isEmpty)
        #expect(c.personTurns.savedConversationIDs.isEmpty)
    }

}
