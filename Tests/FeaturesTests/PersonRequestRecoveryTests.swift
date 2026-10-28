import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("Request retries, delivery and newer editor intent")
struct PersonRequestRecoveryTests {
    private func context(_ name: String = "source") -> PersonTurnContext {
        .init(kind: .selection, tabID: .mint(), documentVersion: 1,
              url: "https://captured.example/\(name)", text: "Captured source 🦀")
    }

    private func harness() -> (BrowserController, FakeEngineTab) {
        let personal = Profile(name: "Personal")
        let agent = Profile(name: "Agent", isIncognito: true, isAgentProfile: true)
        let item = SidebarItem(content: .tab(.init(url: URL(string: "https://captured.example/source"))))
        let space = Space(title: "Reading", profileID: personal.id, unpinned: [item], content: [.init(itemID: item.id)])
        let window = Window(spaces: [space, .init(title: "Agent", profileID: agent.id)], activeSpaceID: space.id)
        let controller = BrowserController(engine: FakeEngine(),
            workspace: .init(profiles: [personal, agent], windows: [window]), windowID: window.id)
        let tab = controller.ensureTab(for: item.id) as! FakeEngineTab
        controller.agentDidOpenSession(.init(id: "a", name: "Agent A", profileID: agent.id))
        controller.agentDidOpenSession(.init(id: "b", name: "Agent B", profileID: agent.id))
        controller.engineTab(tab, didChangeSelection: .init(text: "Captured source 🦀",
            box: .init(x: 0, y: 0, width: 100, height: 20)))
        controller.askAboutSelection()
        return (controller, tab)
    }

    private func send(_ model: PersonTurnModel, question: String, session: String = "a") throws -> PersonTurn {
        model.composer = question
        model.hasConsent = true
        return try model.submit(connectedSessionIDs: [session])
    }

    private func answeredRevision(_ model: PersonTurnModel) throws -> (PersonTurn, PersonTurn) {
        let first = try send(model, question: "Explain")
        let answer = try model.answer(sessionID: "a", turnID: first.id, answer: "Before OLD after 🦀")
        try model.revise(turn: answer, startUTF16: 7, lengthUTF16: 3)
        let revision = try send(model, question: "Replace only OLD with NEW")
        return (answer, revision)
    }

    @Test("cancelled revision retry restores canonical range, quote, source and consent before patching")
    func cancelledRevisionRetainsTarget() throws {
        let (controller, _) = harness()
        let model = controller.personTurns
        let (original, revision) = try answeredRevision(model)
        model.cancel(id: revision.id)
        var forged = revision
        forged.question = "Substituted question"
        forged.revision = nil
        controller.retryPersonTurn(forged)
        #expect(model.draftRevision == revision.revision)
        #expect(model.composer == revision.question && model.draftContext == revision.context)
        #expect(model.requiresConsent && !model.hasConsent)
        #expect(throws: PersonTurnError.consentRequired) { try model.submit(connectedSessionIDs: ["a"]) }
        model.hasConsent = true
        let retry = try model.submit(connectedSessionIDs: ["a"])
        let replaced = try model.answer(sessionID: "a", turnID: retry.id, answer: "NEW")
        #expect(replaced.answer == "Before NEW after 🦀")
        #expect(model.turns.first { $0.id == original.id }?.answer == original.answer)
    }

    @Test("retry refuses a superseded revision base before changing another unfinished draft")
    func staleRevisionRetryIsExplicit() throws {
        let (controller, _) = harness()
        let model = controller.personTurns
        let (original, revision) = try answeredRevision(model)
        model.cancel(id: revision.id)
        model.followUp(turn: original)
        let later = try send(model, question: "A later complete answer")
        _ = try model.answer(sessionID: "a", turnID: later.id, answer: "A newer answer")
        model.prepare(context: context("other"), requiresConsent: true, sessionID: "b")
        model.composer = "Keep this current draft"
        let current = model.activeConversationID, focus = model.composerFocusRequest
        #expect(throws: PersonTurnError.staleRevision) { try model.retry(turn: revision) }
        #expect(model.activeConversationID == current && model.composer == "Keep this current draft")
        #expect(model.composerFocusRequest == focus && model.draftRevision == nil)
    }

    @Test("a disconnected revision cannot silently become an ordinary request for another agent")
    func disconnectedRevisionHasExplicitNewQuestionRecovery() throws {
        let (controller, _) = harness()
        let model = controller.personTurns
        let (_, revision) = try answeredRevision(model)
        controller.agentDidCloseSession(id: "a")
        controller.retryPersonTurn(revision)
        #expect(model.draftRevision == revision.revision && model.draftSessionID == "a")
        #expect(model.errorMessage == PersonTurnModelError.revisionRecipientLocked.description)
        model.hasConsent = true
        model.draftSessionID = "b"
        #expect(model.draftRevision == revision.revision && model.draftSessionID == "a" && !model.hasConsent)
        model.startNewQuestion()
        #expect(model.activeConversationID != revision.conversationID)
        #expect(model.composer.isEmpty && model.draftRevision == nil && model.draftSessionID == nil)
        #expect(model.draftContext == revision.context && model.requiresConsent && !model.hasConsent)
        model.draftSessionID = "b"
        let ordinary = try send(model, question: "A newly written full question", session: "b")
        #expect(ordinary.revision == nil && ordinary.sessionID == "b")
        model.selectConversation(id: revision.conversationID)
        #expect(model.composer == revision.question && model.draftRevision == revision.revision)
    }

