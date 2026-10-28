import EngineBridge
import Foundation

/// A position in a space's sidebar: which tier, and where in it.
public struct SidebarPosition: Sendable, Equatable {
    public var tier: SidebarTier
    public var index: Int

    public init(tier: SidebarTier, index: Int) {
        self.tier = tier
        self.index = index
    }
}

/// A reversible change to the workspace.
///
/// Modelled as an object rather than a closure pair so an edit can *capture what it actually
/// did* — `MoveSidebarItemEdit` records where the item came from when it is applied, which is
/// the only reliable way to reverse a reorder.
@MainActor
public protocol WorkspaceEdit: AnyObject {
    /// Shown in the Edit menu ("Undo Move Item").
    var name: String { get }
    @discardableResult func apply(to workspace: inout Workspace) -> Bool
    @discardableResult func revert(on workspace: inout Workspace) -> Bool
}

/// A layout edit restores placement, while keeping the current item, browser and viewport values.
private struct PanePlacementSnapshot {
    var paneIDs: [PaneID]
    var layout: PaneLayout?
    var arrangement: PaneArrangement
    var activePaneID: PaneID?

    init(_ space: Space) {
        paneIDs = space.content.map(\.id)
        layout = space.paneLayout
        arrangement = space.arrangement
        activePaneID = space.activePaneID
    }

    func restore(on space: inout Space, removing insertedID: PaneID? = nil) {
        let current = space.content.filter { $0.id != insertedID }
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        let restoredIDs = Set(paneIDs)
        // An unrelated pane opened after the edit stays present. Its browser is never discarded
        // just to restore an older layout's array order.
        space.content = paneIDs.compactMap { byID[$0] } + current.filter { !restoredIDs.contains($0.id) }
        space.arrangement = arrangement
        _ = space.setPaneLayout(layout?.reconciled(with: space.content, arrangement: arrangement))
        if let activePaneID, space.content.contains(where: { $0.id == activePaneID }) {
            space.activePaneID = activePaneID
        } else if !space.content.contains(where: { $0.id == space.activePaneID }) {
            space.activePaneID = space.content.first?.id
        }
    }
}

public enum PaneLayoutAction: Sendable {
    case move(paneID: PaneID, relativeTo: PaneID, position: PaneDropPosition)
    case place(itemID: SidebarItemID, relativeTo: PaneID, position: PaneDropPosition)
    case toggle(paneID: PaneID)
    case resize(splitID: String, fraction: Double)
    case equalize
}

/// One completed drag or group command is one edit, without copying page or sidebar state.
@MainActor
public final class PaneLayoutEdit: WorkspaceEdit {
    public var name: String {
        switch action {
        case .move, .place: "Move Pane"
        case .toggle: "Rotate Pane Group"
        case .resize: "Resize Panes"
        case .equalize: "Equalize Panes"
        }
    }

    private let spaceID: SpaceID
    private let action: PaneLayoutAction
    private var before: PanePlacementSnapshot?
    private var after: PanePlacementSnapshot?
    private var insertedPane: ContentPane?

    public init(spaceID: SpaceID, action: PaneLayoutAction) {
        self.spaceID = spaceID
        self.action = action
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        guard var space = workspace.space(spaceID) else { return false }
        if let after {
            if let insertedPane, !space.content.contains(where: { $0.id == insertedPane.id }) {
                guard space.item(insertedPane.itemID) != nil else { return false }
                space.insertPane(insertedPane, at: space.content.count, active: false)
            }
            after.restore(on: &space)
            workspace.updateSpace(spaceID) { $0 = space }
            return true
        }

        let original = space
        var changed = false
        switch action {
        case .move(let source, let target, let position):
            changed = space.movePane(source, relativeTo: target, position: position)
        case .place(let itemID, let target, let position):
            guard space.item(itemID) != nil, space.content.contains(where: { $0.id == target }) else { return false }
            let source: PaneID
            if let existing = space.content.first(where: { $0.itemID == itemID }) {
                source = existing.id
            } else {
                let pane = ContentPane(itemID: itemID)
                insertedPane = pane
                space.insertPane(pane, at: space.content.count, active: false)
                source = pane.id
            }
            changed = space.movePane(source, relativeTo: target, position: position) || insertedPane != nil
        case .toggle(let paneID):
            changed = space.togglePaneGroup(containing: paneID)
        case .resize(let splitID, let fraction):
            changed = space.resizePaneSplit(id: splitID, fraction: fraction)
        case .equalize:
            changed = space.equalizePanes()
        }
        guard changed else { return false }
        before = PanePlacementSnapshot(original)
        after = PanePlacementSnapshot(space)
        workspace.updateSpace(spaceID) { $0 = space }
        return true
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard let before, workspace.space(spaceID) != nil else { return false }
        if let insertedPane, let current = workspace.space(spaceID)?.content.first(where: { $0.id == insertedPane.id }) {
            self.insertedPane = current
        }
        workspace.updateSpace(spaceID) { before.restore(on: &$0, removing: insertedPane?.id) }
        return true
    }
}

