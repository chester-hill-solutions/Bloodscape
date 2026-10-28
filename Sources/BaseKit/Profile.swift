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
    /// Stable across engine identity remapping and relaunch; permissions belong to this profile.
    public let storageID: String
    public var name: String
    public var isIncognito: Bool
    public var isAgentProfile: Bool

    public init(
        id: EngineProfileID = .mint(),
        name: String,
        isIncognito: Bool = false,
        isAgentProfile: Bool = false,
        storageID: String? = nil
    ) {
        self.id = id
        self.storageID = storageID ?? UUID().uuidString.lowercased()
        self.name = name
        self.isIncognito = isIncognito
        self.isAgentProfile = isAgentProfile
    }

    private enum CodingKeys: String, CodingKey { case id, storageID, name, isIncognito, isAgentProfile }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(EngineProfileID.self, forKey: .id)
        // The old saved ID is already unique and durable in that document. Preserve it as the
        // migration key before the engine remaps id; a random decoding default would change per read.
        storageID = try values.decodeIfPresent(String.self, forKey: .storageID) ?? "legacy:" + id.rawValue
        name = try values.decode(String.self, forKey: .name)
        isIncognito = try values.decode(Bool.self, forKey: .isIncognito)
        isAgentProfile = try values.decode(Bool.self, forKey: .isAgentProfile)
    }
}
