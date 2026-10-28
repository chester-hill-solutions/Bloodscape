import BaseKit
import Foundation

/// Wire fields deliberately differ from Codable persistence IDs and preserve each author's trust.
enum PersonTurnWire {
    // Includes source quotes and a full-size revision target through every JSON text wrapper.
    static let maximumBatchCount = 6

    static func requests(_ turns: [PersonTurn]) -> String {
        encode([
            "turns": turns.map(payload),
            "max_batch_size": maximumBatchCount,
            "provenance_classes": turns.contains(where: { $0.answer != nil || $0.revision != nil })
                ? ["pageContent", "agentAuthored"] : ["pageContent"],
        ])
    }

    static func answer(_ turn: PersonTurn) -> String {
        var result: [String: Any] = [
            "turn_id": turn.id,
            "state": turn.state.rawValue,
            "answer": turn.answer ?? "",
            "source_quotes": turn.sourceQuotes,
            "field_provenance": ["turn_id": "appState", "state": "appState", "answer": "agentAuthored",
                                 "source_quotes": "pageContent", "source_url": "pageContent"],
            "source_check": "literal_excerpt_match_only",
        ]
        if !turn.sourceQuotes.isEmpty { result["source_url"] = turn.context.url }
        return encode(result)
    }

    static func notification(turnID: String) -> String {
        encode(["jsonrpc": "2.0", "method": "notifications/crab/person_turn", "params": ["turn_id": turnID]])
    }

    static func digest(_ turn: PersonTurn) -> String {
        let context = turn.context
        return AuditEntry.digest(tool: "person_turn", arguments: [
            "turn_id": turn.id, "session_id": turn.sessionID, "conversation_id": turn.conversationID,
            "question": turn.question, "kind": context.kind.rawValue, "tab_id": context.tabID.rawValue,
            "document_version": String(context.documentVersion), "url": context.url, "text": context.text,
            "element_handle": context.elementHandle ?? "", "role": context.role ?? "",
            "is_private": String(context.isPrivate),
            "revision_of": turn.revision?.previousTurnID ?? "",
            "revision_start_utf16": turn.revision.map { String($0.startUTF16) } ?? "",
            "revision_length_utf16": turn.revision.map { String($0.lengthUTF16) } ?? "",
            "target_quote": turn.revision?.quote ?? "",
        ])
    }

    private static func payload(_ turn: PersonTurn) -> [String: Any] {
        var context: [String: Any] = [
            "kind": turn.context.kind.rawValue, "tab_id": turn.context.tabID.rawValue,
            "document_version": turn.context.documentVersion, "url": turn.context.url, "text": turn.context.text,
        ]
        if let handle = turn.context.elementHandle { context["element_handle"] = handle }
        if let role = turn.context.role { context["role"] = role }
        var result: [String: Any] = [
            "id": turn.id, "conversation_id": turn.conversationID, "question": turn.question,
            "context": context, "context_authorized_by": "person", "state": turn.state.rawValue,
            "answer_mode": turn.revision == nil ? "full_answer" : "replace_passage",
            "source_quotes": turn.sourceQuotes,
            "created_at": turn.createdAt.formatted(.iso8601), "updated_at": turn.updatedAt.formatted(.iso8601),
            "field_provenance": ["context": "pageContent", "question": "personAuthored", "answer": "agentAuthored",
                                 "source_quotes": "pageContent", "target_quote": "agentAuthored",
                                 "id": "appState", "state": "appState", "created_at": "appState", "updated_at": "appState"],
        ]
        if let answer = turn.answer { result["answer"] = answer }
        if let revision = turn.revision {
            result["revision_of"] = revision.previousTurnID
            result["target_quote"] = revision.quote
            result["start_utf16"] = revision.startUTF16
            result["length_utf16"] = revision.lengthUTF16
        }
        return result
    }

    private static func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