    @Test("retry restores an incompatible unsent draft instead of overwriting it")
    func retryPreservesUnfinishedWork() throws {
        let (controller, _) = harness()
        let model = controller.personTurns
        let pending = try send(model, question: "Old request")
        model.cancel(id: pending.id)
        model.composer = "A different unfinished correction"
        model.prepare(context: context("other"), requiresConsent: true, sessionID: "b")
        model.composer = "Another thread's draft"
        let other = model.activeConversationID
        let prepared = try model.retry(turn: pending)
        #expect(!prepared && model.composer == "A different unfinished correction")
        #expect(model.errorMessage == PersonTurnModelError.unfinishedDraft.description && !model.hasConsent)
        model.selectConversation(id: other)
        #expect(model.composer == "Another thread's draft")
    }

    @Test("waiting and answered requests cannot be silently duplicated by retry")
    func retryRequiresTerminalRequest() throws {
        let (controller, _) = harness()
        let model = controller.personTurns
        let pending = try send(model, question: "Still waiting")
        #expect(throws: PersonTurnModelError.retryNotReady) { try model.retry(turn: pending) }
        let answer = try model.answer(sessionID: "a", turnID: pending.id, answer: "Done")
        #expect(throws: PersonTurnModelError.retryNotReady) { try model.retry(turn: answer) }
        #expect(model.turns.count == 1)
    }

    @Test("history-inclusive pulls always expose waiting requests before an answered batch prefix")
    func historyCannotStarvePending() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        model.prepare(context: context(), requiresConsent: false, sessionID: "a")
        for index in 0..<6 {
            let request = try send(model, question: "Old question \(index)")
            _ = try model.answer(sessionID: "a", turnID: request.id, answer: "Old answer")
        }
        let pending = try send(model, question: "New pending question")
        for _ in 0..<3 {
            let batch = try model.receive(sessionID: "a", includeAnswered: true, limit: 6)
            #expect(batch.first?.id == pending.id && batch.first?.state == .received)
            #expect(batch.count == 6)
        }
        _ = try model.answer(sessionID: "a", turnID: pending.id, answer: "New answer")
        let next = try send(model, question: "Another new request")
        #expect(try model.receive(sessionID: "a", includeAnswered: true, limit: 1).first?.id == next.id)
    }

    @Test("priority polling preserves waiting order, owner isolation and bounded optional history")
    func pollingOrderAndOwnership() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        model.prepare(context: context(), requiresConsent: false, sessionID: "a")
        let answered = try send(model, question: "Answered")
        _ = try model.answer(sessionID: "a", turnID: answered.id, answer: "Done")
        let first = try send(model, question: "First waiting")
        _ = try model.receive(sessionID: "a", includeAnswered: false, limit: 1)
        let second = try send(model, question: "Second waiting")
        model.prepare(context: context("foreign"), requiresConsent: false, sessionID: "b")
        let foreign = try send(model, question: "Foreign", session: "b")
        let owned = try model.receive(sessionID: "a", includeAnswered: true, limit: 3)
        #expect(owned.map(\.id) == [first.id, second.id, answered.id])
        #expect(!owned.contains { $0.id == foreign.id })
        #expect(try model.receive(sessionID: "a", includeAnswered: false, limit: 10).map(\.id) == [first.id, second.id])
    }

    private func completesSlowRead(after action: @MainActor (BrowserController) -> Void) async throws {
        let (controller, tab) = harness()
        var pending: CheckedContinuation<EnginePageText?, Never>?
        tab.pageTextRead = { await withCheckedContinuation { pending = $0 } }
        let read = Task { await controller.askAboutCurrentPage() }
        while pending == nil { await Task.yield() }
        let context = controller.personTurns.draftContext
        action(controller)
        let focus = controller.personTurns.composerFocusRequest
        let conversation = controller.personTurns.activeConversationID
        pending?.resume(returning: .init(text: "Late page read", isTruncated: false))
        await read.value
        #expect(controller.personTurns.composerFocusRequest == focus)
        #expect(controller.personTurns.activeConversationID == conversation && controller.personTurns.draftContext == context)
    }

    @Test("a late page read cannot override a newer address-bar focus and edit")
    func addressBarWinsOverSlowRead() async throws {
        try await completesSlowRead { controller in
            controller.focusAddressBar()
            controller.omniboxText = "https://unfinished-address.example"
        }
    }

    @Test("opening and closing Find supersedes a pending context read")
    func findIntentSurvivesClosing() async throws {
        try await completesSlowRead { controller in controller.showFindBar(); controller.dismissFind() }
    }

    @Test("opening and closing a quick-switch editor supersedes a pending context read")
    func temporaryEditorIntentIsRemembered() async throws {
        try await completesSlowRead { controller in
            controller.isQuickSwitchPresented = true
            controller.isQuickSwitchPresented = false
        }
    }

    @Test("clicking into an existing address field counts as a newer editor intent")
    func directAddressFieldFocusWins() async throws {
        try await completesSlowRead { controller in controller.isOmniboxEditing = true }
    }
}
