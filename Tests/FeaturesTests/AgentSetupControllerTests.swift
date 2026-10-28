import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("Guided setup previews work without sending or replacing a draft")
struct AgentSetupControllerTests {
    private func harness(agentPage: Bool = false) -> (BrowserController, FakeEngineTab, SidebarItemID) {
        let personal = Profile(name: "Personal")
        let agent = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://page.example/setup"))))
        let space = Space(title: "Reading", profileID: agentPage ? agent.id : personal.id,
            unpinned: [item], content: [ContentPane(itemID: item.id)])
        let window = Window(spaces: [space], activeSpaceID: space.id)
        let controller = BrowserController(engine: FakeEngine(),
            workspace: Workspace(profiles: [personal, agent], windows: [window]), windowID: window.id)
        let tab = controller.ensureTab(for: item.id) as! FakeEngineTab
        tab.pageText = "A real page excerpt 🦀"
        controller.agentDidOpenSession(.init(id: "a", name: "Agent A", profileID: agent.id))
        controller.agentDidOpenSession(.init(id: "b", name: "Agent B", profileID: agent.id))
        controller.openCooperationControls()
        return (controller, tab, item.id)
    }

    @Test("preparing a first question previews the real page for the explicitly chosen recipient")
    func firstQuestionRequiresReview() async throws {
        let (c, tab, item) = harness()
        let pane = c.activePane?.id
        #expect(!c.hasAgentSetupConversation)
        await c.continueAgentSetup(sessionID: "b")
        #expect(c.personTurns.isPresented && !c.isCooperationPresented)
        #expect(c.personTurns.draftSessionID == "b")
        #expect(c.personTurns.draftContext?.tabID == item)
        #expect(c.personTurns.draftContext?.text == tab.pageText)
        #expect(c.personTurns.draftContext?.url == "https://page.example/setup")
        #expect(c.personTurns.requiresConsent && !c.personTurns.hasConsent)
        #expect(c.personTurns.composer.isEmpty && c.personTurns.turns.isEmpty)
        #expect(c.cooperation.sharedTabs.isEmpty && c.activePane?.id == pane)
        #expect(tab.requestedPageTextBudgets == [8_192])
    }

    @Test("setup also requires explicit excerpt consent on an agent-profile page")
    func agentPageRequiresReview() async {
        let (c, _, _) = harness(agentPage: true)
        await c.continueAgentSetup(sessionID: "a")
        #expect(c.personTurns.requiresConsent && !c.personTurns.hasConsent)
        #expect(c.personTurns.turns.isEmpty && c.cooperation.sharedTabs.isEmpty)
    }

    @Test("the first summary question uses a real capture and still waits for consent and sending")
    func summaryIsOnlyAPreview() async {
        let (c, tab, item) = harness()
        c.agentSetupClient = .codex
        await c.continueAgentSetup(sessionID: "b", starterQuestion: .summary)
        #expect(c.personTurns.draftContext?.tabID == item && c.personTurns.draftContext?.text == tab.pageText)
        #expect(c.personTurns.composer == AgentStarterQuestion.summary.text)
        #expect(!c.personTurns.hasConsent && c.personTurns.requiresConsent)
        #expect(c.personTurns.turns.isEmpty && c.cooperation.sharedTabs.isEmpty)
        #expect(c.personTurns.draftSessionID == "b")
    }

