import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("Page requests preserve the person's browser context")
struct BrowserPersonTurnTests {
    private func harness(privatePage: Bool = false) -> (BrowserController, FakeEngineTab, SidebarItemID) {
        let personal = Profile(name: privatePage ? "Private" : "Personal", isIncognito: privatePage)
        let agent = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://page.example/article"))))
        let space = Space(title: "Reading", profileID: personal.id, unpinned: [item],
                          content: [ContentPane(itemID: item.id)])
        let agentSpace = Space(title: "Agent", profileID: agent.id)
        let window = Window(spaces: [space, agentSpace], activeSpaceID: space.id)
        let controller = BrowserController(engine: FakeEngine(),
            workspace: Workspace(profiles: [personal, agent], windows: [window]), windowID: window.id)
        let tab = controller.ensureTab(for: item.id) as! FakeEngineTab
        controller.agentDidOpenSession(.init(id: "a", name: "Agent A", profileID: agent.id))
        controller.agentDidOpenSession(.init(id: "b", name: "Agent B", profileID: agent.id))
        controller.engineTab(tab, didChangeSelection: .init(text: "A selected paragraph 🦀",
            box: .init(x: 12, y: 20, width: 160, height: 24)))
        return (controller, tab, item.id)
    }

    @Test("selection asks preview context and require consent without sharing the personal tab")
    func selectionPreview() throws {
        let (controller, _, itemID) = harness()
        controller.askAboutSelection()
        #expect(controller.personTurns.isPresented)
        #expect(controller.personTurns.draftContext?.tabID == itemID)
        #expect(controller.personTurns.draftContext?.text == "A selected paragraph 🦀")
        #expect(controller.personTurns.requiresConsent)
        #expect(!controller.personTurns.hasConsent)
        #expect(controller.selection == nil)
        #expect(controller.cooperation.sharedTabs.isEmpty)
        controller.personTurns.composer = "Explain this"
        controller.sendPersonTurn()
        #expect(controller.personTurns.turns.isEmpty)
        #expect(controller.personTurns.errorMessage != nil)
    }

