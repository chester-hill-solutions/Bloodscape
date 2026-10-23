import Foundation

/// Stable, opaque, agent-visible identifiers.
///
/// These are deliberately *string-backed and prefixed* (`tb_`, `pf_`, `ws_`, `sp_`) because
/// they are the addressing scheme the agent surface hands to models
/// (`AGENT-SURFACE.md` §3). An agent must never have to say "the third tab", and IDs must not
/// change when views are rebuilt or state is reordered — so they are minted once, at creation,
/// and carried in the domain model rather than derived from position.
public struct EngineTabID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "tb_" + UUID().uuidString.lowercased()) }
}

public struct EngineProfileID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "pf_" + UUID().uuidString.lowercased()) }
}

// Note: there is deliberately no `EngineWindowID`. The engine has no concept of a window —
// only tabs and profiles. Windows are a product concept and their identity belongs in
// `BaseKit` (`WindowID`), not behind the seam.
