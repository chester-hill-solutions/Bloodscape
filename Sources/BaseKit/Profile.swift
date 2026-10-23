import EngineBridge
import Foundation

/// A browsing profile.
///
/// `isAgentProfile` exists because of locked decision 4: the agent gets a **dedicated** profile
/// by default, so it can never reach the user's logged-in identity unless they explicitly
/// escalate (`AGENT-SURFACE.md` §6). Modelling it here — rather than leaving it as a runtime
/// convention — means the isolation is inspectable and testable, and the agent surface can
/// refuse a request by checking the model instead of trusting a caller.
public struct Profile: Identifiable, Sendable, Codable, Equatable {
    public let id: EngineProfileID
    public var name: String
    public var isIncognito: Bool
    public var isAgentProfile: Bool

    public init(
        id: EngineProfileID = .mint(),
        name: String,
        isIncognito: Bool = false,
        isAgentProfile: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isIncognito = isIncognito
        self.isAgentProfile = isAgentProfile
    }
}
