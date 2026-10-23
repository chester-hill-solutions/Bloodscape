import EngineBridge
import Foundation

/// A space's visual identity.
///
/// Arc's `SpaceStyleEditor` / `WindowThemeUI` and the recovered `themeColor` /
/// `gradientNormMax` / `gradientNormMean` symbols (`re/DECOMPILE-TARGETS.md` §3) show that a
/// space's accent is *derived from content*, not just chosen. So the model stores an
/// identifier plus an optional derived accent, rather than baking in a palette.
public struct SpaceTheme: Sendable, Codable, Equatable {
    public var identifier: String
    public var accentHex: String?

    public init(identifier: String = "default", accentHex: String? = nil) {
        self.identifier = identifier
        self.accentHex = accentHex
    }

    public static let `default` = SpaceTheme()
}

/// How a space arranges its panes: side by side, or stacked.
///
/// A property of the **space**, not of a pane, because it describes one content area: a space is
/// either a row or a column of its *n* panes, and there is no nesting (a pane is never itself a
/// split). Arc models the same choice as a per-window `SplitView`; ours keeps the flat pane list
/// (`Space.content`) and puts the single choice here, which is what keeps a split *tree* reachable
/// later without rewriting the list every call site already depends on.
///
/// **Not** to be confused with `PaneWidthMode`, and the different names exist so they cannot be.
/// That field is how wide a *page* renders — a viewport preset, per pane. This one is how the
/// *window* is divided. Collapsing the two is the drift this model keeps deleting, so the second
/// axis to arrive is called `arrangement` rather than anything "width"- or "orientation"-shaped.
public enum PaneArrangement: String, Sendable, Codable, CaseIterable {
    /// Panes side by side, left to right. What the content area has always been, and what the
    /// v3 → v4 migration defaults to.
    case row

    /// Panes stacked, top to bottom.
    case column

    /// What a person sees in a menu or a status line.
    public var label: String {
        switch self {
        case .row: "Side by side"
        case .column: "Stacked"
        }
    }

    /// The other arrangement.
    ///
    /// A two-way toggle is the whole of the choice, so `next` would be ceremony — `cyclePaneWidth`
    /// needs a cycle because it walks four presets. Naming it here rather than in the controller is
    /// what keeps the one place that flips it from spelling the pair out a second time.
    public var toggled: PaneArrangement {
        switch self {
        case .row: .column
        case .column: .row
        }
    }
}

/// A space: the container that makes Arc's sidebar a three-tier list.
public struct Space: Identifiable, Sendable, Codable, Equatable {
    public let id: SpaceID
    public var title: String
    public var profileID: EngineProfileID
    public var theme: SpaceTheme

    /// The three tiers, each ordered. Order *is* the model — an item's tier is which list it is
    /// in, and its position is its index, so there is exactly one source of truth.
    public var topApps: [SidebarItem]
    public var pinned: [SidebarItem]
    public var unpinned: [SidebarItem]

    /// The panes showing this space's items, in layout order, and which of them is active.
    ///
    /// These live on the **space**, not on the window. A space is a browsing context: its sidebar
    /// items and the panes displaying them are one thing, so switching spaces has to swap both.
    /// Until schema v3 they lived on `Window`, and the result was that switching a space changed
    /// the sidebar while the content kept showing the *previous* space's tabs — a space that
    /// behaved like a filter over one shared set of panes rather than a separate instance.
    ///
    /// A space has *n* panes; "split view" is simply the case where n > 1. There is no two-pane
    /// assumption anywhere, and **zero is a legitimate state** — a space with nothing open.
    public var content: [ContentPane]
    public var activePaneID: PaneID?

    /// How the panes in `content` are laid out. See ``PaneArrangement``.
    public var arrangement: PaneArrangement

    public init(
        id: SpaceID = .mint(),
        title: String,
        profileID: EngineProfileID,
        theme: SpaceTheme = .default,
        topApps: [SidebarItem] = [],
        pinned: [SidebarItem] = [],
        unpinned: [SidebarItem] = [],
        content: [ContentPane] = [],
        activePaneID: PaneID? = nil,
        arrangement: PaneArrangement = .row
    ) {
        self.id = id
        self.title = title
        self.profileID = profileID
        self.theme = theme
        self.topApps = topApps
        self.pinned = pinned
        self.unpinned = unpinned
        self.content = content
        self.activePaneID = activePaneID ?? content.first?.id
        self.arrangement = arrangement
    }

    public var isEmpty: Bool { topApps.isEmpty && pinned.isEmpty && unpinned.isEmpty }

    // MARK: Panes

