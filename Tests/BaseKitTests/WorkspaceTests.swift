import EngineBridge
import XCTest

@testable import BaseKit

/// M1's exit criteria (`ROADMAP.md`) are all here: state round-trips to disk, a migration test
/// exists, and reordering an item across containers is undoable.
final class WorkspaceTests: XCTestCase {

    // MARK: Fixtures

    private func makeWorkspace() -> (Workspace, SpaceID, [SidebarItemID]) {
        let profileID = EngineProfileID(rawValue: "pf_test")
        let profile = Profile(id: profileID, name: "Default")

        let a = SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.example"))))
        let b = SidebarItem(content: .tab(TabContent(url: URL(string: "https://b.example"))))
        let c = SidebarItem(content: .easel(EaselContent(title: "Scratch")))

        let space = Space(
            id: SpaceID(rawValue: "sp_test"),
            title: "Personal",
            profileID: profileID,
            topApps: [a],
            pinned: [b],
            unpinned: [c]
        )
        let window = Window(id: WindowID(rawValue: "ws_test"), spaces: [space])
        return (Workspace(profiles: [profile], windows: [window]), space.id, [a.id, b.id, c.id])
    }

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
    }

    // MARK: Round-trip

    func testWorkspaceRoundTripsThroughDisk() throws {
        let (workspace, _, _) = makeWorkspace()
        let store = WorkspaceStore(url: temporaryURL("workspace.json"))

        try store.save(workspace)
        let loaded = try store.load()

        XCTAssertEqual(loaded, workspace, "a saved workspace must load back identically")
    }

    func testOrderIsPreserved() throws {
        let (workspace, spaceID, _) = makeWorkspace()
        let store = WorkspaceStore(url: temporaryURL("order.json"))
        try store.save(workspace)

        let loaded = try store.load()
        let space = try XCTUnwrap(loaded.space(spaceID))
        XCTAssertEqual(space.topApps.count, 1)
        XCTAssertEqual(space.pinned.count, 1)
        XCTAssertEqual(space.unpinned.count, 1)
    }

    // MARK: Migration

    func testMigratesV1FavouritesIntoTopApps() throws {
        // A v1 document: favourites were a boolean on the item, and there was no topApps tier.
        let v1 = """
        {
          "schemaVersion": 1,
          "document": {
            "profiles": [
              { "id": { "rawValue": "pf_test" }, "name": "Default",
                "isIncognito": false, "isAgentProfile": false }
            ],
            "windows": [
              {
                "id": { "rawValue": "ws_test" },
                "mode": "normal",
                "activeSpaceID": { "rawValue": "sp_test" },
                "spaces": [
                  {
                    "id": { "rawValue": "sp_test" },
                    "title": "Personal",
                    "profileID": { "rawValue": "pf_test" },
                    "pinned": [
                      { "id": { "rawValue": "si_fav" },
                        "content": { "kind": "tab", "value": { "url": "https://fav.example", "isAudible": false } },
                        "isFavorite": true, "isArchived": false },
                      { "id": { "rawValue": "si_plain" },
                        "content": { "kind": "tab", "value": { "url": "https://plain.example", "isAudible": false } },
                        "isFavorite": false, "isArchived": false }
                    ],
                    "unpinned": []
                  }
                ]
              }
            ]
          }
        }
        """

        let url = temporaryURL("v1.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(v1.utf8).write(to: url)

        let loaded = try WorkspaceStore(url: url).load()
        let space = try XCTUnwrap(loaded.space(SpaceID(rawValue: "sp_test")))

        XCTAssertEqual(space.topApps.map(\.id.rawValue), ["si_fav"],
                       "the v1 favourite should have been promoted into topApps")
        XCTAssertEqual(space.pinned.map(\.id.rawValue), ["si_plain"],
                       "the non-favourite should have stayed pinned")
        XCTAssertTrue(space.unpinned.isEmpty)
        // v1 predates the panes entirely, so the migration gives the space none — deliberately, not
        // as a hole: the window renders the space's empty state, and the first thing a person does is
        // open a tab. Inventing a pane would mean guessing which of their tabs should be on screen.
        XCTAssertTrue(space.content.isEmpty, "a v1 space migrates with no panes")
        XCTAssertTrue(loaded.windows[0].panes.isEmpty)
    }

    func testRefusesNewerSchemaRatherThanGuessing() throws {
        let url = temporaryURL("future.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(#"{ "schemaVersion": 999, "document": {} }"#.utf8).write(to: url)

        XCTAssertThrowsError(try WorkspaceStore(url: url).load()) { error in
            XCTAssertEqual(error as? StoreError, .unsupportedVersion(999))
        }
    }

    // MARK: Cross-tier move + undo

    @MainActor
    func testMovingAnItemAcrossTiersIsUndoable() throws {
        var (workspace, spaceID, ids) = makeWorkspace()
        let (itemID, pinnedID) = (ids[0], ids[1])
        let undoStack = UndoStack()

        // Move the topApp item down into `unpinned`, at index 0.
        let edit = MoveSidebarItemEdit(
            spaceID: spaceID,
            itemID: itemID,
            destination: SidebarPosition(tier: .unpinned, index: 0)
        )
        XCTAssertTrue(undoStack.perform(edit, on: &workspace))

        var space = try XCTUnwrap(workspace.space(spaceID))
        XCTAssertTrue(space.topApps.isEmpty, "item should have left topApps")
        XCTAssertEqual(space.unpinned.first?.id, itemID, "item should be first in unpinned")
        XCTAssertEqual(space.tier(of: pinnedID), .pinned, "other items must not move")

        // Undo must restore the tier *and* the index.
        XCTAssertTrue(undoStack.undo(on: &workspace))
        space = try XCTUnwrap(workspace.space(spaceID))
        XCTAssertEqual(space.topApps.map(\.id), [itemID], "undo must restore the original tier")
        XCTAssertTrue(space.unpinned.count == 1, "undo must remove it from the destination")

        // Redo returns to the moved state.
        XCTAssertTrue(undoStack.redo(on: &workspace))
        space = try XCTUnwrap(workspace.space(spaceID))
        XCTAssertTrue(space.topApps.isEmpty)
        XCTAssertEqual(space.unpinned.first?.id, itemID)
    }

    @MainActor
    func testReorderWithinTheSameTierIsUndoable() throws {
        let profileID = EngineProfileID(rawValue: "pf_test")
        let items = (0..<3).map { index in
            SidebarItem(content: .tab(TabContent(url: URL(string: "https://\(index).example"))))
        }
        let space = Space(
            id: SpaceID(rawValue: "sp_reorder"),
            title: "S",
            profileID: profileID,
            unpinned: items
        )
        var workspace = Workspace(
            profiles: [Profile(id: profileID, name: "Default")],
            windows: [Window(id: WindowID(rawValue: "ws_reorder"), spaces: [space])]
        )
        let spaceID = space.id
        let undoStack = UndoStack()

        // Move the first item to the end — the index-shift case, which is where naive undo breaks.
        let edit = MoveSidebarItemEdit(
            spaceID: spaceID,
            itemID: items[0].id,
            destination: SidebarPosition(tier: .unpinned, index: 3)
        )
        XCTAssertTrue(undoStack.perform(edit, on: &workspace))

        var current = try XCTUnwrap(workspace.space(spaceID))
        XCTAssertEqual(current.unpinned.map(\.id), [items[1].id, items[2].id, items[0].id])

        XCTAssertTrue(undoStack.undo(on: &workspace))
        current = try XCTUnwrap(workspace.space(spaceID))
        XCTAssertEqual(current.unpinned.map(\.id), items.map(\.id),
                       "undo must restore the original order exactly")
    }

    @MainActor
    func testFailedEditIsNotRecorded() throws {
        var (workspace, spaceID, _) = makeWorkspace()
        let stack = UndoStack()

        // Address a space that does not exist.
        let edit = MoveSidebarItemEdit(
            spaceID: SpaceID(rawValue: "sp_missing"),
            itemID: SidebarItemID(rawValue: "si_missing"),
            destination: SidebarPosition(tier: .pinned, index: 0)
        )

        XCTAssertFalse(stack.perform(edit, on: &workspace))
        XCTAssertFalse(stack.canUndo, "the stack must not claim to undo something that never happened")
        XCTAssertNotNil(workspace.space(spaceID), "the workspace must be untouched")
    }

    // MARK: Edit types

    @MainActor
    func testOpenTabEditRoundTripsWithoutArchiving() throws {
        var (workspace, spaceID, _) = makeWorkspace()
        let windowID = workspace.windows[0].id
        let stack = UndoStack()
        let itemsBefore = workspace.space(spaceID)!.unpinned.count
        let panesBefore = workspace.window(windowID)!.panes.count

        let edit = OpenTabEdit(spaceID: spaceID, url: URL(string: "https://new.example"))
        XCTAssertTrue(stack.perform(edit, on: &workspace))
        XCTAssertEqual(workspace.space(spaceID)!.unpinned.count, itemsBefore + 1)
        XCTAssertEqual(workspace.window(windowID)!.panes.count, panesBefore + 1)

        XCTAssertTrue(stack.undo(on: &workspace))
        XCTAssertEqual(workspace.space(spaceID)!.unpinned.count, itemsBefore)
        XCTAssertEqual(workspace.window(windowID)!.panes.count, panesBefore)
        XCTAssertTrue(workspace.archive.isEmpty,
                      "undoing a new tab must leave no archive entry — otherwise every undo quietly fills it")
    }

    @MainActor
    func testOpenTabEditFailsForAMissingSpace() throws {
        var (workspace, _, _) = makeWorkspace()
        let stack = UndoStack()
        let edit = OpenTabEdit(spaceID: SpaceID(rawValue: "sp_nope"), url: nil)
        XCTAssertFalse(stack.perform(edit, on: &workspace))
        XCTAssertFalse(stack.canUndo, "a failed edit must not enter the history")
    }

    /// The case a half-undo gets wrong: restoring the tier but not the index leaves the tab in
    /// the right section and the wrong place.
    @MainActor
    func testClosePaneEditRestoresTierAndIndex() throws {
        let profileID = EngineProfileID(rawValue: "pf_t")
        var space = Space(id: SpaceID(rawValue: "sp_t"), title: "S", profileID: profileID)
        var itemIDs: [SidebarItemID] = []
        for index in 0..<3 {
            let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://\(index).example"))))
            itemIDs.append(item.id)
            space.append(item, to: .unpinned)
        }
        // Panes go onto the space *before* the window is built, because the space is what owns them.
        for id in itemIDs { space.addPane(showing: id) }
        let window = Window(id: WindowID(rawValue: "ws_t"), spaces: [space])
        let paneIDs = window.panes.map(\.id)

        var workspace = Workspace(profiles: [Profile(id: profileID, name: "D")], windows: [window])
        let spaceID = space.id
        let windowID = window.id
        let stack = UndoStack()

        XCTAssertTrue(stack.perform(ClosePaneEdit(paneID: paneIDs[1]), on: &workspace))
        XCTAssertEqual(workspace.space(spaceID)!.unpinned.map(\.id), [itemIDs[0], itemIDs[2]])
        XCTAssertEqual(workspace.window(windowID)!.panes.map(\.id), [paneIDs[0], paneIDs[2]])
        XCTAssertEqual(workspace.archive.count, 1, "a person closing a tab expects it recoverable")

        XCTAssertTrue(stack.undo(on: &workspace))
        XCTAssertEqual(workspace.space(spaceID)!.unpinned.map(\.id), itemIDs,
                       "the item must return to its original index, not merely its tier")
        XCTAssertEqual(workspace.window(windowID)!.panes.map(\.id), paneIDs,
                       "the pane must return to its original position")
        XCTAssertTrue(workspace.archive.isEmpty, "undo must drop the archive entry it created")
    }

    /// Undo re-creates the browser from the stored address, so the restored item must not still
    /// point at a browser that was closed.
    @MainActor
    func testClosePaneEditRevertClearsTheEngineHandle() throws {
        var (workspace, spaceID, _) = makeWorkspace()
        let windowID = workspace.windows[0].id

        // Two things the fixture does not give us: a pane to close (a window may legitimately
        // have none), and a *tab* — its unpinned item is an easel, and only tabs have engine
        // handles.
        let itemID = try XCTUnwrap(workspace.allItems.first { $0.url != nil }?.id)
        let tier = try XCTUnwrap(workspace.spaceContaining(item: itemID)?.tier(of: itemID))
        workspace.updateSpace(spaceID) { $0.addPane(showing: itemID) }
        let paneID = try XCTUnwrap(workspace.window(windowID)?.activePane?.id)

        // Attach a live engine handle, as a running browser would.
        workspace.updateSpace(spaceID) { space in
            var items = space.items(in: tier)
            if let index = items.firstIndex(where: { $0.id == itemID }),
               case .tab(var content) = items[index].content {
                content.engineTabID = EngineTabID(rawValue: "tb_live")
                items[index].content = .tab(content)
                space.setItems(items, in: tier)
            }
        }
        XCTAssertNotNil(workspace.item(itemID)?.engineTabID)

        let stack = UndoStack()
        XCTAssertTrue(stack.perform(ClosePaneEdit(paneID: paneID), on: &workspace))
        XCTAssertTrue(stack.undo(on: &workspace))

        XCTAssertNil(workspace.item(itemID)?.engineTabID,
                     "the browser was closed with the pane; a stale handle would address a dead one")
        XCTAssertNotNil(workspace.item(itemID), "the item itself must come back")
    }

    /// "Tidy must be reversible." Clearing the unpinned section takes a whole group of tabs away in
    /// one gesture, so it enters the same history as a close — and undo has to restore the *order*,
    /// the panes showing them, and drop the archive entries the clear created.
    @MainActor
    func testClearUnpinnedTabsEditIsFullyReversible() throws {
        let profileID = EngineProfileID(rawValue: "pf_clear")
        var space = Space(id: SpaceID(rawValue: "sp_clear"), title: "S", profileID: profileID)
        var clearedIDs: [SidebarItemID] = []
        for index in 0..<3 {
            let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://\(index).example"))))
            clearedIDs.append(item.id)
            space.append(item, to: .unpinned)
        }
        // A pinned tab must survive a clear — that is what pinning is for — and its pane is what
        // keeps the space from being left with nothing to show.
        let pinned = SidebarItem(content: .tab(TabContent(url: URL(string: "https://keep.example"))))
        space.append(pinned, to: .pinned)
        for id in clearedIDs { space.addPane(showing: id) }
        space.addPane(showing: pinned.id)

        var workspace = Workspace(
            profiles: [Profile(id: profileID, name: "Default")],
            windows: [Window(id: WindowID(rawValue: "ws_clear"), spaces: [space])]
        )
        let spaceID = space.id
        let windowID = workspace.windows[0].id
        let unpinnedBefore = try XCTUnwrap(workspace.space(spaceID)?.unpinned)
        let panesBefore = try XCTUnwrap(workspace.window(windowID)?.panes.map(\.id))
        let stack = UndoStack()

        XCTAssertTrue(stack.perform(ClearUnpinnedTabsEdit(spaceID: spaceID), on: &workspace))
        XCTAssertTrue(workspace.space(spaceID)!.unpinned.isEmpty, "the unpinned section is cleared")
        XCTAssertEqual(workspace.space(spaceID)!.pinned.map(\.id), [pinned.id], "pinned tabs survive")
        XCTAssertEqual(workspace.archive.count, unpinnedBefore.count,
                       "cleared tabs are archived, like any close")

        XCTAssertTrue(stack.undo(on: &workspace))
        XCTAssertEqual(workspace.space(spaceID)!.unpinned.map(\.id), unpinnedBefore.map(\.id),
                       "undo restores every tab, in the order it was in")
        XCTAssertEqual(workspace.window(windowID)!.panes.map(\.id), panesBefore,
                       "and the panes showing them, in their original order")
        XCTAssertTrue(workspace.archive.isEmpty, "undo drops the archive entries the clear created")
    }

    /// A clear with nothing to clear is a *failure*, not a recorded no-op — otherwise ⌘Z would
    /// offer to undo a tidy that changed nothing.
    @MainActor
    func testClearUnpinnedTabsEditFailsWhenThereIsNothingToClear() throws {
        var (workspace, spaceID, _) = makeWorkspace()
        workspace.updateSpace(spaceID) { $0.setItems([], in: .unpinned) }
        let stack = UndoStack()

        XCTAssertFalse(stack.perform(ClearUnpinnedTabsEdit(spaceID: spaceID), on: &workspace))
        XCTAssertFalse(stack.canUndo, "a no-op must not enter the history")
    }

    /// The browsers were closed with the items, so a restored item must start from its address
    /// rather than address a browser that no longer exists — the rule `ClosePaneEdit` applies one
    /// pane at a time.
    @MainActor
    func testClearUnpinnedTabsEditRevertClearsTheEngineHandle() throws {
        let profileID = EngineProfileID(rawValue: "pf_clear2")
        var space = Space(id: SpaceID(rawValue: "sp_clear2"), title: "S", profileID: profileID)
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://live.example"))))
        space.append(item, to: .unpinned)
        space.addPane(showing: item.id)
        var workspace = Workspace(
            profiles: [Profile(id: profileID, name: "Default")],
            windows: [Window(id: WindowID(rawValue: "ws_clear2"), spaces: [space])]
        )
        let spaceID = space.id

        workspace.updateSpace(spaceID) { space in
            var items = space.items(in: .unpinned)
            guard let index = items.firstIndex(where: { $0.id == item.id }),
                  case .tab(var content) = items[index].content else { return }
            content.engineTabID = EngineTabID(rawValue: "tb_live")
            items[index].content = .tab(content)
            space.setItems(items, in: .unpinned)
        }
        XCTAssertNotNil(workspace.item(item.id)?.engineTabID)

        let stack = UndoStack()
        XCTAssertTrue(stack.perform(ClearUnpinnedTabsEdit(spaceID: spaceID), on: &workspace))
        XCTAssertTrue(stack.undo(on: &workspace))

        XCTAssertNil(workspace.item(item.id)?.engineTabID,
                     "the browser was closed with the item; a stale handle would address a dead one")
        XCTAssertNotNil(workspace.item(item.id), "the item itself must come back")
    }

    // MARK: Wire format

    /// Pins the on-disk shape of `SidebarItemContent`.
    ///
    /// This exists because the format was *accidentally* Swift's synthesised enum encoding —
    /// `{ "tab": { "_0": { … } } }` — where `_0` is a compiler implementation detail leaking into
    /// persisted data. Replacing that with an explicit `{ "kind": …, "value": … }`
    /// (`SidebarItemCoding.swift`) fixed it, but nothing would stop it silently reverting if
    /// someone dropped that conformance. So the shape is asserted here.
    ///
    /// This is the pattern to repeat: a bug that can come back gets a test that can catch it.
    func testSidebarItemContentWireFormatIsExplicit() throws {
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://example.com"))))
        let data = try JSONEncoder().encode(item)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let content = try XCTUnwrap(json["content"] as? [String: Any])

        XCTAssertEqual(content["kind"] as? String, "tab",
                       "content must carry an explicit kind discriminator")
        XCTAssertNotNil(content["value"],
                        "the payload must live under `value`")
        XCTAssertNil(content["_0"],
                     "Swift's synthesised enum key must never reach the wire format")
        XCTAssertNil(content["tab"],
                     "the synthesised `{tab: {_0: …}}` shape must not be used")
    }

    /// Every `SidebarItemKind` must survive a round-trip, so adding a kind without teaching the
    /// explicit coder about it fails here rather than in a user's saved data.
    func testAllItemKindsRoundTrip() throws {
        let kinds: [SidebarItemContent] = [
            .tab(TabContent(url: URL(string: "https://example.com"))),
            .easel(EaselContent(title: "Scratch", revision: 3)),
            .document(DocumentContent(title: "Notes", format: .plainText)),
            .sharedObject(SharedObjectContent(title: "Shared", origin: URL(string: "https://a.example"))),
        ]

        let encoded = try JSONEncoder().encode(kinds)
        let decoded = try JSONDecoder().decode([SidebarItemContent].self, from: encoded)
        XCTAssertEqual(decoded, kinds)
        XCTAssertEqual(Set(decoded.map(\.kind)), Set(SidebarItemKind.allCases),
                       "every kind must be covered by this test")
    }
}
