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

/// How wide a pane renders its page.
///
/// `contain` behaves the way every browser does: the page's viewport *is* the pane, so there is no
/// horizontal scrollbar and a narrow window gets a narrow page. A fixed preset renders the page at
/// that many points whatever the window is doing and lets the **pane** scroll horizontally instead —
/// which is the only way to look at a site's desktop layout beside a normal tab without resizing
/// anything.
public enum PaneWidthMode: String, Sendable, Codable, CaseIterable {
    case contain
    case wide1024 = "1024"
    case wide1280 = "1280"
    case wide1440 = "1440"

    /// The viewport width in points, or `nil` when the pane is containing the page.
    public var fixedWidth: Double? {
        switch self {
        case .contain: nil
        case .wide1024: 1024
        case .wide1280: 1280
        case .wide1440: 1440
        }
    }

    /// What a person sees in a menu, in the settings overlay, or in the status bar.
    public var label: String {
        switch self {
        case .contain: "Contain"
        case .wide1024: "1024 px"
        case .wide1280: "1280 px"
        case .wide1440: "1440 px"
        }
    }

    /// The next mode the command walks: contain → 1024 → 1280 → 1440 → contain.
    ///
    /// A cycle rather than a two-way toggle, because there is more than one preset and a two-way
    /// toggle would have to silently pick one of them. Narrowest-first, so the widths read as a
    /// progression rather than as an arbitrary order in the menu and in ⌘K.
    public var next: PaneWidthMode {
        switch self {
        case .contain: .wide1024
        case .wide1024: .wide1280
        case .wide1280: .wide1440
        case .wide1440: .contain
        }
    }
}

/// One slot in a space's content area, showing a sidebar item.
///
/// The pane points at a `SidebarItemID` rather than holding a URL or an `EngineTabID` itself:
/// the item owns the address, the pane owns the *placement*. That is what lets the same item be
/// shown, closed, or moved without the pane and the item disagreeing about what is displayed — and
/// the width mode is the newest example of the same split, because *how wide* a page is rendered is
/// a property of where it is being shown, not of what it is.
public struct ContentPane: Identifiable, Sendable, Codable, Equatable {
    public let id: PaneID
    public var itemID: SidebarItemID

    /// How wide this pane renders its page. Per **pane** rather than per browser, because the whole
    /// point is to put a fixed-width pane next to a contained one.
    public var widthMode: PaneWidthMode

    /// A custom viewport width in points that overrides the preset for rendering, or `nil` to
    /// render the preset.
    ///
    /// Beside ``widthMode`` rather than inside it, because the mode is a closed set the person's
    /// commands walk and whose raw value is the persisted spelling — a fifth `.custom` case would
    /// still need the number next to it. The mode stays what the pane falls back to: `nil` *means*
    /// "use the preset", and choosing a preset clears the override, so the toolbar's four choices
    /// and a pane the agent never touched are exactly as they were. Written only by the agent's
    /// `set_pane_width` (`width_px`), which has already refused anything outside 320…2400.
    ///
    /// Decoded with `decodeIfPresent` and encoded **absent** when `nil` — the `share` convention,
    /// for the same reason: a missing key must not read as a width of zero.
    public var customWidth: Double?

    /// Legacy flat-layout weight, with `nil` meaning equal weight. Retained for migration and
    /// wire compatibility. Once a space has a nested ``Space/paneLayout``, each split's fraction
    /// controls placement; the legacy weight does not describe a pane's area in that tree.
    /// Page viewport width remains the separate ``widthMode`` choice.
    public var share: Double?

    public init(
        id: PaneID = .mint(),
        itemID: SidebarItemID,
        widthMode: PaneWidthMode = .contain,
        customWidth: Double? = nil,
        share: Double? = nil
    ) {
        self.id = id
        self.itemID = itemID
        self.widthMode = widthMode
        self.customWidth = customWidth
        self.share = share
    }