    /// The pane that is showing, if any.
    ///
    /// Falls back to the first pane when the recorded id no longer names one, so a space whose
    /// active pane went away reports *something* rather than nothing.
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
    /// An earlier version refused to leave the space with no panes. That is the right *product*
    /// rule and the wrong *model* invariant: undoing the first tab has to be able to reach zero,
    /// so enforcing it here made undo impossible. The rule now lives in
    /// ``Workspace/canClosePane(_:)`` where a caller can apply it to a user's intent — and a
    /// brand-new space genuinely starts with no panes.
    @discardableResult
    public mutating func removePane(_ paneID: PaneID) -> Bool {
        guard content.contains(where: { $0.id == paneID }) else { return false }
        content.removeAll { $0.id == paneID }
        if activePaneID == paneID { activePaneID = content.last?.id }
        return true
    }

    public func items(in tier: SidebarTier) -> [SidebarItem] {
        switch tier {
        case .topApp: topApps
        case .pinned: pinned
        case .unpinned: unpinned
        }
    }

    public var allItems: [SidebarItem] { topApps + pinned + unpinned }

    public func item(_ itemID: SidebarItemID) -> SidebarItem? {
        allItems.first { $0.id == itemID }
    }

    public func tier(of itemID: SidebarItemID) -> SidebarTier? {
        for tier in SidebarTier.allCases where items(in: tier).contains(where: { $0.id == itemID }) {
            return tier
        }
        return nil
    }

    /// Removes an item from wherever it currently lives and returns it.
    @discardableResult
    public mutating func removeItem(_ itemID: SidebarItemID) -> SidebarItem? {
        guard let tier = tier(of: itemID) else { return nil }
        var list = items(in: tier)
        guard let index = list.firstIndex(where: { $0.id == itemID }) else { return nil }
        let removed = list.remove(at: index)
        setItems(list, in: tier)
        return removed
    }

    public mutating func insert(_ item: SidebarItem, into tier: SidebarTier, at index: Int) {
        var list = items(in: tier)
        list.insert(item, at: min(max(index, 0), list.count))
        setItems(list, in: tier)
    }

    public mutating func append(_ item: SidebarItem, to tier: SidebarTier) {
        insert(item, into: tier, at: items(in: tier).count)
    }

    /// The single operation a drag performs: remove from wherever it was, insert where it
    /// landed. Returns the previous position so the caller can build a reversible edit —
    /// undo must restore *both* the tier and the index, which is easy to get wrong.
    @discardableResult
    public mutating func move(
        _ itemID: SidebarItemID,
        to destinationTier: SidebarTier,
        at destinationIndex: Int
    ) -> (tier: SidebarTier, index: Int)? {
        guard let originTier = tier(of: itemID) else { return nil }
        let originIndex = items(in: originTier).firstIndex { $0.id == itemID } ?? 0
        guard let item = removeItem(itemID) else { return nil }

        // Removing from the same tier shifts everything after it left by one.
        var index = destinationIndex
        if originTier == destinationTier && originIndex < destinationIndex {
            index -= 1
        }
        insert(item, into: destinationTier, at: index)
        return (originTier, originIndex)
    }

    /// Replaces a tier's contents.
    ///
    /// Public because callers legitimately need to rewrite an item *in place* (attaching an
    /// engine handle, updating an address). Every path still goes through `SidebarTier`, so an
    /// item cannot end up in two lists at once.
    public mutating func setItems(_ list: [SidebarItem], in tier: SidebarTier) {
        switch tier {
        case .topApp: topApps = list
        case .pinned: pinned = list
        case .unpinned: unpinned = list
        }
    }

    // MARK: Codable

    /// Decoded by hand, for the same reason `Window` was: a space that carries no panes is valid.
    ///
    /// This is what lets a space be *created empty* — `addSpace` writes a space with no content,
    /// and the next load must not treat that as damage. It also keeps a v3 file readable by a
    /// build that has not yet learned a later additive field, which is the property the two
    /// hand-written decoders in this module exist to provide.
    ///
    /// `arrangement` is the newest such field, and it is decoded the same tolerant way: a space with
    /// no recorded arrangement reads as `.row`, because that is what the content area *was* before
    /// the field existed. Exactly one writer produces such a space — the v3 → v4 migration, whose
    /// input predates it by construction — so `decodeIfPresent` is the whole of the migration's work
    /// here (see `WorkspaceMigration.migrateV3`).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SpaceID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        profileID = try container.decode(EngineProfileID.self, forKey: .profileID)
        theme = try container.decodeIfPresent(SpaceTheme.self, forKey: .theme) ?? .default
        topApps = try container.decodeIfPresent([SidebarItem].self, forKey: .topApps) ?? []
        pinned = try container.decodeIfPresent([SidebarItem].self, forKey: .pinned) ?? []
        unpinned = try container.decodeIfPresent([SidebarItem].self, forKey: .unpinned) ?? []
        content = try container.decodeIfPresent([ContentPane].self, forKey: .content) ?? []
        activePaneID = try container.decodeIfPresent(PaneID.self, forKey: .activePaneID)
            ?? content.first?.id
        arrangement = try container.decodeIfPresent(PaneArrangement.self, forKey: .arrangement) ?? .row
    }
}