/// Moves a sidebar item — the operation a drag performs.
///
/// This is the case worth getting right: a move changes **two** things (tier and index), and a
/// naive undo that only restores the tier leaves the item in the wrong place within it.
@MainActor
public final class MoveSidebarItemEdit: WorkspaceEdit {
    public let name = "Move Item"

    private let spaceID: SpaceID
    private let itemID: SidebarItemID
    private let destination: SidebarPosition
    private var origin: SidebarPosition?
    /// The item as it was when the move applied.
    ///
    /// `revert` re-inserts **this value** rather than calling `Space.move`, and that is a bug fix
    /// rather than a preference: a move is a remove-then-insert, and `Space.move`'s index shift is
    /// for a destination expressed *before* the item is removed. Reusing it to restore the original
    /// index re-applied the shift and landed the item one position off — measured with
    /// `SidebarReorderTests`, where undoing "c to the top" produced `a, c, b` instead of `a, b, c`.
    /// The shift was never exercised before because the only callers moved to tier index 0.
    private var movedItem: SidebarItem?

    public init(spaceID: SpaceID, itemID: SidebarItemID, destination: SidebarPosition) {
        self.spaceID = spaceID
        self.itemID = itemID
        self.destination = destination
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        guard let space = workspace.space(spaceID),
              let originTier = space.tier(of: itemID),
              let originIndex = space.items(in: originTier).firstIndex(where: { $0.id == itemID })
        else { return false }

        origin = SidebarPosition(tier: originTier, index: originIndex)
        movedItem = space.item(itemID)

        var moved = false
        workspace.updateSpace(spaceID) { space in
            moved = space.move(itemID, to: destination.tier, at: destination.index) != nil
        }
        return moved
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard let origin, let item = movedItem else { return false }
        var moved = false
        workspace.updateSpace(spaceID) { space in
            // Remove it wherever it is now, then insert it back at the recorded index. Every *other*
            // item keeps its relative order through a move, so the list with the moved item removed
            // is the original list minus that item — which is what makes the recorded index correct.
            _ = space.removeItem(itemID)
            space.insert(item, into: origin.tier, at: origin.index)
            moved = true
        }
        return moved
    }
}

/// Opens a tab — and, on revert, removes it **without archiving**.
///
/// The archiving distinction is the whole point. Undoing "new tab" should leave no trace; if it
/// archived, every undo would quietly populate the archive with tabs the user never meant to
/// keep.
@MainActor
public final class OpenTabEdit: WorkspaceEdit {
    public let name = "New Tab"

    private let spaceID: SpaceID
    private let url: URL?
    private let tier: SidebarTier
    private var createdPaneID: PaneID?
    private var originalPlacement: PanePlacementSnapshot?

    /// The item the last `apply` created, so a caller can act on the new tab.
    public private(set) var createdItemID: SidebarItemID?

    public init(spaceID: SpaceID, url: URL?, tier: SidebarTier = .unpinned) {
        self.spaceID = spaceID
        self.url = url
        self.tier = tier
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        if let space = workspace.space(spaceID) { originalPlacement = PanePlacementSnapshot(space) }
        guard let itemID = workspace.openTab(url: url, in: spaceID, tier: tier) else { return false }
        createdItemID = itemID
        // Read from the space, because the space is what owns the pane the open created.
        createdPaneID = workspace.space(spaceID)?.activePane?.id
        return true
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard let paneID = createdPaneID else { return false }
        guard workspace.closePane(paneID, archiving: false) else { return false }
        if let originalPlacement { workspace.updateSpace(spaceID) { originalPlacement.restore(on: &$0) } }
        return true
    }
}

