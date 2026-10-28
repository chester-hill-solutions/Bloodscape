import BaseKit
import Features
import Foundation
import Testing

@MainActor
@Suite("Source excerpts and local reply revisions")
struct PersonTurnRevisionTests {
    private func answered(_ text: String, source: String = "Old evidence. New evidence.",
                          quotes: [String] = []) throws -> (PersonTurnModel, PersonTurn) {
        let model = PersonTurnModel(schedulesExpiry: false)
        let context = PersonTurnContext(kind: .selection, tabID: .mint(), documentVersion: 7,
            url: "https://captured.example/source", text: source)
        model.prepare(context: context, requiresConsent: false, sessionID: "session-a")
        model.composer = "Explain the source"
        let pending = try model.submit(connectedSessionIDs: ["session-a"])
        let turn = try model.answer(sessionID: "session-a", turnID: pending.id, answer: text, sourceQuotes: quotes)
        return (model, turn)
    }

    private func requestRevision(_ model: PersonTurnModel, turn: PersonTurn, range: NSRange) throws -> PersonTurn {
        try model.revise(turn: turn, startUTF16: range.location, lengthUTF16: range.length)
        model.composer = "Revise only this passage"
        model.hasConsent = true
        return try model.submit(connectedSessionIDs: ["session-a"])
    }

    @Test("a selected duplicate phrase changes only at its exact UTF-16 range")
    func duplicatePhraseUsesExactRange() throws {
        let text = "repeat one / repeat two"
        let (model, original) = try answered(text, quotes: ["Old evidence"])
        let selected = (text as NSString).range(of: "repeat", options: .backwards)
        let request = try requestRevision(model, turn: original, range: selected)
        let revised = try model.answer(sessionID: "session-a", turnID: request.id, answer: "updated")
        #expect(revised.answer == "repeat one / updated two")
        #expect(revised.sourceQuotes.isEmpty)
        #expect(model.turns.first?.answer == text)
        #expect(model.turns.first?.sourceQuotes == ["Old evidence"])
        #expect(request.revision?.quote == "repeat")
        #expect(request.conversationID == original.conversationID)
        #expect(request.context == original.context)
    }

