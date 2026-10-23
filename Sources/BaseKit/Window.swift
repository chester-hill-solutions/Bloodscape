import EngineBridge
import Foundation

/// What kind of window this is.
///
/// `little` is Arc's "Little Arc" — a lightweight throwaway window. It is a *mode*, not a
/// separate type, because it shares almost all behaviour with a normal window.
public enum WindowMode: String, Sendable, Codable, CaseIterable {
    case normal
    case incognito
    case little
}

/// One slot in a window's content area, showing a sidebar item.
///
/// The pane points at a `SidebarItemID` rather than holding a URL or an `EngineTabID` itself:
/// the item owns the address, the pane owns the *placement*. That is what lets the same item be
/// shown, closed, or moved without the pane and the item disagreeing about what is displayed.
public struct ContentPane: Identifiable, Sendable, Codable, Equatable {
    public let id: PaneID
    public var itemID: SidebarItemID

    public init(id: PaneID = .mint(), itemID: SidebarItemID) {
        self.id = id
        self.itemID = itemID
    }
}

/// A window owns spaces; spaces own sidebar items; the window's content area shows some of them.
public struct Window: Identifiable, Sendable, Codable, Equatable {
    public let id: WindowID
    public var mode: WindowMode
    public var spaces: [Space]
    public var activeSpaceID: SpaceID?

    /// The panes in the content area, in layout order.
    ///
    /// A window has *n* panes; "split view" is simply the case where n > 1. There is no
    /// two-pane assumption anywhere.
    public var content: [ContentPane]
    public var activePaneID: PaneID?

    public init(
        id: WindowID = .mint(),
        mode: WindowMode = .normal,
        spaces: [Space] = [],
        activeSpaceID: SpaceID? = nil,
        content: [ContentPane] = [],
        activePaneID: PaneID? = nil
    ) {
        self.id = id
        self.mode = mode
        self.spaces = spaces
        self.activeSpaceID = activeSpaceID ?? spaces.first?.id
        self.content = content
        self.activePaneID = activePaneID ?? content.first?.id
    }

    // MARK: Spaces

    public var activeSpace: Space? {
        guard let activeSpaceID else { return spaces.first }
        return spaces.first { $0.id == activeSpaceID } ?? spaces.first
    }

    public func space(_ spaceID: SpaceID) -> Space? {
        spaces.first { $0.id == spaceID }
    }

    /// Mutates a space in place. Every space-level edit goes through here so that
    /// "which space did I just modify" can never drift from the index used to write it back.
    @discardableResult
    public mutating func updateSpace(_ spaceID: SpaceID, _ body: (inout Space) -> Void) -> Bool {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return false }
        body(&spaces[index])
        return true
    }

    public var allItems: [SidebarItem] { spaces.flatMap(\.allItems) }

    public func item(_ itemID: SidebarItemID) -> SidebarItem? {
        allItems.first { $0.id == itemID }
    }

    // MARK: Content

    public var activePane: ContentPane? {
        if let activePaneID, let pane = content.first(where: { $0.id == activePaneID }) { return pane }
        return content.first
    }

    /// The item the active pane is showing.
    public var activeItem: SidebarItem? {
        guard let pane = activePane else { return nil }
        return item(pane.itemID)
    }

    public mutating func addPane(showing itemID: SidebarItemID, active: Bool = true) {
        let pane = ContentPane(itemID: itemID)
        content.append(pane)
        if active { activePaneID = pane.id }
    }

    /// Puts a pane back at a specific position. Used by undo, which must restore *where* a pane
    /// was, not merely that it existed.
    public mutating func insertPane(_ pane: ContentPane, at index: Int, active: Bool = true) {
        content.insert(pane, at: min(max(index, 0), content.count))
        if active { activePaneID = pane.id }
    }

    /// Removes a pane. Unconditional.
    ///
    /// An earlier version refused to leave the window with no panes. That is the right *product*
    /// rule and the wrong *model* invariant: undoing the first tab has to be able to reach zero,
    /// so enforcing it here made undo impossible. The rule now lives in
    /// ``Workspace/canClosePane(_:)`` where a caller can apply it to a user's intent.
    @discardableResult
    public mutating func removePane(_ paneID: PaneID) -> Bool {
        guard content.contains(where: { $0.id == paneID }) else { return false }
        content.removeAll { $0.id == paneID }
        if activePaneID == paneID { activePaneID = content.last?.id }
        return true
    }

    // MARK: Codable

    /// Decoded by hand so that **additive** fields do not need a schema bump.
    ///
    /// `content` and `activePaneID` arrived after v2 was already on disk. Tolerating their
    /// absence is both simpler and more honest than a migration that would only ever write
    /// defaults — and it keeps schema versions meaningful for changes that genuinely need a
    /// transformation (`WorkspaceSchema` v1 → v2 moved favourites between tiers, which did).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(WindowID.self, forKey: .id)
        mode = try container.decode(WindowMode.self, forKey: .mode)
        spaces = try container.decode([Space].self, forKey: .spaces)
        activeSpaceID = try container.decodeIfPresent(SpaceID.self, forKey: .activeSpaceID)
            ?? spaces.first?.id
        content = try container.decodeIfPresent([ContentPane].self, forKey: .content) ?? []
        activePaneID = try container.decodeIfPresent(PaneID.self, forKey: .activePaneID)
            ?? content.first?.id
    }
}
