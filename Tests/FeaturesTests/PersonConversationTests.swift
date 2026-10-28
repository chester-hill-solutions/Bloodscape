import BaseKit
import Features
import Foundation
import Testing

@MainActor
@Suite("Session conversation threads preserve drafts and isolate attention")
struct PersonConversationTests {
    private func context(_ name: String, isPrivate: Bool = false) -> PersonTurnContext {
        PersonTurnContext(kind: .selection, tabID: .mint(), documentVersion: 7,
                          url: "https://captured.example/\(name)", text: "Captured \(name) 🦀", isPrivate: isPrivate)
    }

    @discardableResult
    private func prepare(_ model: PersonTurnModel, _ name: String, question: String,
                         session: String = "agent-a", isPrivate: Bool = false) -> String {
        model.prepare(context: context(name, isPrivate: isPrivate), requiresConsent: true, sessionID: session)
        model.composer = question
        return model.activeConversationID
    }

    private func submit(_ model: PersonTurnModel, session: String = "agent-a") throws -> PersonTurn {
        model.hasConsent = true
        return try model.submit(connectedSessionIDs: [session])
    }

    private func answered(_ model: PersonTurnModel) throws -> PersonTurn {
        prepare(model, "original", question: "Explain the source")
        let request = try submit(model)
        return try model.answer(sessionID: "agent-a", turnID: request.id, answer: "A 🦀 old answer Z")
    }

    @Test("cross-page selection restores exact draft, captured source and recipient with fresh consent")
    func crossPageDraftRecovery() {
        let model = PersonTurnModel(schedulesExpiry: false)
        let first = prepare(model, "first", question: "An unfinished first question", session: "agent-a")
        let captured = model.draftContext
        model.hasConsent = true
        let second = prepare(model, "second", question: "Another page's question", session: "agent-b")
        let focus = model.composerFocusRequest
        model.selectConversation(id: first)
        #expect(model.activeConversationID == first)
        #expect(model.composer == "An unfinished first question")
        #expect(model.draftContext == captured && model.draftSessionID == "agent-a")
        #expect(model.requiresConsent && !model.hasConsent)
        #expect(model.composerFocusRequest == focus + 1)
        model.selectConversation(id: second)
        #expect(model.composer == "Another page's question" && model.draftSessionID == "agent-b")
        #expect(model.conversationSummaries.count == 2)
    }

    @Test("recipient changes retain the previous unsent draft in a separate conversation")
    func recipientChangePreservesOldDraft() {
        let model = PersonTurnModel(schedulesExpiry: false)
        let original = prepare(model, "page", question: "A question for either recipient")
        let captured = model.draftContext
        model.hasConsent = true
        model.draftSessionID = "agent-b"
        let separate = model.activeConversationID
        #expect(separate != original && !model.hasConsent)
        #expect(model.composer == "A question for either recipient" && model.draftContext == captured)
        model.composer = "An instruction just for B"
        model.selectConversation(id: original)
        #expect(model.draftSessionID == "agent-a" && model.composer == "A question for either recipient")
        model.selectConversation(id: separate)
        #expect(model.draftSessionID == "agent-b" && model.composer == "An instruction just for B")
    }

    @Test("first recipient choice retains the unaddressed draft identity and requests fresh consent")
    func firstRecipientDoesNotDuplicateDraft() {
        let model = PersonTurnModel(schedulesExpiry: false)
        model.prepare(context: context("first"), requiresConsent: true, sessionID: nil)
        model.composer = "My existing question 🦀"
        model.hasConsent = true
        let id = model.activeConversationID
        model.draftSessionID = "agent-a"
        #expect(model.activeConversationID == id)
        #expect(model.conversationSummaries.count == 1)
        #expect(model.composer == "My existing question 🦀" && !model.hasConsent)
    }