    @Test("Unicode ranges reject split graphemes and replace complete emoji without changing adjacent text")
    func unicodeBoundaries() throws {
        let text = "A 🦀 cafe\u{301} Z"
        let (model, original) = try answered(text)
        let emoji = (text as NSString).range(of: "🦀")
        let combining = (text as NSString).range(of: "e\u{301}")
        for range in [NSRange(location: emoji.location, length: 1), NSRange(location: emoji.location + 1, length: 1),
                      NSRange(location: combining.location, length: 1), NSRange(location: 0, length: 0),
                      NSRange(location: Int.max, length: Int.max)] {
            #expect(throws: PersonTurnError.invalidRevision) {
                try model.revise(turn: original, startUTF16: range.location, lengthUTF16: range.length)
            }
        }
        #expect(throws: PersonTurnError.invalidRevision) {
            try model.revise(turn: original, startUTF16: -1, lengthUTF16: 1)
        }
        let request = try requestRevision(model, turn: original, range: emoji)
        let revised = try model.answer(sessionID: "session-a", turnID: request.id, answer: "海")
        #expect(revised.answer == "A 海 cafe\u{301} Z")
        #expect(model.turns.first?.answer == text)
    }

    @Test("a revision renews consent and consumes its draft target without transferring it to another session")
    func revisionConsentAndSessionChange() throws {
        let (model, original) = try answered("Original answer")
        let focus = model.composerFocusRequest
        try model.revise(turn: original, startUTF16: 0, lengthUTF16: 8)
        #expect(model.composerFocusRequest == focus + 1)
        #expect(model.requiresConsent && !model.hasConsent)
        #expect(model.draftContext == original.context)
        #expect(model.draftSessionID == original.sessionID)
        model.composer = "Shorten it"
        #expect(throws: PersonTurnError.consentRequired) { try model.submit(connectedSessionIDs: ["session-a"]) }
        model.hasConsent = true
        let revision = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(revision.revision?.previousTurnID == original.id)
        #expect(model.draftRevision == nil)
        try model.revise(turn: original, startUTF16: 0, lengthUTF16: 8)
        let target = model.draftRevision
        model.hasConsent = true
        model.draftSessionID = "session-b"
        #expect(model.draftRevision == target && model.draftSessionID == "session-a")
        #expect(!model.hasConsent)
        #expect(model.errorMessage == PersonTurnModelError.revisionRecipientLocked.description)
        model.startNewQuestion()
        #expect(model.composer.isEmpty && model.draftRevision == nil && model.draftSessionID == nil)
        model.draftSessionID = "session-b"
        model.composer = "A separate question"
        model.hasConsent = true
        let separate = try model.submit(connectedSessionIDs: ["session-b"])
        #expect(separate.revision == nil)
        #expect(separate.conversationID != original.conversationID)
    }

    @Test("forged answer snapshots and recipients cannot become revision sources")
    func forgedSnapshotsAreRefused() throws {
        let (model, original) = try answered("Original answer")
        var forged = original
        forged.answer = "Modified answer"
        #expect(throws: PersonTurnError.staleRevision) { try model.revise(turn: forged, startUTF16: 0, lengthUTF16: 1) }
        forged = original
        forged.context.text = "Different source"
        #expect(throws: PersonTurnError.staleRevision) { try model.revise(turn: forged, startUTF16: 0, lengthUTF16: 1) }
        forged = original
        forged.sessionID = "session-b"
        #expect(throws: PersonTurnError.foreignSession) { try model.revise(turn: forged, startUTF16: 0, lengthUTF16: 1) }
        #expect(model.turns.count == 1)
        #expect(model.turns.first == original)
    }

    @Test("a later answer makes an outstanding local revision stale")
    func laterAnswersPreventLostUpdates() throws {
        let (model, original) = try answered("Original answer")
        let revision = try requestRevision(model, turn: original, range: NSRange(location: 0, length: 8))
        model.followUp(turn: original)
        model.composer = "A new full answer"
        let later = try model.submit(connectedSessionIDs: ["session-a"])
        _ = try model.answer(sessionID: "session-a", turnID: later.id, answer: "The newer complete answer")
        #expect(throws: PersonTurnError.staleRevision) {
            try model.answer(sessionID: "session-a", turnID: revision.id, answer: "Late replacement")
        }
        #expect(throws: PersonTurnError.staleRevision) {
            try model.revise(turn: original, startUTF16: 0, lengthUTF16: 8)
        }
        #expect(model.turns.first?.answer == "Original answer")
        #expect(model.turns.first { $0.id == revision.id }?.answer == nil)
        #expect(model.turns.last?.answer == "The newer complete answer")
    }

    @Test("source excerpts match literal original text and are independently bounded")
    func sourceQuotesAreLiteralAndBounded() throws {
        let model = PersonTurnModel(schedulesExpiry: false)
        model.prepare(context: PersonTurnContext(kind: .selection, tabID: .mint(), documentVersion: 1,
            url: "https://captured.example/source", text: "A cafe\u{301} source " + String(repeating: "x", count: 5000)),
            requiresConsent: false, sessionID: "session-a")
        model.composer = "Explain it"
        let pending = try model.submit(connectedSessionIDs: ["session-a"])
        for quotes in [[""], ["Other source"], ["café"]] {
            #expect(throws: PersonTurnError.invalidSourceQuote) {
                try model.answer(sessionID: "session-a", turnID: pending.id, answer: "Claim", sourceQuotes: quotes)
            }
        }
        for quotes in [Array(repeating: "x", count: 6), [String(repeating: "x", count: 1025)],
                       Array(repeating: String(repeating: "x", count: 1024), count: 5)] {
            #expect(throws: PersonTurnError.tooLarge) {
                try model.answer(sessionID: "session-a", turnID: pending.id, answer: "Claim", sourceQuotes: quotes)
            }
        }
        let result = try model.answer(sessionID: "session-a", turnID: pending.id, answer: "An agent claim", sourceQuotes: ["cafe\u{301}"])
        #expect(result.sourceQuotes == ["cafe\u{301}"])
        #expect(result.context.url == "https://captured.example/source")
    }

    @Test("a replacement cannot grow the reconstructed answer beyond its existing limit")
    func fullAnswerLimitIsPreserved() throws {
        let text = String(repeating: "x", count: 16_384)
        let (model, original) = try answered(text)
        let request = try requestRevision(model, turn: original, range: NSRange(location: 0, length: 1))
        #expect(throws: PersonTurnError.tooLarge) {
            try model.answer(sessionID: "session-a", turnID: request.id, answer: "YY")
        }
        let result = try model.answer(sessionID: "session-a", turnID: request.id, answer: "Z")
        #expect(result.answer == "Z" + String(repeating: "x", count: 16_383))
        #expect(model.turns.first?.answer == text)
    }

    @Test("capacity pruning keeps a source answer needed by a pending local revision")
    func revisionSourceSurvivesPruning() throws {
        let (model, original) = try answered("Original answer")
        for index in 0..<(PersonTurnModel.limit - 1) {
            model.composer = "Waiting \(index)"
            _ = try model.submit(connectedSessionIDs: ["session-a"])
        }
        try model.revise(turn: original, startUTF16: 0, lengthUTF16: 8)
        model.composer = "Only the first word"
        model.hasConsent = true
        #expect(throws: PersonTurnModelError.capacity) { try model.submit(connectedSessionIDs: ["session-a"]) }
        let waiting = try #require(model.turns.first { $0.state == .pending })
        model.cancel(id: waiting.id)
        let revision = try model.submit(connectedSessionIDs: ["session-a"])
        let result = try model.answer(sessionID: "session-a", turnID: revision.id, answer: "Updated")
        #expect(model.turns.contains { $0.id == original.id })
        #expect(result.answer == "Updated answer")
    }

    @Test("ordinary follow-up clears a local revision draft and still accepts a complete answer")
    func ordinaryFollowUpIsUnchanged() throws {
        let (model, original) = try answered("Original answer")
        try model.revise(turn: original, startUTF16: 0, lengthUTF16: 8)
        model.followUp(turn: original)
        #expect(model.draftRevision == nil)
        model.composer = "Rewrite the complete answer"
        let request = try model.submit(connectedSessionIDs: ["session-a"])
        #expect(request.revision == nil)
        let result = try model.answer(sessionID: "session-a", turnID: request.id, answer: "A complete new answer")
        #expect(result.answer == "A complete new answer")
        #expect(model.turns.first?.answer == "Original answer")
    }
}
