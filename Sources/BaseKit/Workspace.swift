import EngineBridge
import Foundation

/// An item that was closed. "Close" is not "quit" — the sidebar entry goes away, the item stays
/// recoverable. Arc models the same thing, and it is why `SidebarItemID` is independent of
/// `EngineTabID`: an archived item outlives its browser.
public struct ArchivedItem: Identifiable, Sendable, Codable, Equatable {
    public let id: SidebarItemID
    public var item: SidebarItem
    public var archivedAt: Date

    public init(item: SidebarItem, archivedAt: Date = Date()) {
        self.id = item.id
        self.item = item
        self.archivedAt = archivedAt
    }
}

/// The whole persisted document.
///
/// A single root value rather than scattered stores, because the sidebar's ordering is
/// relational — moving an item between tiers touches a space, which belongs to a window, which
/// belongs to the workspace. One root makes an atomic save and a reversible edit both possible.
public struct Workspace: Sendable, Codable, Equatable {
    public var profiles: [Profile]
    public var windows: [Window]
    public var archive: [ArchivedItem]
    public var workItems: [WorkItem]
    /// Tabs the person chose to retain in agent spaces. Session identities and agent control
    /// never persist; restored retained tabs belong to the person until explicitly handed back.
    public var retainedAgentTabIDs: Set<SidebarItemID>

    public init(profiles: [Profile] = [], windows: [Window] = [], archive: [ArchivedItem] = [],
                workItems: [WorkItem] = [], retainedAgentTabIDs: Set<SidebarItemID> = []) {
        self.profiles = profiles
        self.windows = windows
        self.archive = archive
        self.workItems = workItems
        self.retainedAgentTabIDs = retainedAgentTabIDs
    }

    // MARK: Lookup

    public func profile(_ profileID: EngineProfileID) -> Profile? {
        profiles.first { $0.id == profileID }
    }

    public func window(_ windowID: WindowID) -> Window? {
        windows.first { $0.id == windowID }
    }

    public func space(_ spaceID: SpaceID) -> Space? {
        for window in windows {
            if let space = window.space(spaceID) { return space }
        }
        return nil
    }

    public func windowContaining(space spaceID: SpaceID) -> Window? {
        windows.first { $0.spaces.contains { $0.id == spaceID } }
    }

    public func windowContaining(pane paneID: PaneID) -> Window? {
        windows.first { $0.spaces.contains { $0.content.contains { $0.id == paneID } } }
    }

    /// Which space's content area holds a pane.
    ///
    /// Every pane edit is addressed by pane id — `closePane`, `canClosePane`, undo — and a pane
    /// belongs to exactly one space, so this is the lookup that keeps "which space did I just
    /// change" from being guessed. It searches **every** window, not just the active one: an agent
    /// can address a pane whose window is behind another, and undo has to reach it as well.
    public func spaceContaining(pane paneID: PaneID) -> Space? {
        for window in windows {
            for space in window.spaces where space.content.contains(where: { $0.id == paneID }) {
                return space
            }
        }
        return nil
    }

    public func item(_ itemID: SidebarItemID) -> SidebarItem? {
        windows.lazy.compactMap { $0.item(itemID) }.first
    }

    /// Which space holds an item — needed because edits arrive addressed by item.
    public func spaceContaining(item itemID: SidebarItemID) -> Space? {
        for window in windows {
            for space in window.spaces where space.allItems.contains(where: { $0.id == itemID }) {
                return space
            }
        }
        return nil
    }

    public var allItems: [SidebarItem] { windows.flatMap(\.allItems) }

    /// The durable `si_…` id for either spelling of a tab's identity, or `nil` when nothing matches.
    ///
    /// Identity is the model's fact, not a projection's: the live `tb_…` alias is an engine detail
    /// that the surface canonicalises **before** policy, so the profile rule sees the model id rather
    /// than skipping it (`FIELD-NOTES-9.md` §4). `SidebarItem.matchesIdentity` is the one predicate;
    /// this is the lookup built on it.
    public func itemID(matching rawID: String) -> SidebarItemID? {
        allItems.first(where: { $0.matchesIdentity(rawID) })?.id
    }

    public func archived(_ itemID: SidebarItemID) -> ArchivedItem? {
        archive.first { $0.id == itemID }
    }

    // MARK: Mutation

    @discardableResult
    public mutating func updateSpace(_ spaceID: SpaceID, _ body: (inout Space) -> Void) -> Bool {
        guard let windowIndex = windows.firstIndex(where: { $0.spaces.contains { $0.id == spaceID } }),
              let spaceIndex = windows[windowIndex].spaces.firstIndex(where: { $0.id == spaceID })
        else { return false }
        body(&windows[windowIndex].spaces[spaceIndex])
        return true
    }

