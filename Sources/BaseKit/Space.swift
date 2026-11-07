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

/// A split group's axis. Each branch of a PaneLayout can choose its own arrangement.
/// `PaneWidthMode` separately controls a page's rendered viewport width.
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

/// A named group inside one tier of a space's sidebar.
///
/// Folders do not own their items: `itemIDs` names items that still live in the tier's array, so
/// there is exactly one copy of each tab and moving or removing it cannot leave a second one behind.
/// A folder is collapsed/expanded independently, and that flag is persisted with the space.
public struct SidebarFolder: Identifiable, Sendable, Codable, Equatable {
    public let id: FolderID
    public var title: String
    public var tier: SidebarTier
    public var itemIDs: [SidebarItemID]
    public var isCollapsed: Bool

    public init(
        id: FolderID = .mint(),
        title: String,
        tier: SidebarTier = .unpinned,
        itemIDs: [SidebarItemID] = [],
        isCollapsed: Bool = false
    ) {
        self.id = id
        self.title = title
        self.tier = tier
        self.itemIDs = itemIDs
        self.isCollapsed = isCollapsed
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
    /// Optional grouping over the three tiers. Empty for a space that has never had a folder.
    public var folders: [SidebarFolder]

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
    public var content: [ContentPane] {
        didSet {
            // Ordinary tab creation, close, startup recovery and undo all edit this list. Keep
            // the placement tree in step without replacing any existing pane or browser value.
            if let paneLayout {
                self.paneLayout = paneLayout.reconciled(with: content, arrangement: arrangement)
                arrangement = self.paneLayout?.arrangement ?? arrangement
            }
        }
    }
    public var activePaneID: PaneID?

    /// How the panes in `content` are laid out. See ``PaneArrangement``.
    public var arrangement: PaneArrangement

    /// Optional so older flat documents retain their exact pane/share values until rearranged.
    public private(set) var paneLayout: PaneLayout?

    public var effectivePaneLayout: PaneLayout? {
        paneLayout ?? PaneLayout.flat(panes: content, arrangement: arrangement)
    }

    public init(
        id: SpaceID = .mint(),
        title: String,
        profileID: EngineProfileID,
        theme: SpaceTheme = .default,
        topApps: [SidebarItem] = [],
        pinned: [SidebarItem] = [],
        unpinned: [SidebarItem] = [],
        folders: [SidebarFolder] = [],
        content: [ContentPane] = [],
        activePaneID: PaneID? = nil,
        arrangement: PaneArrangement = .row,
        paneLayout: PaneLayout? = nil
    ) {
        self.id = id
        self.title = title
        self.profileID = profileID
        self.theme = theme
        self.topApps = topApps
        self.pinned = pinned
        self.unpinned = unpinned
        self.folders = folders
        self.content = content
        self.activePaneID = activePaneID ?? content.first?.id
        self.arrangement = arrangement
        self.paneLayout = paneLayout?.isValid == true
            ? paneLayout?.reconciled(with: content, arrangement: arrangement) : nil
        if let paneLayout = self.paneLayout { _ = setPaneLayout(paneLayout) }
    }

    public var isEmpty: Bool {
        topApps.isEmpty && pinned.isEmpty && unpinned.isEmpty && folders.isEmpty
    }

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

    /// Accepts only a complete placement of this space's existing panes, once each.
    @discardableResult
    public mutating func setPaneLayout(_ layout: PaneLayout?) -> Bool {
        if let layout {
            guard layout.isValid, layout.paneIDs.count == content.count,
                  Set(layout.paneIDs) == Set(content.map(\.id)) else { return false }
            let byID = Dictionary(uniqueKeysWithValues: content.map { ($0.id, $0) })
            content = layout.paneIDs.compactMap { byID[$0] }
            arrangement = layout.arrangement ?? arrangement
        }
        paneLayout = layout
        return true
    }

    @discardableResult
    public mutating func movePane(_ source: PaneID, relativeTo target: PaneID, position: PaneDropPosition) -> Bool {
        guard let changed = effectivePaneLayout?.moving(source, relativeTo: target, position: position) else { return false }
        return setPaneLayout(changed)
    }

    @discardableResult
    public mutating func togglePaneGroup(containing paneID: PaneID) -> Bool {
        guard let changed = effectivePaneLayout?.togglingGroup(containing: paneID) else { return false }
        return setPaneLayout(changed)
    }

    @discardableResult
    public mutating func resizePaneSplit(id: String, fraction: Double) -> Bool {
        guard let changed = effectivePaneLayout?.resizing(splitID: id, fraction: fraction) else { return false }
        return setPaneLayout(changed)
    }

    @discardableResult
    public mutating func equalizePanes() -> Bool {
        guard let changed = effectivePaneLayout?.equalized() else { return false }
        return setPaneLayout(changed)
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

    // MARK: Folders

    public func folders(in tier: SidebarTier) -> [SidebarFolder] {
        folders.filter { $0.tier == tier }
    }

    public func folder(_ id: FolderID) -> SidebarFolder? {
        folders.first { $0.id == id }
    }

    public func folderContaining(_ itemID: SidebarItemID) -> SidebarFolder? {
        folders.first { $0.itemIDs.contains(itemID) }
    }

    @discardableResult
    public mutating func addFolder(title: String, tier: SidebarTier = .unpinned) -> FolderID {
        let folder = SidebarFolder(title: title, tier: tier)
        folders.append(folder)
        return folder.id
    }

    @discardableResult
    public mutating func renameFolder(_ id: FolderID, to title: String) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        folders[index].title = trimmed
        return true
    }

    @discardableResult
    public mutating func removeFolder(_ id: FolderID) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return false }
        folders.remove(at: index)
        return true
    }

    public mutating func setFolderCollapsed(_ id: FolderID, _ collapsed: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].isCollapsed = collapsed
    }

    public mutating func toggleFolder(_ id: FolderID) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].isCollapsed.toggle()
    }

    public mutating func setAllFoldersCollapsed(_ collapsed: Bool) {
        for index in folders.indices { folders[index].isCollapsed = collapsed }
    }

    /// Puts an item into a folder, moving it to that folder's tier first when it came from another
    /// one. The item remains a member of the tier array; the folder stores only its id.
    @discardableResult
    public mutating func move(_ itemID: SidebarItemID, toFolder folderID: FolderID) -> Bool {
        guard let folderIndex = folders.firstIndex(where: { $0.id == folderID }),
              let originTier = tier(of: itemID) else { return false }
        let destinationTier = folders[folderIndex].tier
        if originTier != destinationTier {
            guard let moved = removeItem(itemID) else { return false }
            insert(moved, into: destinationTier, at: items(in: destinationTier).count)
        }
        for index in folders.indices { folders[index].itemIDs.removeAll { $0 == itemID } }
        folders[folderIndex].itemIDs.append(itemID)
        return true
    }

    public mutating func removeFromFolder(_ itemID: SidebarItemID) {
        for index in folders.indices { folders[index].itemIDs.removeAll { $0 == itemID } }
    }

    /// The loose items in a tier — those not inside a folder. The sidebar renders folders first and
    /// then these, so an item is never drawn twice.
    public func looseItems(in tier: SidebarTier) -> [SidebarItem] {
        let grouped = Set(folders.flatMap(\.itemIDs))
        return items(in: tier).filter { !grouped.contains($0.id) }
    }

    /// Removes an item from wherever it currently lives and returns it.
    @discardableResult
    public mutating func removeItem(_ itemID: SidebarItemID) -> SidebarItem? {
        guard let tier = tier(of: itemID) else { return nil }
        var list = items(in: tier)
        guard let index = list.firstIndex(where: { $0.id == itemID }) else { return nil }
        let removed = list.remove(at: index)
        setItems(list, in: tier)
        removeFromFolder(itemID)
        return removed
    }

    public mutating func insert(_ item: SidebarItem, into tier: SidebarTier, at index: Int) {
        var list = items(in: tier)
        list.insert(item, at: min(max(index, 0), list.count))
        setItems(list, in: tier)
        #if DEBUG
        Invariants.checkSpace(self, "after insert")
        #endif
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
    /// Missing layout fields retain the old flat row/column and share values. A recorded nested
    /// layout must name this space's panes exactly once; corrupt placement is not silently flattened.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SpaceID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        profileID = try container.decode(EngineProfileID.self, forKey: .profileID)
        theme = try container.decodeIfPresent(SpaceTheme.self, forKey: .theme) ?? .default
        topApps = try container.decodeIfPresent([SidebarItem].self, forKey: .topApps) ?? []
        pinned = try container.decodeIfPresent([SidebarItem].self, forKey: .pinned) ?? []
        unpinned = try container.decodeIfPresent([SidebarItem].self, forKey: .unpinned) ?? []
        folders = try container.decodeIfPresent([SidebarFolder].self, forKey: .folders) ?? []
        content = try container.decodeIfPresent([ContentPane].self, forKey: .content) ?? []
        activePaneID = try container.decodeIfPresent(PaneID.self, forKey: .activePaneID)
            ?? content.first?.id
        arrangement = try container.decodeIfPresent(PaneArrangement.self, forKey: .arrangement) ?? .row
        paneLayout = try container.decodeIfPresent(PaneLayout.self, forKey: .paneLayout)
        if let paneLayout {
            guard paneLayout.paneIDs.count == content.count,
                  Set(paneLayout.paneIDs) == Set(content.map(\.id)) else {
                throw DecodingError.dataCorruptedError(forKey: .paneLayout, in: container,
                    debugDescription: "Pane layout does not match this space's panes")
            }
            let byID = Dictionary(uniqueKeysWithValues: content.map { ($0.id, $0) })
            content = paneLayout.paneIDs.compactMap { byID[$0] }
            arrangement = paneLayout.arrangement ?? arrangement
        }
    }
}