    /// The viewport width this pane actually renders its page at, in points: the custom override
    /// when one is set, otherwise the preset's own width.
    ///
    /// The **only** input to rendering, so that "how wide is this pane" has one answer. A renderer
    /// that read ``PaneWidthMode/fixedWidth`` directly would compile clean and silently ignore the
    /// override — the mode answers what the *preset* renders, not what the pane does — which is
    /// why the accessor exists rather than letting callers re-derive it. `nil` means contain: the
    /// page's viewport *is* the pane.
    public var viewportWidth: Double? {
        customWidth ?? widthMode.fixedWidth
    }

    /// Decoded by hand so a pane with no recorded width or share is still valid rather than corrupt.
    ///
    /// Exactly one writer produces such a pane: the v2 → v3 migration, whose input predates
    /// `widthMode` by construction, and the v3 → v4 migration, whose input predates `share`. Both
    /// defaults are the obviously correct answer — `contain` is what every pane did before a width
    /// mode existed, and `nil` (an equal share) is what every pane did before the window was
    /// divided any other way. Making either non-optional would mean a *second* schema bump for a
    /// value with an obviously correct default, which is the ceremony `WorkspaceSchema` reserves
    /// its versions against.
    ///
    /// `customWidth` is the v7 exception to that logic, and decodes `nil` for a different reason:
    /// a v6 file predates the field, so an absent key is the *only* honest reading — and v7 exists
    /// (see `migrateV6`) precisely so an older build refuses the file instead of rewriting it
    /// without the key.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(PaneID.self, forKey: .id)
        itemID = try container.decode(SidebarItemID.self, forKey: .itemID)
        widthMode = try container.decodeIfPresent(PaneWidthMode.self, forKey: .widthMode) ?? .contain
        customWidth = try container.decodeIfPresent(Double.self, forKey: .customWidth)
        share = try container.decodeIfPresent(Double.self, forKey: .share)
    }
}

/// A window owns spaces; spaces own their sidebar items **and their panes**; the window shows the
/// active space's panes.
///
/// The panes used to live here, which made a space a filter over one shared content area: switching
/// spaces swapped the sidebar and left the pages alone. Since schema v3 the panes belong to the
/// space, so `activeSpaceID` is the whole of "which instance am I looking at" — the sidebar and the
/// content both follow it, because both are read *through* the space.
public struct Window: Identifiable, Sendable, Codable, Equatable {
    public let id: WindowID
    public var mode: WindowMode
    public var spaces: [Space]
    public var activeSpaceID: SpaceID?

    public init(
        id: WindowID = .mint(),
        mode: WindowMode = .normal,
        spaces: [Space] = [],
        activeSpaceID: SpaceID? = nil
    ) {
        self.id = id
        self.mode = mode
        self.spaces = spaces
        self.activeSpaceID = activeSpaceID ?? spaces.first?.id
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

    // MARK: Content — always the *active* space's

    /// The panes on screen, in layout order.
    ///
    /// Read through the active space rather than stored, so that exactly one thing decides what the
    /// window is showing — and it cannot disagree with which space is active. A space has *n* panes;
    /// "split view" is the case where n > 1, and zero is legitimate (a space with nothing open).
    public var panes: [ContentPane] { activeSpace?.content ?? [] }

    public var activePane: ContentPane? { activeSpace?.activePane }

    /// The item the active pane is showing.
    public var activeItem: SidebarItem? { activeSpace?.activeItem }

    // MARK: Codable

    /// Decoded by hand so `activeSpaceID` can default to the first space — a window with spaces and
    /// no active one should show something rather than nothing.
    ///
    /// `content` and `activePaneID` are deliberately **not** read here any more. A v2 file still
    /// carrying them is migrated by `WorkspaceMigration.migrateV2`, which moves the panes onto a
    /// space. Tolerating the old location here *as well* would leave two mechanisms for one
    /// transformation, and the schema version would stop meaning what it says — which is the whole
    /// reason this model has versions.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(WindowID.self, forKey: .id)
        mode = try container.decode(WindowMode.self, forKey: .mode)
        spaces = try container.decode([Space].self, forKey: .spaces)
        activeSpaceID = try container.decodeIfPresent(SpaceID.self, forKey: .activeSpaceID)
            ?? spaces.first?.id
    }
}
