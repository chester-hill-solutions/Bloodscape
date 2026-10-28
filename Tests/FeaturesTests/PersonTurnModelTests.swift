import BaseKit
import Features
import Foundation
import Testing

@MainActor
@Suite("Person page requests — consent, delivery, and session-only replies")
struct PersonTurnModelTests {
    private func context(text: String = "Selected page text", isPrivate: Bool = false) -> PersonTurnContext {
        PersonTurnContext(kind: .selection, tabID: .mint(), documentVersion: 7,
                          url: "https://selected.example/page", text: text, isPrivate: isPrivate)
    }

    private func draft(consentRequired: Bool = false) -> PersonTurnModel {
        let model = PersonTurnModel(schedulesExpiry: false)
        model.prepare(context: context(), requiresConsent: consentRequired, sessionID: "session-a")
        model.composer = "Explain this excerpt"
        return model
    }

    @Test("a personal excerpt needs explicit consent for every request")
    func consentIsPerTurn() throws {
        let model = draft(consentRequired: true)
        #expect(throws: PersonTurnError.consentRequired) { try model.submit(connectedSessionIDs: ["session-a"]) }
        #expect(model.turns.isEmpty)
        model.hasConsent = true
        let first = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(first.state == .pending)
        #expect(!model.hasConsent)
        model.composer = "And this part?"
        #expect(throws: PersonTurnError.consentRequired) { try model.submit(connectedSessionIDs: ["session-a"]) }
        #expect(model.turns.count == 1)
    }

    @Test("no connected recipient or page context means nothing is queued")
    func missingSessionAndContextRefuseSubmission() throws {
        let model = draft()
        #expect(throws: PersonTurnError.noSession) { try model.submit(connectedSessionIDs: ["session-b"]) }
        let empty = PersonTurnModel(schedulesExpiry: false)
        empty.draftSessionID = "session-a"
        empty.composer = "A question"
        #expect(throws: PersonTurnError.missingContext) { try empty.submit(connectedSessionIDs: ["session-a"]) }
        #expect(model.turns.isEmpty && empty.turns.isEmpty)
    }