    @discardableResult
    public mutating func updateWindow(_ windowID: WindowID, _ body: (inout Window) -> Void) -> Bool {
        guard let index = windows.firstIndex(where: { $0.id == windowID }) else { return false }
        body(&windows[index])
        return true
    }

    /// Opens a tab: creates the sidebar item *and* the pane that shows it.
    ///
    /// Both halves happen together because a tab that is not shown, or a pane showing nothing,
    /// are both invalid states — keeping them in one operation is what stops them drifting.
    @discardableResult
    public mutating func openTab(
        url: URL?,
        in spaceID: SpaceID,
        tier: SidebarTier = .unpinned,
        activate: Bool = true
    ) -> SidebarItemID? {
        guard let windowIndex = windows.firstIndex(where: { $0.spaces.contains { $0.id == spaceID } })
        else { return nil }

        let item = SidebarItem(content: .tab(TabContent(url: url)))
        windows[windowIndex].updateSpace(spaceID) { $0.append(item, to: tier) }
        // The pane goes onto the *space*, which is where the thing that will display it lives.
        windows[windowIndex].updateSpace(spaceID) { $0.addPane(showing: item.id, active: activate) }
        return item.id
    }

    /// Whether closing this pane would leave **its space** with nothing to show.
    ///
    /// A product rule, exposed as a query so a caller can refuse a user's action without
    /// duplicating the reasoning — and so it can be tested without a running browser. Scoped to the
    /// space rather than the window, because the space is what would be left empty: a window with
    /// three empty spaces has nothing to show either, and the rule has to be about the thing the
    /// person is looking at.
    public func canClosePane(_ paneID: PaneID) -> Bool {
        (spaceContaining(pane: paneID)?.content.count ?? 0) > 1
    }

    /// Closes the pane. If nothing else in its space is showing that item, it leaves the sidebar.
    ///
    /// `archiving` distinguishes the two reasons to close a pane. A person closing a tab wants
    /// it recoverable, so it is archived. Undoing "new tab" wants the tab to leave no trace, so
    /// it is discarded — otherwise every undo would silently populate the archive.
    @discardableResult
    public mutating func closePane(_ paneID: PaneID, archiving: Bool = true) -> Bool {
        guard let windowIndex = windows.firstIndex(where: {
                  $0.spaces.contains { $0.content.contains { $0.id == paneID } }
              }),
              let spaceIndex = windows[windowIndex].spaces.firstIndex(where: {
                  $0.content.contains { $0.id == paneID }
              }),
              let pane = windows[windowIndex].spaces[spaceIndex].content.first(where: { $0.id == paneID })
        else { return false }

        // No "leave one pane" guard here: see `canClosePane`. The model must be able to reach
        // zero panes so that undoing a new tab works — and a brand-new space starts there.
        guard windows[windowIndex].spaces[spaceIndex].removePane(paneID) else { return false }

        // The item lives in the same space as the pane, so "is it still shown" is a question about
        // that space's content — an item cannot be displayed from another space, which is what makes
        // the narrower question the correct one rather than merely a conservative one.
        let stillShown = windows[windowIndex].spaces[spaceIndex].content.contains { $0.itemID == pane.itemID }
        if !stillShown, let item = windows[windowIndex].spaces[spaceIndex].item(pane.itemID) {
            windows[windowIndex].spaces[spaceIndex].removeItem(pane.itemID)
            if archiving { archive.append(ArchivedItem(item: item)) }
        }
        return true
    }

    /// Puts an archived item back where it was, as a new tab.
    @discardableResult
    public mutating func restoreArchived(_ itemID: SidebarItemID, into spaceID: SpaceID) -> Bool {
        guard let index = archive.firstIndex(where: { $0.id == itemID }) else { return false }
        let archived = archive.remove(at: index)
        var restored = archived.item
        // A restored tab has no live browser any more; drop the stale engine handle so nothing
        // tries to address a browser that no longer exists.
        if case .tab(var content) = restored.content {
            content.engineTabID = nil
            restored.content = .tab(content)
        }
        guard let windowIndex = windows.firstIndex(where: { $0.spaces.contains { $0.id == spaceID } })
        else {
            archive.insert(archived, at: index)   // put it back; the space is gone
            return false
        }
        windows[windowIndex].updateSpace(spaceID) {
            $0.append(restored, to: .unpinned)
            $0.addPane(showing: restored.id)
        }
        return true
    }