    @Test("changing the instruction client invalidates a pending preview without changing the draft")
    func newerClientChoiceWins() async {
        let (c, tab, _) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await c.continueAgentSetup(sessionID: "a", starterQuestion: .summary) }
        while pending == nil { await Task.yield() }
        c.agentSetupClient = .cursor
        pending?.resume(returning: .init(text: "Late source", isTruncated: false))
        await read.value
        #expect(c.isCooperationPresented && c.personTurns.draftContext == nil)
        #expect(c.personTurns.composer.isEmpty && c.personTurns.turns.isEmpty)
        c.isCooperationPresented = false
        c.openCooperationControls()
        #expect(c.agentSetupClient == .cursor)
    }

    @Test("setup assigns an unaddressed draft once without duplicating its conversation")
    func unaddressedDraftUsesExplicitSetupChoice() async {
        let (c, tab, item) = harness()
        c.personTurns.prepare(context: .init(kind: .selection, tabID: item, documentVersion: 4,
            url: "https://captured.example/earlier", text: "Earlier selected source"),
            requiresConsent: true, sessionID: nil)
        c.personTurns.composer = "Keep my exact question 🦀"
        c.personTurns.hasConsent = true
        c.personTurns.isPresented = false
        let id = c.personTurns.activeConversationID
        let context = c.personTurns.draftContext
        let focus = c.personTurns.composerFocusRequest
        await c.continueAgentSetup(sessionID: "b", starterQuestion: .summary)
        #expect(c.personTurns.isPresented && !c.isCooperationPresented)
        #expect(c.personTurns.activeConversationID == id && c.personTurns.draftSessionID == "b")
        #expect(c.personTurns.conversationSummaries.count == 1)
        #expect(c.personTurns.composer == "Keep my exact question 🦀")
        #expect(c.personTurns.draftContext == context && !c.personTurns.hasConsent)
        #expect(c.personTurns.composerFocusRequest == focus)
        #expect(tab.requestedPageTextBudgets.isEmpty && c.personTurns.turns.isEmpty)
    }

    @Test("setup cannot retarget a saved revision to its newly selected connection")
    func revisionRecipientStaysLocked() async throws {
        let (c, _, item) = harness()
        c.personTurns.prepare(context: .init(kind: .selection, tabID: item, documentVersion: 0,
            url: "https://page.example/setup", text: "A source"), requiresConsent: true, sessionID: "a")
        c.personTurns.composer = "Explain"
        c.personTurns.hasConsent = true
        c.sendPersonTurn()
        let request = try #require(c.personTurns.turns.first)
        let answered = try c.agentAnswerPersonTurn(sessionID: "a", turnID: request.id, answer: "Original answer")
        try c.personTurns.revise(turn: answered, startUTF16: 0, lengthUTF16: 8)
        c.personTurns.composer = "Revise this passage"
        c.personTurns.hasConsent = true
        c.personTurns.isPresented = false
        let id = c.personTurns.activeConversationID
        let revision = c.personTurns.draftRevision
        await c.continueAgentSetup(sessionID: "b", starterQuestion: .summary)
        #expect(c.personTurns.activeConversationID == id && c.personTurns.draftRevision == revision)
        #expect(c.personTurns.draftSessionID == "a" && c.personTurns.hasConsent)
        #expect(c.personTurns.composer == "Revise this passage")
        #expect(c.personTurns.turns.count == 1 && c.cooperation.sharedTabs.isEmpty)
    }

    @Test("setup preserves an explicitly addressed unsent conversation")
    func addressedDraftKeepsRecipient() async {
        let (c, _, item) = harness()
        c.personTurns.prepare(context: .init(kind: .selection, tabID: item, documentVersion: 0,
            url: "https://page.example/setup", text: "A source"), requiresConsent: true, sessionID: "a")
        c.personTurns.composer = "For agent A"
        c.personTurns.hasConsent = true
        let id = c.personTurns.activeConversationID
        await c.continueAgentSetup(sessionID: "b")
        #expect(c.personTurns.activeConversationID == id && c.personTurns.draftSessionID == "a")
        #expect(c.personTurns.composer == "For agent A" && c.personTurns.hasConsent)
        #expect(c.personTurns.conversationSummaries.count == 1)
    }

    @Test("a dismissed and reopened setup invalidates an earlier asynchronous preview")
    func reopenedSetupDoesNotAcceptAnOlderPreview() async {
        let (c, tab, _) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await c.continueAgentSetup(sessionID: "a") }
        while pending == nil { await Task.yield() }
        c.isCooperationPresented = false
        c.openCooperationControls()
        pending?.resume(returning: .init(text: "A late excerpt", isTruncated: false))
        await read.value
        #expect(c.isCooperationPresented && !c.personTurns.isPresented)
        #expect(c.personTurns.draftContext == nil && c.personTurns.turns.isEmpty)
        #expect(c.personTurns.composerFocusRequest == 0)
    }

    @Test("changing setup recipient can cancel the outstanding read without preparing a draft")
    func cancelledReadDoesNotPresent() async {
        let (c, tab, _) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await c.continueAgentSetup(sessionID: "a") }
        while pending == nil { await Task.yield() }
        read.cancel()
        pending?.resume(returning: .init(text: "The previous recipient's excerpt", isTruncated: false))
        await read.value
        #expect(c.isCooperationPresented && !c.personTurns.isPresented)
        #expect(c.personTurns.draftContext == nil && c.personTurns.composerFocusRequest == 0)
    }

    @Test("disconnect during a preview retains setup and never chooses a replacement session")
    func disconnectedRecipientIsNotReplaced() async {
        let (c, tab, _) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await c.continueAgentSetup(sessionID: "a") }
        while pending == nil { await Task.yield() }
        c.agentDidCloseSession(id: "a")
        pending?.resume(returning: .init(text: "A late excerpt", isTruncated: false))
        await read.value
        #expect(c.isCooperationPresented && !c.personTurns.isPresented)
        #expect(c.personTurns.draftSessionID == nil && c.personTurns.turns.isEmpty)
        #expect(c.cooperationMessage?.contains("disconnected") == true)
    }

    @Test("page changes and empty reads leave setup open with a useful next step")
    func unreadablePageDoesNotCreateContext() async {
        let (c, tab, _) = harness()
        tab.pageText = " \n "
        await c.continueAgentSetup(sessionID: "a")
        #expect(c.isCooperationPresented && !c.personTurns.isPresented)
        #expect(c.personTurns.draftContext == nil)
        #expect(c.cooperationMessage?.contains("Select an excerpt") == true)
        tab.pageTextRead = {
            tab.documentVersion += 1
            return .init(text: "A page that changed while reading", isTruncated: false)
        }
        await c.continueAgentSetup(sessionID: "a")
        #expect(c.isCooperationPresented && c.personTurns.draftContext == nil)
    }

    @Test("new editor input wins over a late setup excerpt")
    func newerQuestionWins() async {
        let (c, tab, _) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await c.continueAgentSetup(sessionID: "a") }
        while pending == nil { await Task.yield() }
        c.personTurns.composer = "My newer draft"
        let id = c.personTurns.activeConversationID
        pending?.resume(returning: .init(text: "A late excerpt", isTruncated: false))
        await read.value
        #expect(c.isCooperationPresented && !c.personTurns.isPresented)
        #expect(c.personTurns.activeConversationID == id && c.personTurns.composer == "My newer draft")
        #expect(c.personTurns.draftContext == nil && c.personTurns.composerFocusRequest == 0)
    }

    @Test("agent events change readiness without presenting setup or a conversation")
    func observationsArePassive() throws {
        let (c, _, item) = harness()
        c.personTurns.prepare(context: .init(kind: .selection, tabID: item, documentVersion: 0,
            url: "https://page.example/setup", text: "A source"), requiresConsent: true, sessionID: "a")
        c.personTurns.composer = "Explain"
        c.personTurns.hasConsent = true
        c.sendPersonTurn()
        c.isCooperationPresented = false
        c.closeAgentWorkPanel()
        let id = c.personTurns.activeConversationID
        let focus = c.personTurns.composerFocusRequest
        let request = try #require(c.agentGetPersonTurns(sessionID: "a", includeAnswered: false, limit: 20).first)
        _ = try c.agentAnswerPersonTurn(sessionID: "a", turnID: request.id, answer: "A first reply")
        #expect(c.agentReadiness.status(sessionID: "a").hasAnswered)
        #expect(!c.isCooperationPresented && !c.personTurns.isPresented)
        #expect(c.personTurns.activeConversationID == id && c.personTurns.composerFocusRequest == focus)
        #expect(c.cooperation.sharedTabs.isEmpty)
    }
}
