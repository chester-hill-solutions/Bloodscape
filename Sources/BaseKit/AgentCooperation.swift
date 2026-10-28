import EngineBridge
import Foundation

/// Browser-issued authority for one tool call. Transport code must carry it across actor hops.
public struct AgentOperationContext: Sendable, Equatable {
    public var sessionID: String
    public var tool: String
    public var itemID: SidebarItemID?
    public var authorizedProfileID: EngineProfileID?
    public var generation: UInt64

    public init(sessionID: String, tool: String, itemID: SidebarItemID? = nil,
                authorizedProfileID: EngineProfileID? = nil, generation: UInt64 = 0) {
        self.sessionID = sessionID
        self.tool = tool
        self.itemID = itemID
        self.authorizedProfileID = authorizedProfileID
        self.generation = generation
    }

    @TaskLocal public static var current: AgentOperationContext?
}

public struct CooperationTabSnapshot: Codable, Sendable, Equatable {
    public var tabID: String
    public var goal: String
    public var control: String
    public var origin: String
    public var needsFreshRead: Bool

    public init(tabID: String, goal: String, control: String, origin: String, needsFreshRead: Bool) {
        self.tabID = tabID
        self.goal = goal
        self.control = control
        self.origin = origin
        self.needsFreshRead = needsFreshRead
    }
}

public struct CooperationSnapshot: Codable, Sendable, Equatable {
    public var isPaused: Bool
    public var sharedTabs: [CooperationTabSnapshot]

    public init(isPaused: Bool, sharedTabs: [CooperationTabSnapshot]) {
        self.isPaused = isPaused
        self.sharedTabs = sharedTabs
    }
}

public enum CooperationError: Error, Sendable, Equatable, CustomStringConvertible {
    case paused
    case takenOver
    case staleAuthority
    case freshReadRequired
    case foreignSession
    case originChanged

    public var description: String {
        switch self {
        case .paused: "The person paused agent access. Wait until they resume it."
        case .takenOver: "The person controls this tab. Wait until they let the agent continue."
        case .staleAuthority: "Authority changed while this operation was waiting. Read the current cooperation state and try again."
        case .freshReadRequired: "Read the page again after the handoff before making another change."
        case .foreignSession: "This tab was shared with another session."
        case .originChanged: "This tab left the shared site. The person must share it again."
        }
    }
}

@MainActor
public protocol AgentCooperationAuthorizing: AnyObject {
    func agentAuthorizeOperation(sessionID: String, tool: String, itemID: SidebarItemID?) throws -> AgentOperationContext
    func agentCooperationSnapshot(sessionID: String) -> CooperationSnapshot
    func agentCooperationSessionEnded(sessionID: String)
}