/// Closes a tab, remembering exactly where it was so undo can put it back.
///
/// "Exactly where" means five things: the item, its tier, its index within that tier, the pane's
/// index, and the pane's width mode. Restoring only the tier is the classic half-undo that leaves a
/// tab in the right section but the wrong place — and a pane that comes back at the wrong *width*
/// is the same class of mistake one level down.
@MainActor
public final class ClosePaneEdit: WorkspaceEdit {
    public let name = "Close Tab"

    private let paneID: PaneID
    /// Whether the close leaves an archive entry. A private space closes without archiving: an
    /// archive entry is workspace state that is written to disk, so archiving there would keep the
    /// very URL the private space exists to forget.
    private let archiving: Bool
    private var removedItem: SidebarItem?
    private var itemSpaceID: SpaceID?
    private var itemTier: SidebarTier?
    private var itemIndex = 0
    private var paneIndex = 0
    private var paneWidth: PaneWidthMode = .contain
    private var removedPane: ContentPane?
    private var originalPlacement: PanePlacementSnapshot?

    public init(paneID: PaneID, archiving: Bool = true) {
        self.paneID = paneID
        self.archiving = archiving
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        guard let space = workspace.spaceContaining(pane: paneID),
              let pane = space.content.first(where: { $0.id == paneID }),
              let item = space.item(pane.itemID)
        else { return false }

        paneIndex = space.content.firstIndex { $0.id == paneID } ?? 0
        paneWidth = pane.widthMode
        removedPane = pane
        originalPlacement = PanePlacementSnapshot(space)
        removedItem = item
        // The pane and the item live in the same space, so one lookup answers both — and it is the
        // *space* that gets recorded, because the revert has to put both of them back into it.
        itemSpaceID = space.id
        itemTier = space.tier(of: pane.itemID)
        if let tier = itemTier {
            itemIndex = space.items(in: tier).firstIndex { $0.id == pane.itemID } ?? 0
        }
        return workspace.closePane(paneID, archiving: archiving)
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard var item = removedItem, let spaceID = itemSpaceID, let tier = itemTier
        else { return false }

        // The browser for this tab was closed when the pane was; clear the handle so the pane
        // creates a fresh one rather than addressing a browser that no longer exists.
        if case .tab(var content) = item.content {
            content.engineTabID = nil
            item.content = .tab(content)
        }

        // Item *and* pane go back into the space, because the space is what owns both.
        workspace.updateSpace(spaceID) {
            $0.insert(item, into: tier, at: itemIndex)
            $0.insertPane(
                removedPane ?? ContentPane(id: paneID, itemID: item.id, widthMode: paneWidth),
                at: paneIndex
            )
            originalPlacement?.restore(on: &$0)
        }
        // The close archived it; the revert un-archives it.
        workspace.removeArchived(item.id)
        return true
    }
}

/// Clears a space's unpinned tier, remembering exactly what it removed so undo can put it back.
///
/// "Tidy" is destructive — one gesture takes a whole section away — so it is reversible for the
/// same reason a close is: the person asked for a tidier sidebar, not for those tabs to be gone
/// for good. What it removes is archived like any close, and the archive entry is dropped again on
/// revert, so ⌘Z leaves the archive exactly as it found it rather than accumulating orphans.
///
/// It records more than ``ClosePaneEdit`` because it removes **many** things: each item, its index
/// in the tier, each pane showing one and that pane's index, and which pane was active. Restoring
/// only the items would put them back in the wrong order, leave the space with no panes showing
/// them, and forget which tab had the focus.
@MainActor
public final class ClearUnpinnedTabsEdit: WorkspaceEdit {
    public let name = "Clear Unpinned Tabs"

