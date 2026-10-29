import EngineBridge
import Foundation

/// Text explicitly selected by the person for a request. Sending it grants no browser control.
public struct PersonTurnContext: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable { case selection, element, page }
    public var kind: Kind
    public var tabID: SidebarItemID
    public var documentVersion: UInt64
    public var url: String
    public var text: String
    public var elementHandle: String?
    public var role: String?
    public var isPrivate: Bool

    public init(kind: Kind, tabID: SidebarItemID, documentVersion: UInt64, url: String,
                text: String, elementHandle: String? = nil, role: String? = nil, isPrivate: Bool = false) {
        self.kind = kind; self.tabID = tabID; self.documentVersion = documentVersion
        self.url = url; self.text = text; self.elementHandle = elementHandle; self.role = role
        self.isPrivate = isPrivate
    }
}

/// A conversation revision. The answer is an agent claim; context remains page-authored text.
public struct PersonTurnRevision: Sendable, Equatable, Codable {
    public var previousTurnID: String
    public var startUTF16: Int
    public var lengthUTF16: Int
    public var quote: String

    public init(previousTurnID: String, startUTF16: Int, lengthUTF16: Int, quote: String) {
        self.previousTurnID = previousTurnID
        self.startUTF16 = startUTF16
        self.lengthUTF16 = lengthUTF16
        self.quote = quote
    }

    /// Native text selections use UTF-16 offsets; revisions must preserve whole Swift characters.
    public static func range(in text: String, startUTF16: Int, lengthUTF16: Int) -> Range<String.Index>? {
        let count = text.utf16.count
        guard startUTF16 >= 0, lengthUTF16 > 0, startUTF16 <= count, lengthUTF16 <= count - startUTF16,
              let range = Range(NSRange(location: startUTF16, length: lengthUTF16), in: text),
              text.indices.contains(range.lowerBound),
              range.upperBound == text.endIndex || text.indices.contains(range.upperBound) else { return nil }
        return range
    }
}

public struct PersonTurn: Identifiable, Sendable, Equatable, Codable {
    public enum State: String, Sendable, Codable {
        case pending, received, answered, cancelled, disconnected, expired
    }
    public var id: String
    public var conversationID: String
    public var sessionID: String
    public var question: String
    public var context: PersonTurnContext
    public var state: State
    public var answer: String?
    public var sourceQuotes: [String]
    public var revision: PersonTurnRevision?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = "pt_" + UUID().uuidString, conversationID: String,
                sessionID: String, question: String, context: PersonTurnContext,
                state: State = .pending, answer: String? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date(),
                sourceQuotes: [String] = [], revision: PersonTurnRevision? = nil) {
        self.id = id; self.conversationID = conversationID; self.sessionID = sessionID
        self.question = question; self.context = context; self.state = state
        self.answer = answer; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.sourceQuotes = sourceQuotes; self.revision = revision
    }

    private enum CodingKeys: String, CodingKey {
        case id, conversationID, sessionID, question, context, state, answer, createdAt, updatedAt, sourceQuotes, revision
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        conversationID = try values.decode(String.self, forKey: .conversationID)
        sessionID = try values.decode(String.self, forKey: .sessionID)
        question = try values.decode(String.self, forKey: .question)
        context = try values.decode(PersonTurnContext.self, forKey: .context)
        state = try values.decode(State.self, forKey: .state)
        answer = try values.decodeIfPresent(String.self, forKey: .answer)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        sourceQuotes = try values.decodeIfPresent([String].self, forKey: .sourceQuotes) ?? []
        revision = try values.decodeIfPresent(PersonTurnRevision.self, forKey: .revision)
    }
}

public enum PersonTurnError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSession, missingContext, consentRequired, tooLarge, unknownTurn, foreignSession, notWaiting
    case invalidSourceQuote, unsupportedSourceQuotes, invalidRevision, staleRevision
    /// The agent has not selected a page session, so there is no page thread to read or answer.
    case noPageSession
    /// The turn belongs to another page's conversation, never to the one this transport serves.
    case wrongConversation
    public var description: String {
        switch self {
        case .noSession: "Connect an agent before sending a request."
        case .missingContext: "Choose text or an element on the page first."
        case .consentRequired: "Confirm that you want to send this excerpt and page address to the agent."
        case .tooLarge: "The request or answer exceeds the conversation size limit."
        case .unknownTurn: "This request is no longer available."
        case .foreignSession: "This request belongs to another agent session."
        case .notWaiting: "This request is no longer waiting for an answer."
        case .invalidSourceQuote: "Each source quote must exactly match a nonempty passage in the page excerpt sent with this request."
        case .unsupportedSourceQuotes: "This connected handler does not support source quotes."
        case .invalidRevision: "Select a complete passage from the answer before requesting a local revision."
        case .staleRevision: "That answer is no longer the latest answer in this conversation. Select a passage from the latest answer."
        case .noPageSession: "No page session is selected. Call select_page_session with a tab_id or page_session_id first."
        case .wrongConversation: "This request belongs to another page's chat, not the page session this transport serves."
        }
    }
}

@MainActor
public protocol AgentPersonTurnHandling: AnyObject {
    func agentGetPersonTurns(sessionID: String, includeAnswered: Bool, limit: Int) throws -> [PersonTurn]
    func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String) throws -> PersonTurn
    func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String, sourceQuotes: [String]) throws -> PersonTurn

    /// The page-scoped reads. A transport attached to a page session sees only that page's thread;
    /// a turn from another page is never delivered to it.
    func agentGetPersonTurns(
        sessionID: String,
        pageSessionID: PageSessionID,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn]
    func agentAnswerPersonTurn(
        sessionID: String,
        pageSessionID: PageSessionID,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn
}

public extension AgentPersonTurnHandling {
    func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String, sourceQuotes: [String]) throws -> PersonTurn {
        guard sourceQuotes.isEmpty else { throw PersonTurnError.unsupportedSourceQuotes }
        return try agentAnswerPersonTurn(sessionID: sessionID, turnID: turnID, answer: answer)
    }

    /// A backend that has no page sessions keeps the legacy, session-wide behaviour. A backend that
    /// *does* have them overrides this and filters by the page's conversation.
    func agentGetPersonTurns(
        sessionID: String,
        pageSessionID: PageSessionID,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn] {
        try agentGetPersonTurns(sessionID: sessionID, includeAnswered: includeAnswered, limit: limit)
    }

    func agentAnswerPersonTurn(
        sessionID: String,
        pageSessionID: PageSessionID,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        try agentAnswerPersonTurn(
            sessionID: sessionID, turnID: turnID, answer: answer, sourceQuotes: sourceQuotes
        )
    }
}

/// Best-effort content-free nudge. Pull tools remain the authoritative delivery contract.
public protocol AgentPersonTurnSending: AnyObject, Sendable {
    func personTurnQueued(_ turn: PersonTurn)
}
