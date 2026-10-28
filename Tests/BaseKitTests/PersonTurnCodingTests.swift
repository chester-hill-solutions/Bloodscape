import BaseKit
import Foundation
import Testing

@MainActor
@Suite("Person turn compatibility")
struct PersonTurnCodingTests {
    private final class LegacyHandler: AgentPersonTurnHandling {
        var answerCount = 0
        let turn = PersonTurn(conversationID: "thread", sessionID: "session",
            question: "Question", context: PersonTurnContext(kind: .selection, tabID: .mint(),
                documentVersion: 1, url: "https://example.test", text: "Source"))
        func agentGetPersonTurns(sessionID: String, includeAnswered: Bool, limit: Int) throws -> [PersonTurn] { [] }
        func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String) throws -> PersonTurn {
            answerCount += 1
            return turn
        }
    }

    @Test("older turn payloads decode without quotes or revision and new payloads round-trip")
    func oldPayloadDefaults() throws {
        let turn = PersonTurn(conversationID: "thread", sessionID: "session", question: "Question",
            context: PersonTurnContext(kind: .selection, tabID: .mint(), documentVersion: 1,
                url: "https://example.test", text: "Source"), sourceQuotes: ["Source"],
            revision: PersonTurnRevision(previousTurnID: "pt_previous", startUTF16: 1, lengthUTF16: 2, quote: "🦀"))
        let encoded = try JSONEncoder().encode(turn)
        let decoded = try JSONDecoder().decode(PersonTurn.self, from: encoded)
        #expect(decoded == turn)
        var old = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        old["sourceQuotes"] = nil
        old["revision"] = nil
        let oldData = try JSONSerialization.data(withJSONObject: old)
        let restored = try JSONDecoder().decode(PersonTurn.self, from: oldData)
        #expect(restored.sourceQuotes.isEmpty)
        #expect(restored.revision == nil)
    }

    @Test("legacy handlers retain empty-quote answers and explicitly reject unsupported citations")
    func legacyHandlerDoesNotSilentlyDropQuotes() throws {
        let handler = LegacyHandler()
        _ = try handler.agentAnswerPersonTurn(sessionID: "session", turnID: handler.turn.id, answer: "Answer", sourceQuotes: [])
        #expect(handler.answerCount == 1)
        #expect(throws: PersonTurnError.unsupportedSourceQuotes) {
            try handler.agentAnswerPersonTurn(sessionID: "session", turnID: handler.turn.id, answer: "Answer", sourceQuotes: ["Source"])
        }
        #expect(handler.answerCount == 1)
    }
}
