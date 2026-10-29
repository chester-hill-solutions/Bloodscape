import EngineBridge
import Foundation

/// Product-level identity, distinct from engine identity.
///
/// Prefixes are the addressing scheme the agent surface exposes (`AGENT-SURFACE.md` §3): an
/// agent must never have to say "the third tab", and an ID must never change because a view was
/// rebuilt or an item was reordered. So IDs are minted once at creation and carried in the
/// model — never derived from position.
public struct WindowID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "ws_" + UUID().uuidString.lowercased()) }
}

public struct SpaceID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "sp_" + UUID().uuidString.lowercased()) }
}

/// Identity of a sidebar folder. Folders are a grouping over the existing three tiers, not a
/// fourth tier; they carry item ids so a folder never owns a second copy of an item.
public struct FolderID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "fd_" + UUID().uuidString.lowercased()) }
}

/// Identity of a durable per-page conversation. Distinct from a transport session (`as_…`) and
/// from a tab (`si_…`): the page session is the chat that outlives a shell command.
public struct PageSessionID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "ps_" + UUID().uuidString.lowercased()) }
}

/// Identity of a sidebar *entry*, which is not the same as the identity of the thing it
/// displays. A `.tab` item has a `SidebarItemID` of its own plus the engine's `EngineTabID`;
/// keeping them separate is what lets an item survive its browser being recreated.
public struct SidebarItemID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "si_" + UUID().uuidString.lowercased()) }
}

/// Identity of a window-content pane — one slot in a window's layout.
///
/// A pane exists *before* the engine has a browser for it: the layout is decided first, and the
/// browser is created once its host view lands in a window. That ordering is why this is
/// distinct from `EngineTabID`, exactly as `SidebarItemID` is.
///
/// Note there is no `count == 2` anywhere: a window has *n* panes, and "split view" is just the
/// case where n > 1.
public struct PaneID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }
    public static func mint() -> Self { .init(rawValue: "pn_" + UUID().uuidString.lowercased()) }
}