    private let spaceID: SpaceID
    /// Whether the removed items leave archive entries — `false` in a private space, where an
    /// archive entry would persist the URL the space exists to forget.
    private let archiving: Bool
    private var removedItems: [SidebarItem] = []
    private var removedPanes: [(pane: ContentPane, index: Int)] = []
    private var activePaneID: PaneID?
    private var originalPlacement: PanePlacementSnapshot?

    public init(spaceID: SpaceID, archiving: Bool = true) {
        self.spaceID = spaceID
        self.archiving = archiving
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        // Nothing to clear is a *failed* edit, not a recorded no-op — otherwise ⌘Z would undo a
        // tidy that never changed anything.
        guard let space = workspace.space(spaceID), !space.unpinned.isEmpty else { return false }

        removedItems = space.unpinned
        let clearedIDs = Set(removedItems.map(\.id))
        // Each pane with the index it *was* at, in content order, so re-inserting at those indices
        // on revert rebuilds the original layout rather than only its length.
        removedPanes = space.content.enumerated().compactMap { index, pane in
            clearedIDs.contains(pane.itemID) ? (pane, index) : nil
        }
        activePaneID = space.activePaneID
        originalPlacement = PanePlacementSnapshot(space)

        workspace.updateSpace(spaceID) { space in
            space.setItems([], in: .unpinned)
            for (pane, _) in removedPanes { space.removePane(pane.id) }
            // `removePane` repairs `activePaneID` only for the pane it removed; removing several
            // can leave it naming a pane that is now gone, so it is settled once, here.
            if !space.content.contains(where: { $0.id == space.activePaneID }) {
                space.activePaneID = space.content.last?.id
            }
        }
        for item in removedItems {
            if archiving { workspace.archive.append(ArchivedItem(item: item)) }
        }
        return true
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard !removedItems.isEmpty else { return false }

        // The browsers were closed with the items; a restored item must start from its address
        // rather than address a browser that no longer exists — the rule `ClosePaneEdit` applies
        // one pane at a time.
        let restored = removedItems.map { item -> SidebarItem in
            guard case .tab(var content) = item.content else { return item }
            content.engineTabID = nil
            var copy = item
            copy.content = .tab(content)
            return copy
        }

        workspace.updateSpace(spaceID) { space in
            for (index, item) in restored.enumerated() {
                space.insert(item, into: .unpinned, at: index)
            }
            for (pane, index) in removedPanes {
                space.insertPane(pane, at: index, active: false)
            }
            originalPlacement?.restore(on: &space)
            // The active pane returns last, and only if it is one of the panes that came back.
            if let activePaneID, space.content.contains(where: { $0.id == activePaneID }) {
                space.activePaneID = activePaneID
            }
        }
        // The clear archived them; the revert un-archives them.
        for item in restored {
            workspace.removeArchived(item.id)
        }
        return true
    }
}

/// Undo/redo over workspace edits.///
/// Arc treats undo as a core subsystem (`ArcUndoManager`, `WindowReducer+Undo`), and so should
/// we — it is also what makes agent actions reversible (`AGENT-SURFACE.md` §8), so the agent
/// surface routes its mutations through here rather than having its own history.
@MainActor
public final class UndoStack {
    private var undoStack: [WorkspaceEdit] = []
    private var redoStack: [WorkspaceEdit] = []

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoName: String? { undoStack.last?.name }
    public var redoName: String? { redoStack.last?.name }

    /// Applies an edit and records it. A failed edit is *not* recorded, so the stack can never
    /// claim to undo something that never happened.
    @discardableResult
    public func perform(_ edit: WorkspaceEdit, on workspace: inout Workspace) -> Bool {
        guard edit.apply(to: &workspace) else { return false }
        undoStack.append(edit)
        redoStack.removeAll()
        return true
    }

    @discardableResult
    public func undo(on workspace: inout Workspace) -> Bool {
        guard let edit = undoStack.popLast() else { return false }
        guard edit.revert(on: &workspace) else {
            undoStack.append(edit)
            return false
        }
        redoStack.append(edit)
        return true
    }

    @discardableResult
    public func redo(on workspace: inout Workspace) -> Bool {
        guard let edit = redoStack.popLast() else { return false }
        guard edit.apply(to: &workspace) else {
            redoStack.append(edit)
            return false
        }
        undoStack.append(edit)
        return true
    }
}
