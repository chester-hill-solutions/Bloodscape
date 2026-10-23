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

        var moved = false
        workspace.updateSpace(spaceID) { space in
            moved = space.move(itemID, to: destination.tier, at: destination.index) != nil
        }
        return moved
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard let origin else { return false }
        var moved = false
        workspace.updateSpace(spaceID) { space in
            moved = space.move(itemID, to: origin.tier, at: origin.index) != nil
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

    /// The item the last `apply` created, so a caller can act on the new tab.
    public private(set) var createdItemID: SidebarItemID?

    public init(spaceID: SpaceID, url: URL?, tier: SidebarTier = .unpinned) {
        self.spaceID = spaceID
        self.url = url
        self.tier = tier
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        guard let itemID = workspace.openTab(url: url, in: spaceID, tier: tier) else { return false }
        createdItemID = itemID
        // Read from the space, because the space is what owns the pane the open created.
        createdPaneID = workspace.space(spaceID)?.activePane?.id
        return true
    }

    @discardableResult
    public func revert(on workspace: inout Workspace) -> Bool {
        guard let paneID = createdPaneID else { return false }
        return workspace.closePane(paneID, archiving: false)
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
    private var removedItem: SidebarItem?
    private var itemSpaceID: SpaceID?
    private var itemTier: SidebarTier?
    private var itemIndex = 0
    private var paneIndex = 0
    private var paneWidth: PaneWidthMode = .contain

    public init(paneID: PaneID) {
        self.paneID = paneID
    }

    @discardableResult
    public func apply(to workspace: inout Workspace) -> Bool {
        guard let space = workspace.spaceContaining(pane: paneID),
              let pane = space.content.first(where: { $0.id == paneID }),
              let item = space.item(pane.itemID)
        else { return false }

        paneIndex = space.content.firstIndex { $0.id == paneID } ?? 0
        paneWidth = pane.widthMode
        removedItem = item
        // The pane and the item live in the same space, so one lookup answers both — and it is the
        // *space* that gets recorded, because the revert has to put both of them back into it.
        itemSpaceID = space.id
        itemTier = space.tier(of: pane.itemID)
        if let tier = itemTier {
            itemIndex = space.items(in: tier).firstIndex { $0.id == pane.itemID } ?? 0
        }
        return workspace.closePane(paneID, archiving: true)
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
                ContentPane(id: paneID, itemID: item.id, widthMode: paneWidth),
                at: paneIndex
            )
        }
        // The close archived it; the revert un-archives it.
        workspace.removeArchived(item.id)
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
