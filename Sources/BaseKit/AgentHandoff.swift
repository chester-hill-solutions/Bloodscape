import EngineBridge
import Foundation

/// A person-initiated change of tab control addressed to one currently connected agent session.
/// This contains identifiers and transition kind only; handoff notes, goals, URLs and page content
/// remain available only through the existing cooperation tools and state.
public struct AgentHandoff: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case shared
        case resumed
        case returned
        case takenOver = "taken_over"
        case revoked
    }

    public var id: String
    public var targetSessionID: String
    public var tabID: SidebarItemID
    public var kind: Kind
    public var occurredAt: Date

    public init(id: String = "ho_" + UUID().uuidString,
                targetSessionID: String,
                tabID: SidebarItemID,
                kind: Kind,
                occurredAt: Date = Date()) {
        self.id = id
        self.targetSessionID = targetSessionID
        self.tabID = tabID
        self.kind = kind
        self.occurredAt = occurredAt
    }
}

/// The minimal person-turn identity carried to the local inbox-notice seam.
public struct AgentPersonTurnNotice: Sendable, Equatable {
    public var turnID: String
    public var conversationID: String
    public var tabID: SidebarItemID
    public var sessionID: String
    public var occurredAt: Date

    public init(turnID: String, conversationID: String, tabID: SidebarItemID,
                sessionID: String, occurredAt: Date = Date()) {
        self.turnID = turnID
        self.conversationID = conversationID
        self.tabID = tabID
        self.sessionID = sessionID
        self.occurredAt = occurredAt
    }
}

/// Typed, local-only notices for a future inbox publisher. These are not the wire contract and do
/// not grant browser access; the publisher must resolve their IDs through existing tools.
public enum AgentInboxNotice: Sendable, Equatable {
    case personTurnCreated(AgentPersonTurnNotice)
    case handoffCreated(AgentHandoff)
    case sessionEnded(sessionID: String)
}

/// Receives a successful person-initiated handoff after the controller has committed the state change.
@MainActor
public protocol AgentHandoffSending: AnyObject, Sendable {
    func handoffOccurred(_ handoff: AgentHandoff)
}