    @Test("an inactive revision draft restores atomically and still patches the exact original passage")
    func revisionDraftRecovery() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let original = try answered(model)
        let range = (original.answer! as NSString).range(of: "old")
        try model.revise(turn: original, startUTF16: range.location, lengthUTF16: range.length)
        model.composer = "Replace only the selected word"
        let target = model.draftRevision
        let other = prepare(model, "elsewhere", question: "Keep this other question", session: "agent-b")
        model.selectConversation(id: original.conversationID)
        #expect(model.draftRevision == target && model.draftSessionID == original.sessionID)
        #expect(model.draftContext == original.context && !model.hasConsent)
        #expect(throws: PersonTurnError.consentRequired) { try model.submit(connectedSessionIDs: ["agent-a"]) }
        let pending = try submit(model)
        let revised = try model.answer(sessionID: "agent-a", turnID: pending.id, answer: "new")
        #expect(revised.answer == "A 🦀 new answer Z")
        model.selectConversation(id: other)
        #expect(model.composer == "Keep this other question" && model.draftRevision == nil)
    }

    @Test("background replies stay unread while another thread is open and cannot select or focus it")
    func unreadIsPerThread() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let firstID = prepare(model, "first", question: "First")
        let first = try submit(model)
        let secondID = prepare(model, "second", question: "Second")
        let second = try submit(model)
        model.composer = "Still working here"
        let focus = model.composerFocusRequest
        _ = try model.answer(sessionID: "agent-a", turnID: first.id, answer: "Background reply")
        #expect(model.activeConversationID == secondID && model.composer == "Still working here")
        #expect(model.isPresented && model.composerFocusRequest == focus)
        #expect(model.conversationSummaries.first { $0.id == firstID }?.unreadCount == 1)
        model.acknowledgeAnswers()
        #expect(model.unreadAnswerIDs == [first.id])
        model.selectConversation(id: firstID)
        #expect(model.unreadAnswerIDs.isEmpty)
        model.isPresented = false
        _ = try model.answer(sessionID: "agent-a", turnID: second.id, answer: "Another unseen reply")
        model.isPresented = true
        #expect(model.unreadAnswerIDs == [second.id])
        model.selectConversation(id: secondID)
        #expect(model.unreadAnswerIDs.isEmpty)
    }

    @Test("displayed turns retain canonical request order even when replies arrive in reverse order")
    func displayedTurnsRemainChronological() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let thread = prepare(model, "first", question: "First request")
        let first = try submit(model)
        model.composer = "Second request"
        let second = try submit(model)
        prepare(model, "other", question: "Other thread")
        let other = try submit(model)
        _ = try model.answer(sessionID: "agent-a", turnID: second.id, answer: "Second reply")
        _ = try model.answer(sessionID: "agent-a", turnID: first.id, answer: "First reply")
        #expect(model.displayedTurns.map(\.id) == [other.id])
        model.selectConversation(id: thread)
        #expect(model.displayedTurns.map(\.id) == [first.id, second.id])
    }

    @Test("unknown thread selection cannot alter draft, consent, attention, panel or focus")
    func unknownSelectionDoesNothing() {
        let model = PersonTurnModel(schedulesExpiry: false)
        let active = prepare(model, "page", question: "Keep this")
        model.hasConsent = true
        model.errorMessage = "Existing notice"
        model.isPresented = false
        let focus = model.composerFocusRequest
        model.selectConversation(id: "not-a-conversation")
        #expect(model.activeConversationID == active && model.composer == "Keep this")
        #expect(model.hasConsent && !model.isPresented && model.errorMessage == "Existing notice")
        #expect(model.composerFocusRequest == focus)
    }

    @Test("follow-up restores an unfinished target draft without overwriting either thread")
    func followUpPreservesUnsentTarget() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let original = try answered(model)
        model.composer = "An existing follow-up"
        let other = prepare(model, "other", question: "Another unfinished draft")
        model.followUp(turn: original)
        #expect(model.activeConversationID == original.conversationID && model.composer == "An existing follow-up")
        #expect(model.errorMessage == PersonTurnModelError.unfinishedDraft.description)
        model.selectConversation(id: other)
        #expect(model.composer == "Another unfinished draft")
    }

    @Test("a distinct local revision cannot erase an unfinished question in its target thread")
    func incompatibleRevisionRefusesOverwrite() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let original = try answered(model)
        model.composer = "An unsent ordinary follow-up"
        let other = prepare(model, "other", question: "Current work")
        #expect(throws: PersonTurnModelError.unfinishedDraft) {
            try model.revise(turn: original, startUTF16: 0, lengthUTF16: 1)
        }
        #expect(model.activeConversationID == other && model.composer == "Current work")
        model.selectConversation(id: original.conversationID)
        #expect(model.composer == "An unsent ordinary follow-up" && model.draftRevision == nil)
    }

    @Test("revision preparation reports the actual draft size problem while preserving current work")
    func revisionActivationReportsExactFailure() throws {
        for oversizedContext in [false, true] {
            let model = PersonTurnModel(schedulesExpiry: false)
            let original = try answered(model)
            var source = context("other")
            if oversizedContext { source.text = String(repeating: "x", count: 8_193) }
            model.prepare(context: source, requiresConsent: true, sessionID: "agent-b")
            model.composer = oversizedContext ? "Keep this question" : String(repeating: "🦀", count: 1_025)
            let active = model.activeConversationID, question = model.composer
            let expected: PersonTurnModelError = oversizedContext ? .draftContextTooLarge : .draftTooLarge
            #expect(throws: expected) { try model.revise(turn: original, startUTF16: 0, lengthUTF16: 1) }
            #expect(model.activeConversationID == active && model.composer == question && model.draftContext == source)
            #expect(model.errorMessage == expected.description)
        }
    }

    @Test("one hundred nonempty drafts block preparation until the person explicitly clears one")
    func draftCapacityNeverEvictsUnsentText() {
        let model = PersonTurnModel(schedulesExpiry: false)
        var identifiers: [String] = []
        for index in 0..<PersonTurnModel.draftLimit {
            identifiers.append(prepare(model, "page-\(index)", question: "Draft \(index)"))
        }
        let active = model.activeConversationID, captured = model.draftContext, focus = model.composerFocusRequest
        model.hasConsent = true
        model.prepare(context: context("overflow"), requiresConsent: false, sessionID: "agent-b")
        #expect(model.activeConversationID == active && model.composer == "Draft 99")
        #expect(model.draftContext == captured && model.hasConsent && model.composerFocusRequest == focus)
        #expect(model.errorMessage == PersonTurnModelError.draftCapacity.description)
        #expect(model.conversationSummaries.count == 100 && model.conversationSummaries.allSatisfy(\.hasDraft))
        model.clearDraft()
        model.prepare(context: context("new"), requiresConsent: true, sessionID: "agent-b")
        #expect(model.activeConversationID != active && model.conversationSummaries.count == 100)
        model.selectConversation(id: identifiers[0])
        #expect(model.composer == "Draft 0")
    }

    @Test("oversized pasted text stays editable but cannot be silently retained by switching or recipient changes")
    func savedDraftByteBound() {
        let model = PersonTurnModel(schedulesExpiry: false)
        let active = prepare(model, "page", question: String(repeating: "🦀", count: 1_025))
        let focus = model.composerFocusRequest
        model.prepare(context: context("other"), requiresConsent: false, sessionID: "agent-b")
        #expect(model.activeConversationID == active && model.composer.utf8.count == 4_100)
        #expect(model.errorMessage == PersonTurnModelError.draftTooLarge.description)
        model.draftSessionID = "agent-b"
        #expect(model.draftSessionID == "agent-a" && model.composerFocusRequest == focus)
        model.clearDraft()
        model.prepare(context: context("other"), requiresConsent: false, sessionID: "agent-b")
        #expect(model.activeConversationID != active && model.draftSessionID == "agent-b")
    }

    @Test("inactive local revision sources survive global turn pruning")
    func storedRevisionProtectsItsSource() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let original = try answered(model)
        try model.revise(turn: original, startUTF16: 0, lengthUTF16: 1)
        model.composer = "Change just the selected letter"
        prepare(model, "other", question: "Waiting 0")
        for index in 0..<(PersonTurnModel.limit - 1) {
            model.composer = "Waiting \(index)"
            _ = try submit(model)
        }
        model.composer = "Overflow"
        #expect(throws: PersonTurnModelError.capacity) { try submit(model) }
        let pending = try #require(model.turns.first { $0.state == .pending })
        model.cancel(id: pending.id)
        _ = try submit(model)
        #expect(model.turns.contains { $0.id == original.id })
        model.selectConversation(id: original.conversationID)
        #expect(model.draftRevision?.previousTurnID == original.id)
    }

    @Test("clear draft changes only the selected thread and releases its unused revision parent")
    func clearOnlyActiveDraft() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let original = try answered(model)
        try model.revise(turn: original, startUTF16: 0, lengthUTF16: 1)
        model.composer = "A revision instruction"
        let other = prepare(model, "other", question: "Other draft stays")
        model.selectConversation(id: original.conversationID)
        let focus = model.composerFocusRequest
        model.hasConsent = true
        model.clearDraft()
        #expect(model.composer.isEmpty && model.draftRevision == nil && !model.hasConsent)
        #expect(model.draftContext == original.context && model.draftSessionID == original.sessionID)
        #expect(model.errorMessage == nil && model.composerFocusRequest == focus + 1)
        model.selectConversation(id: other)
        #expect(model.composer == "Other draft stays")
        for index in 0..<PersonTurnModel.limit {
            model.composer = "Waiting \(index)"
            _ = try submit(model)
        }
        #expect(!model.turns.contains { $0.id == original.id })
    }

    @Test("private drafts and turns remain isolated in memory and summaries preserve source privacy")
    func privateConversationsAreSessionOnly() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        let secret = prepare(model, "private", question: "Private question", isPrivate: true)
        let request = try submit(model)
        model.composer = "Private unsent follow-up"
        prepare(model, "public", question: "Public question")
        let summary = try #require(model.conversationSummaries.first { $0.id == secret })
        #expect(summary.isPrivate && summary.hasDraft && summary.pendingCount == 1)
        #expect(summary.sourceURL == request.context.url && summary.title == "Private question")
        model.selectConversation(id: secret)
        #expect(model.draftContext?.isPrivate == true && model.composer == "Private unsent follow-up")
        let fresh = PersonTurnModel(schedulesExpiry: false)
        fresh.draftSessionID = "agent-a"
        #expect(fresh.turns.isEmpty && fresh.conversationSummaries.isEmpty)
    }

    @Test("switching threads never revives expired or disconnected requests")
    func terminalTurnsStayTerminal() throws {
        var date = Date(timeIntervalSince1970: 1_000)
        let model = PersonTurnModel(now: { date }, schedulesExpiry: false)
        let first = prepare(model, "first", question: "Expire this")
        let expired = try submit(model)
        date = date.addingTimeInterval(PersonTurnModel.timeout)
        model.expire(now: date)
        let second = prepare(model, "second", question: "Disconnect this", session: "agent-b")
        let disconnected = try submit(model, session: "agent-b")
        model.disconnect(sessionID: "agent-b")
        model.selectConversation(id: first)
        #expect(model.displayedTurns.first?.state == .expired)
        model.selectConversation(id: second)
        #expect(model.displayedTurns.first?.state == .disconnected)
        #expect(throws: PersonTurnError.notWaiting) { try model.answer(sessionID: "agent-a", turnID: expired.id, answer: "Late") }
        #expect(throws: PersonTurnError.notWaiting) { try model.answer(sessionID: "agent-b", turnID: disconnected.id, answer: "Late") }
        #expect(model.turns.count == 2)
    }

    @Test("summary order follows observed updates and keeps equal timestamps stable")
    func summaryOrderIsStable() throws {
        var date = Date(timeIntervalSince1970: 1_000)
        let model = PersonTurnModel(now: { date }, schedulesExpiry: false)
        let first = prepare(model, "first", question: "First question")
        let request = try submit(model)
        date = date.addingTimeInterval(1)
        let second = prepare(model, "second", question: "Second draft")
        #expect(model.conversationSummaries.map(\.id) == [second, first])
        date = date.addingTimeInterval(1)
        _ = try model.answer(sessionID: "agent-a", turnID: request.id, answer: "Updated first thread")
        #expect(model.conversationSummaries.map(\.id) == [first, second])
        #expect(model.conversationSummaries == model.conversationSummaries)
    }
}
