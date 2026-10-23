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

    public init(
        id: SpaceID = .mint(),
        title: String,
        profileID: EngineProfileID,
        theme: SpaceTheme = .default,
        topApps: [SidebarItem] = [],
        pinned: [SidebarItem] = [],
        unpinned: [SidebarItem] = []
    ) {
        self.id = id
        self.title = title
        self.profileID = profileID
        self.theme = theme
        self.topApps = topApps
        self.pinned = pinned
        self.unpinned = unpinned
    }

    public var isEmpty: Bool { topApps.isEmpty && pinned.isEmpty && unpinned.isEmpty }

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
}