    /// Drops one archive entry.
    ///
    /// Used when an edit is reverted: undoing a close must not leave the archive holding a copy
    /// of something that is on screen again.
    @discardableResult
    public mutating func removeArchived(_ itemID: SidebarItemID) -> Bool {
        let before = archive.count
        archive.removeAll { $0.id == itemID }
        return archive.count != before
    }

    /// Pin ↔ unpin. Favourites (`.topApp`) are a deliberate promotion, so this only cycles the
    /// two tiers that a "pin" gesture means.
    @discardableResult
    public mutating func togglePin(_ itemID: SidebarItemID) -> Bool {
        guard let space = spaceContaining(item: itemID), let tier = space.tier(of: itemID) else { return false }
        let destination: SidebarTier = tier == .pinned ? .unpinned : .pinned

        // The move's result has to be captured *out* of the closure. `updateSpace`'s closure
        // returns `Void`, so `updateSpace`'s own return value only reports that the space was
        // found. The previous form wrote `$0.move(…) != nil` and threw the answer away, which
        // made this return `true` whenever the space existed — a `Bool` that was silently
        // always true, and only a compiler warning to say so.
        var didMove = false
        let foundSpace = updateSpace(space.id) {
            didMove = $0.move(itemID, to: destination, at: 0) != nil
        }
        return foundSpace && didMove
    }

    @discardableResult
    public mutating func addSpace(title: String, profileID: EngineProfileID, to windowID: WindowID) -> SpaceID? {
        guard windows.contains(where: { $0.id == windowID }) else { return nil }
        let space = Space(title: title, profileID: profileID)
        updateWindow(windowID) { $0.spaces.append(space) }
        return space.id
    }

    /// The default profile, i.e. the first non-agent, non-incognito one.
    ///
    /// Agent sessions must never resolve to this (`AGENT-SURFACE.md` §6), which is why the
    /// accessor names the exclusion explicitly instead of just returning `profiles.first`.
    public var defaultProfileID: EngineProfileID? {
        profiles.first { !$0.isAgentProfile && !$0.isIncognito }?.id ?? profiles.first?.id
    }

    public var agentProfileID: EngineProfileID? {
        profiles.first { $0.isAgentProfile }?.id
    }

    /// A fresh workspace: one profile, one window, one space, one empty tab.
    public static func bootstrap(defaultProfileID: EngineProfileID, spaceTitle: String = "Personal") -> Workspace {
        let profile = Profile(id: defaultProfileID, name: "Default")
        var space = Space(title: spaceTitle, profileID: defaultProfileID)
        let item = SidebarItem(content: .tab(TabContent(url: nil)))
        space.append(item, to: .unpinned)
        // The pane is created *with* the space rather than bolted on afterwards: the space owns it
        // now, so a fresh workspace is born consistent rather than fixed up after construction.
        space.addPane(showing: item.id)

        return Workspace(profiles: [profile], windows: [Window(spaces: [space])])
    }

    // MARK: Codable

    /// Hand-written so that **additive** fields do not require a schema bump.
    ///
    /// `archive` arrived after v2 was on disk. A migration that only writes a default is
    /// ceremony; tolerating absence is simpler and keeps `WorkspaceSchema` versions meaningful
    /// for changes that genuinely transform data (v1 → v2 moved favourites between tiers, which
    /// did).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try container.decode([Profile].self, forKey: .profiles)
        windows = try container.decode([Window].self, forKey: .windows)
        archive = try container.decodeIfPresent([ArchivedItem].self, forKey: .archive) ?? []
        workItems = try container.decodeIfPresent([WorkItem].self, forKey: .workItems) ?? []
        retainedAgentTabIDs = try container.decodeIfPresent(Set<SidebarItemID>.self, forKey: .retainedAgentTabIDs) ?? []
    }

    private enum CodingKeys: String, CodingKey { case profiles, windows, archive, workItems, retainedAgentTabIDs }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(profiles, forKey: .profiles)
        try container.encode(windows, forKey: .windows)
        try container.encode(archive, forKey: .archive)
        if !retainedAgentTabIDs.isEmpty {
            try container.encode(retainedAgentTabIDs.sorted { $0.rawValue < $1.rawValue }, forKey: .retainedAgentTabIDs)
        }
        // Private results never leave memory, including when a caller saves Workspace directly.
        let privateProfileIDs = Set(profiles.filter { $0.isIncognito && !$0.isAgentProfile }.map(\.id))
        let durableWork = workItems.filter { item in
            !item.isPrivate && !item.tabIDs.contains { id in
                spaceContaining(item: id).map { privateProfileIDs.contains($0.profileID) } ?? false
            }
        }
        try container.encode(durableWork, forKey: .workItems)
    }
}
