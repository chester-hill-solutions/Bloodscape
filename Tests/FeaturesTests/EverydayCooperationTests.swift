import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor @Suite("Daily browser cooperation and navigation")
struct EverydayCooperationTests {
    private func harness() -> (BrowserController, FakeEngineTab, SidebarItemID, SidebarItemID) {
        let personal = Profile(name: "Personal")
        let agent = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let other = Profile(name: "Other")
        let first = SidebarItem(content: .tab(.init(url: URL(string: "https://cedar.example/schedule"))))
        let second = SidebarItem(content: .tab(.init(url: URL(string: "https://cedar.example/details"))))
        let foreign = SidebarItem(content: .tab(.init(url: URL(string: "https://hidden.example/cedar"))))
        let space = Space(title: "Reading", profileID: personal.id, unpinned: [first, second],
            content: [ContentPane(itemID: first.id)])
        let window = Window(spaces: [space, .init(title: "Agent", profileID: agent.id),
            .init(title: "Other", profileID: other.id, unpinned: [foreign])], activeSpaceID: space.id)
        let controller = BrowserController(engine: FakeEngine(), workspace: .init(profiles: [personal, agent, other],
            windows: [window]), windowID: window.id)
        let tab = controller.ensureTab(for: first.id) as! FakeEngineTab
        controller.agentDidOpenSession(.init(id: "agent", name: "A", profileID: agent.id))
        controller.engineTab(tab, didChangeSelection: .init(text: "The shuttle leaves at 09:15.",
            box: .init(x: 0, y: 0, width: 100, height: 20)))
        return (controller, tab, first.id, second.id)
    }

    @Test("navigation search includes only current-profile tabs and selecting preserves the existing engine")
    func scopedNavigation() throws {
        let (controller, _, _, second) = harness()
        let existing = try #require(controller.ensureTab(for: second))
        controller.quickSwitchQuery = "cedar"
        #expect(controller.quickSwitchResults.count == 2)
        #expect(!controller.quickSwitchResults.contains { $0.url.host() == "hidden.example" })
        let target = try #require(controller.quickSwitchResults.first { $0.itemID == second })
        controller.isQuickSwitchPresented = true
        controller.chooseQuickSwitchResult(target)
        #expect(controller.activeItem?.id == second)
        #expect(controller.tab(for: second) === existing)
        #expect(!controller.isQuickSwitchPresented)
    }

    @Test("readiness follows the live connection and accepted replies, while retry requires fresh consent")
    func retryAndReadiness() throws {
        let (controller, _, _, _) = harness()
        // The harness has a live session, and a live session is a subscription: no poll precedes it.
        #expect(controller.agentReadiness.status(sessionID: "agent").isListening)
        controller.askAboutSelection()
        controller.personTurns.composer = "When does it leave?"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let turn = try #require(controller.personTurns.turns.first)
        _ = try controller.agentGetPersonTurns(sessionID: "agent", includeAnswered: false, limit: 5)
        #expect(controller.agentReadiness.status(sessionID: "agent").isListening)
        controller.personTurns.cancel(id: turn.id)
        controller.retryPersonTurn(turn)
        #expect(controller.personTurns.composer == turn.question)
        #expect(controller.personTurns.draftContext == turn.context)
        #expect(!controller.personTurns.hasConsent)
        controller.agentDidCloseSession(id: "agent")
        #expect(controller.personTurns.composer == turn.question)
        #expect(!controller.agentReadiness.status(sessionID: "agent").isConnected)
        controller.retryPersonTurn(turn)
        #expect(controller.personTurns.draftSessionID == nil)
    }

    @Test("only a person review entry changes mode while incoming work preserves draft and focus")
    func reviewEntryIsExplicitAndPreservesDraft() throws {
        let (c, _, _, _) = harness()
        c.askAboutSelection()
        c.personTurns.composer = "My unfinished question 🦀"
        let id = c.personTurns.activeConversationID
        let focus = c.personTurns.composerFocusRequest
        let reviewRequest = c.workReviewRequest
        _ = try c.agentSubmitWork(sessionID: "agent", id: nil, title: "Ready result", summary: "Review", tabIDs: [])
        #expect(!c.isWorkInboxPresented && c.workReviewRequest == reviewRequest)
        #expect(c.personTurns.composerFocusRequest == focus)
        c.openWorkReview()
        #expect(c.isWorkInboxPresented && c.workReviewRequest == reviewRequest + 1)
        #expect(c.personTurns.activeConversationID == id && c.personTurns.composer == "My unfinished question 🦀")
        c.openAgentWorkPanel()
        #expect(!c.isWorkInboxPresented && c.personTurns.activeConversationID == id)
        #expect(c.personTurns.composer == "My unfinished question 🦀")
    }

    @Test("revealing quoted evidence acts only on a current source document")
    func sourceReveal() throws {
        let (controller, tab, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "When does it leave?"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let turn = try #require(controller.personTurns.turns.first)
        let answer = try controller.agentAnswerPersonTurn(sessionID: "agent", turnID: turn.id,
            answer: "09:15", sourceQuotes: ["leaves at 09:15"])
        controller.showPersonTurnSource(answer, quote: "leaves at 09:15")
        #expect(tab.calls.contains(.find("leaves at 09:15", forward: true, matchCase: true)))
        let count = tab.calls.count
        tab.documentVersion += 1
        controller.showPersonTurnSource(answer, quote: "leaves at 09:15")
        #expect(tab.calls.count == count)
        #expect(controller.personTurns.errorMessage != nil)
        #expect(controller.agentReadiness.status(sessionID: "agent").hasAnswered)
    }

    @Test("copying a reply uses its canonical answer and captured evidence")
    func copyReplyUsesStoredEvidence() throws {
        let (controller, _, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "When does it leave?"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let turn = try #require(controller.personTurns.turns.first)
        #expect(controller.personAnswerText(turn) == nil)
        let answer = try controller.agentAnswerPersonTurn(sessionID: "agent", turnID: turn.id,
            answer: "09:15", sourceQuotes: ["leaves at 09:15"])
        var forged = answer
        forged.answer = "A substituted answer"
        forged.context.url = "https://substituted.example"
        forged.sourceQuotes = ["A substituted quote"]
        #expect(controller.personAnswerText(forged) == "09:15\n\nCaptured source — matched in sent excerpt\n“leaves at 09:15”\n\nhttps://cedar.example/schedule")
        forged.id = "unknown"
        #expect(controller.personAnswerText(forged) == nil)
    }

    @Test("copying an unsourced reply adds no invented source")
    func copyReplyWithoutQuotes() throws {
        let (controller, _, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "Explain this"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let turn = try #require(controller.personTurns.turns.first)
        let answer = try controller.agentAnswerPersonTurn(sessionID: "agent", turnID: turn.id,
            answer: "  An agent claim\n")
        #expect(controller.personAnswerText(answer) == "  An agent claim\n")
    }

    @Test("retry never replaces an unfinished question already in that conversation")
    func retryPreservesUnfinishedDraft() throws {
        let (controller, _, _, _) = harness()
        controller.askAboutSelection()
        controller.personTurns.composer = "The cancelled question"
        controller.personTurns.hasConsent = true
        controller.sendPersonTurn()
        let turn = try #require(controller.personTurns.turns.first)
        controller.personTurns.cancel(id: turn.id)
        controller.personTurns.composer = "A different unfinished correction 🦀"
        controller.retryPersonTurn(turn)
        #expect(controller.personTurns.composer == "A different unfinished correction 🦀")
        #expect(!controller.personTurns.hasConsent)
        #expect(controller.personTurns.turns.count == 1)
    }
}