    @Test("delivery is session-scoped and distinguishes queued from received")
    func scopedDeliveryTracksReception() throws {
        let model = draft()
        let turn = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(model.turns.first?.state == .pending)
        #expect(try model.receive(sessionID: "session-b", includeAnswered: true, limit: 20).isEmpty)
        let received = try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20)
        #expect(received.map(\.id) == [turn.id])
        #expect(received.first?.state == .received)
        #expect(try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20).map(\.id) == [turn.id],
                "polling can recover an unanswered delivery without fabricating another request")
    }

    @Test("a reply is accepted once and only from the addressed session")
    func answerOwnershipAndSingleDelivery() throws {
        let model = draft()
        let turn = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(throws: PersonTurnError.foreignSession) {
            try model.answer(sessionID: "session-b", turnID: turn.id, answer: "Wrong session")
        }
        let answered = try model.answer(sessionID: "session-a", turnID: turn.id, answer: "  Answer preserved\n")
        #expect(answered.answer == "  Answer preserved\n")
        #expect(answered.state == .answered)
        #expect(throws: PersonTurnError.notWaiting) {
            try model.answer(sessionID: "session-a", turnID: turn.id, answer: "Second answer")
        }
        #expect(try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20).isEmpty)
        #expect(try model.receive(sessionID: "session-a", includeAnswered: true, limit: 20).first?.answer == "  Answer preserved\n")
    }

    @Test("cancel and disconnect reject late replies without resending after reconnect")
    func cancellationAndDisconnectAreTerminal() throws {
        let model = draft()
        let cancelled = try model.submit(connectedSessionIDs: ["session-a"])
        model.cancel(id: cancelled.id)
        model.cancel(id: cancelled.id)
        #expect(throws: PersonTurnError.notWaiting) {
            try model.answer(sessionID: "session-a", turnID: cancelled.id, answer: "Late")
        }
        model.composer = "Another question"
        let disconnected = try model.submit(connectedSessionIDs: ["session-a"])
        model.disconnect(sessionID: "session-a")
        #expect(model.turns.last?.state == .disconnected)
        #expect(throws: PersonTurnError.notWaiting) {
            try model.answer(sessionID: "session-a", turnID: disconnected.id, answer: "Late")
        }
        #expect(try model.receive(sessionID: "new-session", includeAnswered: true, limit: 20).isEmpty)
        model.followUp(turn: disconnected)
        #expect(model.draftSessionID == "session-a")
        model.composer = "Follow up explicitly"
        #expect(throws: PersonTurnError.noSession) { try model.submit(connectedSessionIDs: ["new-session"]) }
    }

    @Test("polling does not extend the five-minute answer deadline")
    func expiryUsesOriginalCreationTime() throws {
        var now = Date(timeIntervalSince1970: 1_000)
        let model = PersonTurnModel(now: { now }, schedulesExpiry: false)
        model.prepare(context: context(), requiresConsent: false, sessionID: "session-a")
        model.composer = "Question"
        let turn = try model.submit(connectedSessionIDs: ["session-a"])
        now = now.addingTimeInterval(299)
        #expect(try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20).count == 1)
        now = now.addingTimeInterval(1)
        #expect(try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20).isEmpty)
        #expect(model.turns.first?.state == .expired)
        #expect(throws: PersonTurnError.notWaiting) {
            try model.answer(sessionID: "session-a", turnID: turn.id, answer: "Too late")
        }
    }

    @Test("follow-up keeps the original conversation, recipient, and private context")
    func followUpKeepsCanonicalContextAndRenewsConsent() throws {
        let model = draft(consentRequired: true)
        let original = context(isPrivate: true)
        model.prepare(context: original, requiresConsent: true, sessionID: "session-a")
        model.composer = "First question"
        model.hasConsent = true
        let first = try model.submit(connectedSessionIDs: ["session-a"])
        _ = try model.answer(sessionID: "session-a", turnID: first.id, answer: "First answer")
        var forgedCopy = first
        forgedCopy.context = context(text: "A different page")
        forgedCopy.sessionID = "session-b"
        model.followUp(turn: forgedCopy)
        #expect(model.draftContext == original)
        #expect(model.draftSessionID == "session-a")
        #expect(model.requiresConsent && !model.hasConsent)
        model.composer = "Correct the second point"
        model.hasConsent = true
        let second = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(second.conversationID == first.conversationID)
        #expect(second.context.isPrivate)
    }

    @Test("changing recipient clears consent and starts a separate conversation")
    func recipientChangeDoesNotReuseConsent() throws {
        let model = draft(consentRequired: true)
        model.hasConsent = true
        let first = try model.submit(connectedSessionIDs: ["session-a"])
        model.composer = "New recipient"
        model.hasConsent = true
        model.draftSessionID = "session-b"
        #expect(!model.hasConsent)
        model.hasConsent = true
        let second = try model.submit(connectedSessionIDs: ["session-b"])
        #expect(first.conversationID != second.conversationID)
    }

    @Test("receiving or answering a closed panel request never opens or rewrites the person's draft")
    func AgentEventsDoNotPresentPanelOrChangeDraft() throws {
        let model = draft()
        let turn = try model.submit(connectedSessionIDs: ["session-a"])
        model.composer = "An unfinished correction"
        model.isPresented = false
        _ = try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20)
        _ = try model.answer(sessionID: "session-a", turnID: turn.id, answer: "Reply arrived")
        #expect(!model.isPresented)
        #expect(model.composer == "An unfinished correction")
        #expect(model.turns.first?.state == .answered)
        #expect(model.unreadAnswerIDs == [turn.id])
        model.acknowledgeAnswers()
        #expect(model.unreadAnswerIDs.isEmpty)
        #expect(!model.isPresented)
    }

    @Test("answers seen in the open panel do not raise unread attention")
    func visibleRepliesAreAcknowledged() throws {
        let model = draft()
        let first = try model.submit(connectedSessionIDs: ["session-a"])
        _ = try model.answer(sessionID: "session-a", turnID: first.id, answer: "Visible answer")
        #expect(model.isPresented)
        #expect(model.unreadAnswerIDs.isEmpty)
        model.composer = "Another question"
        let second = try model.submit(connectedSessionIDs: ["session-a"])
        model.isPresented = false
        _ = try model.answer(sessionID: "session-a", turnID: second.id, answer: "Unseen answer")
        #expect(model.unreadAnswerIDs == [second.id])
        model.isPresented = true
        #expect(model.unreadAnswerIDs.isEmpty)
    }

    @Test("only a person's prepared request or follow-up asks to focus the composer")
    func agentDeliveryNeverRequestsFocus() throws {
        let model = draft()
        let prepared = model.composerFocusRequest
        #expect(prepared == 1)
        let turn = try model.submit(connectedSessionIDs: ["session-a"])
        _ = try model.receive(sessionID: "session-a", includeAnswered: false, limit: 20)
        _ = try model.answer(sessionID: "session-a", turnID: turn.id, answer: "Reply")
        #expect(model.composerFocusRequest == prepared)
        model.followUp(turn: turn)
        #expect(model.composerFocusRequest == prepared + 1)
        model.isPresented = false
        model.disconnect(sessionID: "session-a")
        #expect(model.composerFocusRequest == prepared + 1)
    }

    @Test("empty questions and oversized UTF-8 requests or replies are refused")
    func payloadBoundsAreByteBased() throws {
        let model = draft()
        model.composer = " \n "
        #expect(throws: PersonTurnModelError.emptyQuestion) { try model.submit(connectedSessionIDs: ["session-a"]) }
        model.composer = String(repeating: "🦀", count: 1_025)
        #expect(throws: PersonTurnError.tooLarge) { try model.submit(connectedSessionIDs: ["session-a"]) }
        model.composer = String(repeating: "🦀", count: 1_024)
        let turn = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(throws: PersonTurnError.tooLarge) {
            try model.answer(sessionID: "session-a", turnID: turn.id, answer: String(repeating: "🦀", count: 4_097))
        }
        #expect(throws: PersonTurnModelError.emptyAnswer) {
            try model.answer(sessionID: "session-a", turnID: turn.id, answer: " \n ")
        }
        #expect(try model.answer(sessionID: "session-a", turnID: turn.id,
                                  answer: String(repeating: "🦀", count: 4_096)).state == .answered)
    }

    @Test("context limits count excerpt, URL, role, and handle independently")
    func contextFieldBounds() throws {
        let model = draft()
        var bounded = context(text: String(repeating: "x", count: 8_192))
        bounded.url = String(repeating: "u", count: 8_192)
        bounded.elementHandle = String(repeating: "h", count: 512)
        bounded.role = String(repeating: "r", count: 128)
        model.prepare(context: bounded, requiresConsent: false, sessionID: "session-a")
        model.composer = "Question"
        #expect(throws: Never.self) { try model.submit(connectedSessionIDs: ["session-a"]) }
        for field in ["text", "url", "handle", "role"] {
            var excessive = bounded
            switch field {
            case "text": excessive.text += "x"
            case "url": excessive.url += "x"
            case "handle": excessive.elementHandle? += "x"
            default: excessive.role? += "x"
            }
            model.prepare(context: excessive, requiresConsent: false, sessionID: "session-a")
            model.composer = "Question"
            #expect(throws: PersonTurnError.tooLarge) { try model.submit(connectedSessionIDs: ["session-a"]) }
        }
    }

    @Test("the bounded conversation keeps pending requests and prunes only terminal rows")
    func capacityProtectsWaitingRequests() throws {
        let model = draft()
        for index in 0..<PersonTurnModel.limit {
            model.composer = "Question \(index)"
            _ = try model.submit(connectedSessionIDs: ["session-a"])
        }
        model.composer = "One too many"
        #expect(throws: PersonTurnModelError.capacity) { try model.submit(connectedSessionIDs: ["session-a"]) }
        let first = try #require(model.turns.first)
        model.cancel(id: first.id)
        let replacement = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(model.turns.count == PersonTurnModel.limit)
        #expect(!model.turns.contains { $0.id == first.id })
        #expect(model.turns.last?.id == replacement.id)
    }
}