    @Test("requests and replies stay session scoped while paused and never reopen the panel")
    func answerDoesNotMoveThePerson() throws {
        let (controller, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "Explain this"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let turn = try #require(controller.personTurns.turns.first)
        let active = controller.activePane?.id
        controller.omniboxText = "unfinished address"
        controller.closeAgentWorkPanel()
        controller.pauseAgents()
        #expect(try controller.agentGetPersonTurns(sessionID: "b", includeAnswered: false, limit: 20).isEmpty)
        #expect(throws: PersonTurnError.foreignSession) {
            _ = try controller.agentAnswerPersonTurn(sessionID: "b", turnID: turn.id, answer: "Wrong agent")
        }
        #expect(throws: Never.self) {
            _ = try controller.agentAuthorizeOperation(sessionID: "a", tool: "get_person_turns", itemID: nil)
            _ = try controller.agentAuthorizeOperation(sessionID: "a", tool: "answer_turn", itemID: nil)
        }
        let received = try controller.agentGetPersonTurns(sessionID: "a", includeAnswered: false, limit: 20)
        #expect(received.first?.state == .received)
        _ = try controller.agentAnswerPersonTurn(sessionID: "a", turnID: turn.id, answer: "An agent claim")
        #expect(!controller.personTurns.isPresented)
        #expect(controller.activePane?.id == active)
        #expect(controller.omniboxText == "unfinished address")
        #expect(controller.cooperation.sharedTabs.isEmpty)
    }

    @Test("a kept reply is durable review work and keeping twice creates only one result")
    func keepReply() throws {
        let (controller, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "Explain this"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let request = try #require(controller.personTurns.turns.first)
        let answered = try controller.agentAnswerPersonTurn(sessionID: "a", turnID: request.id, answer: "Keep this answer")
        controller.keepPersonAnswer(answered)
        controller.keepPersonAnswer(answered)
        #expect(controller.workspace.workItems.count == 1)
        #expect(controller.workspace.workItems.first?.summary == "Keep this answer")
        #expect(controller.workspace.workItems.first?.state == .readyForReview)
        #expect(controller.keptPersonAnswerIDs.contains(answered.id))
    }

    @Test("private excerpts and kept answers retain private provenance")
    func privateReply() throws {
        let (controller, _, _) = harness(privatePage: true)
        controller.askAboutSelection()
        #expect(controller.personTurns.draftContext?.isPrivate == true)
        controller.personTurns.composer = "Private question"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let request = try #require(controller.personTurns.turns.first)
        let answer = try controller.agentAnswerPersonTurn(sessionID: "a", turnID: request.id, answer: "Private reply")
        controller.keepPersonAnswer(answer)
        #expect(controller.workspace.workItems.first?.isPrivate == true)
        let persisted = try JSONEncoder().encode(controller.workspace)
        #expect(!String(decoding: persisted, as: UTF8.self).contains("Private reply"))
    }

    @Test("disconnect terminates pending requests without opening the panel or granting a new session access")
    func disconnect() throws {
        let (controller, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "Explain this"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        controller.closeAgentWorkPanel()
        controller.agentDidCloseSession(id: "a")
        #expect(controller.personTurns.turns.first?.state == .disconnected)
        #expect(!controller.personTurns.isPresented)
        #expect(throws: PersonTurnError.noSession) {
            _ = try controller.agentGetPersonTurns(sessionID: "a", includeAnswered: false, limit: 20)
        }
    }

    @Test("a slow page read cannot replace a newer selected excerpt")
    func newerContextWins() async throws {
        let (controller, tab, _) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        controller.askAboutSelection()
        controller.personTurns.composer = "My newer question 🦀"
        let focus = controller.personTurns.composerFocusRequest
        pending?.resume(returning: .init(text: "Older page read", isTruncated: false))
        await read.value
        #expect(controller.personTurns.composer == "My newer question 🦀")
        #expect(controller.personTurns.draftContext?.kind == .selection)
        #expect(controller.personTurns.composerFocusRequest == focus)
    }

    @Test("closing the panel cancels a pending page preview without reopening it")
    func closedPreviewStaysClosed() async throws {
        let (controller, tab, _) = harness()
        controller.askAboutSelection()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        controller.closeAgentWorkPanel()
        let context = controller.personTurns.draftContext
        pending?.resume(returning: .init(text: "Slow page read", isTruncated: false))
        await read.value
        #expect(!controller.personTurns.isPresented)
        #expect(controller.personTurns.draftContext == context)
    }

    @Test("one page keeps one thread, and a late preview cannot overwrite it")
    func selectedThreadWinsOverSlowPreview() async throws {
        let (controller, tab, _) = harness()
        controller.askAboutSelection()
        let original = controller.personTurns.activeConversationID
        controller.personTurns.composer = "Keep my first draft"
        controller.engineTab(tab, didChangeSelection: .init(text: "A second excerpt",
            box: .init(x: 12, y: 20, width: 160, height: 24)))
        controller.askAboutSelection()
        // One page owns one thread: a second ask updates the source, never the sentence typed.
        #expect(controller.personTurns.activeConversationID == original)
        #expect(controller.personTurns.composer == "Keep my first draft")
        controller.personTurns.composer = "Keep my second draft"
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        controller.personTurns.selectConversation(id: original)
        let focus = controller.personTurns.composerFocusRequest
        pending?.resume(returning: .init(text: "A late page preview", isTruncated: false))
        await read.value
        #expect(controller.personTurns.activeConversationID == original)
        #expect(controller.personTurns.composer == "Keep my second draft")
        #expect(controller.personTurns.composerFocusRequest == focus)
        #expect(controller.personTurns.turns.isEmpty)
    }

    @Test("changing recipient invalidates a pending preview even without a focus or text change")
    func recipientWinsOverSlowPreview() async throws {
        let (controller, tab, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "Keep this question"
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        controller.personTurns.draftSessionID = "b"
        let thread = controller.personTurns.activeConversationID
        let focus = controller.personTurns.composerFocusRequest
        pending?.resume(returning: .init(text: "Late page text", isTruncated: false))
        await read.value
        #expect(controller.personTurns.activeConversationID == thread)
        #expect(controller.personTurns.draftSessionID == "b")
        #expect(controller.personTurns.composer == "Keep this question")
        #expect(controller.personTurns.composerFocusRequest == focus)
    }
}
