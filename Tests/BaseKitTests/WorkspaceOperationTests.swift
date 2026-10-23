import EngineBridge
import XCTest

@testable import BaseKit

/// The operations that connect the domain model to actual browsing. These are the pieces the
/// controller calls, and they were previously unreachable from tests because everything lived
/// inside a model that reached the global engine.
final class WorkspaceOperationTests: XCTestCase {

    private func makeWorkspace() -> (Workspace, SpaceID, WindowID) {
        let profileID = EngineProfileID(rawValue: "pf_test")
        let workspace = Workspace.bootstrap(defaultProfileID: profileID, spaceTitle: "Personal")
        let window = workspace.windows[0]
        return (workspace, window.spaces[0].id, window.id)
    }

    /// Writes a fixture document to a temporary file so `WorkspaceStore` can be pointed at it.
    private func writeTemp(_ json: String, as name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data(json.utf8).write(to: url)
        return url
    }

    // MARK: Opening

    func testBootstrapProducesOneWindowOneSpaceOneTab() {
        let (workspace, _, _) = makeWorkspace()
        XCTAssertEqual(workspace.windows.count, 1)
        let window = workspace.windows[0]
        XCTAssertEqual(window.spaces.count, 1)
        XCTAssertEqual(window.panes.count, 1, "a fresh window shows one pane")
        XCTAssertEqual(window.activeSpace?.unpinned.count, 1)
    }

    func testOpenTabAddsBothItemAndPane() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let before = workspace.window(windowID)!.panes.count

        let itemID = workspace.openTab(url: URL(string: "https://example.com"), in: spaceID)

        XCTAssertNotNil(itemID)
        let window = workspace.window(windowID)!
        XCTAssertEqual(window.panes.count, before + 1, "a tab must be shown, not merely listed")
        XCTAssertEqual(window.activePane?.itemID, itemID, "a new tab becomes active")
        XCTAssertEqual(window.space(spaceID)?.unpinned.last?.id, itemID)
        XCTAssertEqual(workspace.item(itemID!)?.url, URL(string: "https://example.com"))
    }

    func testOpenTabInAMissingSpaceDoesNothing() {
        var (workspace, _, windowID) = makeWorkspace()
        let before = workspace.window(windowID)!.panes.count
        XCTAssertNil(workspace.openTab(url: nil, in: SpaceID(rawValue: "sp_nope")))
        XCTAssertEqual(workspace.window(windowID)!.panes.count, before)
    }

    func testOpenTabCanTargetATier() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.openTab(url: nil, in: spaceID, tier: .pinned)
        XCTAssertEqual(workspace.window(windowID)!.space(spaceID)!.pinned.last?.id, itemID)
    }

    // MARK: Closing and archiving

    func testClosePaneArchivesWhenNothingElseShowsTheItem() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.openTab(url: URL(string: "https://a.example"), in: spaceID)!
        let paneID = workspace.window(windowID)!.activePane!.id

        XCTAssertTrue(workspace.closePane(paneID))

        XCTAssertNil(workspace.item(itemID), "the item should have left the sidebar")
        XCTAssertEqual(workspace.archive.count, 1, "closing must archive, not destroy")
        XCTAssertEqual(workspace.archived(itemID)?.item.url, URL(string: "https://a.example"))
    }

    /// Two panes showing the same item: closing one must not archive it, because it is still on
    /// screen. This is the case that makes "close" mean "close this pane" rather than "close
    /// the tab".
    func testClosePaneKeepsTheItemWhenAnotherPaneStillShowsIt() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.window(windowID)!.panes[0].itemID
        workspace.updateSpace(spaceID) { $0.addPane(showing: itemID) }
        XCTAssertEqual(workspace.window(windowID)!.panes.count, 2)

        XCTAssertTrue(workspace.closePane(workspace.window(windowID)!.activePane!.id))

        XCTAssertNotNil(workspace.item(itemID), "the item is still shown by the other pane")
        XCTAssertTrue(workspace.archive.isEmpty)
    }

    /// "A window always shows something" is a *product* rule, exposed as a query — not a model
    /// invariant. Enforcing it in the model made undoing the first tab impossible, which a test
    /// caught.
    func testCanClosePaneRefusesTheLastPaneButTheModelStillAllowsIt() {
        var (workspace, _, windowID) = makeWorkspace()
        let paneID = workspace.window(windowID)!.panes[0].id

        XCTAssertFalse(workspace.canClosePane(paneID), "a user's close should be refused here")
        XCTAssertTrue(workspace.closePane(paneID), "but the model must allow it, or undo cannot reach zero")
        XCTAssertTrue(workspace.window(windowID)!.panes.isEmpty)
    }

    func testCanClosePaneAllowsWhenAnotherPaneRemains() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.window(windowID)!.panes[0].itemID
        workspace.updateSpace(spaceID) { $0.addPane(showing: itemID) }
        XCTAssertTrue(workspace.canClosePane(workspace.window(windowID)!.panes[0].id))
    }

    // MARK: Restoring

    func testRestoreArchivedClearsTheStaleEngineHandle() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.openTab(url: URL(string: "https://a.example"), in: spaceID)!
        let paneID = workspace.window(windowID)!.activePane!.id

        // Simulate a live browser having been attached.
        workspace.updateSpace(spaceID) { space in
            var items = space.items(in: .unpinned)
            let index = items.firstIndex { $0.id == itemID }!
            if case .tab(var content) = items[index].content {
                content.engineTabID = EngineTabID(rawValue: "tb_live")
                items[index].content = .tab(content)
            }
            space.setItems(items, in: .unpinned)
        }
        XCTAssertNotNil(workspace.item(itemID)?.engineTabID)

        XCTAssertTrue(workspace.closePane(paneID))
        XCTAssertTrue(workspace.restoreArchived(itemID, into: spaceID))

        XCTAssertNil(workspace.item(itemID)?.engineTabID,
                     "a restored item has no live browser; a stale handle would address a dead one")
        XCTAssertNotNil(workspace.item(itemID))
        XCTAssertTrue(workspace.archive.isEmpty)
    }

    func testRestoreArchivedForUnknownItemFails() {
        var (workspace, spaceID, _) = makeWorkspace()
        XCTAssertFalse(workspace.restoreArchived(SidebarItemID(rawValue: "si_nope"), into: spaceID))
    }

    // MARK: Pinning

    func testTogglePinCyclesPinnedAndUnpinned() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.window(windowID)!.panes[0].itemID
        XCTAssertEqual(workspace.space(spaceID)!.tier(of: itemID), .unpinned)

        XCTAssertTrue(workspace.togglePin(itemID))
        XCTAssertEqual(workspace.space(spaceID)!.tier(of: itemID), .pinned)

        XCTAssertTrue(workspace.togglePin(itemID))
        XCTAssertEqual(workspace.space(spaceID)!.tier(of: itemID), .unpinned)
    }

    // MARK: Spaces

    func testAddSpace() {
        var (workspace, _, windowID) = makeWorkspace()
        let profileID = workspace.defaultProfileID!
        let spaceID = workspace.addSpace(title: "Work", profileID: profileID, to: windowID)

        XCTAssertNotNil(spaceID)
        XCTAssertEqual(workspace.window(windowID)!.spaces.count, 2)
        XCTAssertEqual(workspace.space(spaceID!)?.title, "Work")
    }

    /// The property the whole spaces change turns on: **the panes follow the active space.**
    ///
    /// This is the regression test for the reported bug. Before schema v3 the panes lived on the
    /// window, so moving `activeSpaceID` changed the sidebar and left the content showing the previous
    /// space's tabs. Measured, not guessed: *Next Space* took the sidebar from "Space 2" to "Personal"
    /// while the panes stayed on Facebook and `about:blank`.
    func testSwitchingSpaceSwapsThePanes() {
        var (workspace, personalID, windowID) = makeWorkspace()
        let personalPanes = workspace.window(windowID)!.panes.map(\.itemID)
        XCTAssertFalse(personalPanes.isEmpty, "the fixture must start with something showing")

        let workID = workspace.addSpace(
            title: "Work", profileID: workspace.defaultProfileID!, to: windowID
        )!
        // `addSpace` is the model primitive and does *not* switch space; the controller decides that,
        // and `SpaceSwitchingTests` drives that path. Here the switch is made explicit so the reads
        // below are unambiguous — `panes` is always the active space's, by construction.
        workspace.updateWindow(windowID) { $0.activeSpaceID = workID }
        XCTAssertTrue(workspace.window(windowID)!.panes.isEmpty, "a new space starts with nothing open")

        workspace.openTab(url: URL(string: "https://work.example"), in: workID)
        let workPanes = workspace.window(windowID)!.panes.map(\.itemID)
        XCTAssertNotEqual(workPanes, personalPanes)

        workspace.updateWindow(windowID) { $0.activeSpaceID = personalID }
        XCTAssertEqual(workspace.window(windowID)!.panes.map(\.itemID), personalPanes,
                       "switching back must bring the first space's panes back, not an empty area")

        workspace.updateWindow(windowID) { $0.activeSpaceID = workID }
        XCTAssertEqual(workspace.window(windowID)!.panes.map(\.itemID), workPanes,
                       "the content follows the space, or a space is only a sidebar filter")
    }

    /// A new space is created with nothing open. That is the model's answer to "New Space just opens a
    /// tab inline": it switches to a context, and the window shows that context's empty state.
    func testANewSpaceStartsWithNoPanes() {
        var (workspace, _, windowID) = makeWorkspace()
        let spaceID = workspace.addSpace(
            title: "Work", profileID: workspace.defaultProfileID!, to: windowID
        )!
        workspace.updateWindow(windowID) { $0.activeSpaceID = spaceID }

        XCTAssertTrue(workspace.window(windowID)!.panes.isEmpty)
        XCTAssertTrue(workspace.window(windowID)!.activeSpace?.isEmpty ?? false)
    }

    // MARK: Migration

    /// The v3 shape is a v4 shape that omits the two newest fields: a space carries no `arrangement`
    /// and a pane carries no `share`. This fixture is a **real v3 payload** — three panes in one
    /// space, one of them pinned to a fixed 1280 px page viewport — so the migration's contract can
    /// be checked against the thing it will actually be handed rather than against a struct the test
    /// built.
    ///
    /// "No visible change" is the contract: three panes, in order, in a **row**, equally sized. The
    /// row and the equal split are not asserted as "whatever the decoder happened to do" — they are
    /// the two tolerant defaults in `Space.init(from:)` and `ContentPane.init(from:)`, which is why
    /// the migration is identity by construction. The width mode is checked beside the share on
    /// purpose: it proves the migration kept the *page* axis (1280) while leaving the *window* axis
    /// unset, which is the two-axes distinction this slice exists to hold.
    func testV3DocumentMigratesToARowWithEqualShares() throws {
        let v3 = """
        {
          "schemaVersion": 3,
          "document": {
            "profiles": [
              { "id": { "rawValue": "pf_test" }, "name": "Default",
                "isIncognito": false, "isAgentProfile": false }
            ],
            "windows": [
              {
                "id": { "rawValue": "ws_test" },
                "mode": "normal",
                "activeSpaceID": { "rawValue": "sp_active" },
                "spaces": [
                  {
                    "id": { "rawValue": "sp_active" },
                    "title": "Personal",
                    "profileID": { "rawValue": "pf_test" },
                    "theme": { "identifier": "default" },
                    "topApps": [],
                    "pinned": [],
                    "unpinned": [
                      { "id": { "rawValue": "si_one" },
                        "content": { "kind": "tab", "value": { "url": "https://a.example", "isAudible": false } },
                        "isArchived": false },
                      { "id": { "rawValue": "si_two" },
                        "content": { "kind": "tab", "value": { "url": "https://b.example", "isAudible": false } },
                        "isArchived": false },
                      { "id": { "rawValue": "si_three" },
                        "content": { "kind": "tab", "value": { "url": "https://c.example", "isAudible": false } },
                        "isArchived": false }
                    ],
                    "content": [
                      { "id": { "rawValue": "pn_one" }, "itemID": { "rawValue": "si_one" } },
                      { "id": { "rawValue": "pn_two" }, "itemID": { "rawValue": "si_two" },
                        "widthMode": "1280" },
                      { "id": { "rawValue": "pn_three" }, "itemID": { "rawValue": "si_three" } }
                    ],
                    "activePaneID": { "rawValue": "pn_two" }
                  }
                ]
              }
            ]
          }
        }
        """

        let loaded = try WorkspaceStore(url: try writeTemp(v3, as: "v3.json")).load()
        let window = try XCTUnwrap(loaded.windows.first)
        let space = try XCTUnwrap(window.activeSpace)

        XCTAssertEqual(space.arrangement, .row,
                       "a v3 space had no arrangement; a row is what its content area was")
        XCTAssertEqual(space.content.map(\.id.rawValue), ["pn_one", "pn_two", "pn_three"],
                       "the panes must survive in order — this is the 'three panes stays three' case")
        XCTAssertEqual(space.content.map(\.share), [nil, nil, nil],
                       "no pane had a share, so all three divide equally")
        XCTAssertEqual(space.content[1].widthMode, .wide1280,
                       "the page-viewport axis is untouched — and it is not the share axis")
        XCTAssertEqual(space.activePaneID?.rawValue, "pn_two", "the active pane travels unchanged")
        XCTAssertEqual(space.unpinned.count, 3, "the items themselves are untouched")
    }

    /// The other half of "the schema bump lands once": a v4 document with a **non-default**
    /// arrangement and a **non-nil** share must come back from disk unchanged. The v3 test above
    /// pins the default side of the contract; this pins the side that has to survive a round-trip or
    /// the field has no reason to exist. Asserting the whole workspace *and* the specific values is
    /// deliberate: the equality catches any field drifting, and the specific reads document which
    /// two values the slice is about.
    func testV4RoundTripPreservesArrangementAndShare() throws {
        var (workspace, spaceID, _) = makeWorkspace()
        // `makeWorkspace` bootstraps a single tab, so build the three the panes will point at.
        var itemIDs: [SidebarItemID] = []
        for host in ["one.example", "two.example", "three.example"] {
            let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://\(host)"))))
            itemIDs.append(item.id)
            workspace.updateSpace(spaceID) { $0.append(item, to: .unpinned) }
        }
        let paneIDs = [PaneID(rawValue: "pn_a"), PaneID(rawValue: "pn_b"), PaneID(rawValue: "pn_c")]

        workspace.updateSpace(spaceID) { space in
            space.content = [
                ContentPane(id: paneIDs[0], itemID: itemIDs[0], share: 0.25),
                ContentPane(id: paneIDs[1], itemID: itemIDs[1]),
                ContentPane(id: paneIDs[2], itemID: itemIDs[2]),
            ]
            space.activePaneID = paneIDs[1]
            space.arrangement = .column
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-v4-rt-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("workspace.json")
        let store = WorkspaceStore(url: url)
        try store.save(workspace)

        let loaded = try store.load()
        XCTAssertEqual(loaded, workspace, "a v4 document must round-trip losslessly")

        let space = try XCTUnwrap(loaded.space(spaceID))
        XCTAssertEqual(space.arrangement, .column, "the arrangement is a persisted choice, not a transient one")
        XCTAssertEqual(space.content.map(\.share), [0.25, nil, nil],
                       "a set share survives, and an unset one stays 'divide equally'")
        XCTAssertEqual(space.activePaneID, paneIDs[1])
    }

    /// The v2 shape owned its panes on the **window**, and `content` could be absent entirely (it
    /// arrived additively after v2 was on disk). v2 → v3 moves them onto the space that was active —
    /// the one the person was looking at — and leaves every other space empty, which the model now
    /// allows on purpose rather than treating as damage.
    func testV2DocumentMovesItsPanesOntoTheActiveSpace() throws {
        let v2 = """
        {
          "schemaVersion": 2,
          "document": {
            "profiles": [
              { "id": { "rawValue": "pf_test" }, "name": "Default",
                "isIncognito": false, "isAgentProfile": false }
            ],
            "windows": [
              {
                "id": { "rawValue": "ws_test" },
                "mode": "normal",
                "activeSpaceID": { "rawValue": "sp_active" },
                "content": [
                  { "id": { "rawValue": "pn_one" }, "itemID": { "rawValue": "si_one" } }
                ],
                "activePaneID": { "rawValue": "pn_one" },
                "spaces": [
                  {
                    "id": { "rawValue": "sp_active" },
                    "title": "Personal",
                    "profileID": { "rawValue": "pf_test" },
                    "theme": { "identifier": "default" },
                    "topApps": [],
                    "pinned": [],
                    "unpinned": [
                      { "id": { "rawValue": "si_one" },
                        "content": { "kind": "tab", "value": { "url": "https://a.example", "isAudible": false } },
                        "isArchived": false }
                    ]
                  },
                  {
                    "id": { "rawValue": "sp_other" },
                    "title": "Work",
                    "profileID": { "rawValue": "pf_test" },
                    "theme": { "identifier": "default" },
                    "topApps": [], "pinned": [], "unpinned": []
                  }
                ]
              }
            ]
          }
        }
        """

        let loaded = try WorkspaceStore(url: try writeTemp(v2, as: "v2.json")).load()
        let window = try XCTUnwrap(loaded.windows.first)

        XCTAssertEqual(window.activeSpace?.id.rawValue, "sp_active")
        XCTAssertEqual(window.activeSpace?.content.map(\.id.rawValue), ["pn_one"],
                       "the window's panes belong to the space that was active")
        XCTAssertEqual(window.activePane?.itemID.rawValue, "si_one",
                       "and the active pane id travels with them, or it would name nothing")
        XCTAssertEqual(window.activeSpace?.content.first?.widthMode, .contain,
                       "a migrated pane has no recorded width, and `contain` is what it was doing")
        XCTAssertEqual(window.space(SpaceID(rawValue: "sp_other"))?.content.count, 0,
                       "another space starts empty — a state the model allows, not damage")
        XCTAssertEqual(window.activeSpace?.unpinned.count, 1, "the items themselves are untouched")
    }

    /// A v2 file written *before* panes existed carries no `content` key at all, and must still load.
    /// That is the property the tolerant decoders exist for. Its space ends up with no panes — which
    /// the UI renders as the empty-space state, not as a blank content area.
    func testV2DocumentWithoutPanesOrArchiveStillLoads() throws {
        let v2 = """
        {
          "schemaVersion": 2,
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
                    "theme": { "identifier": "default" },
                    "topApps": [],
                    "pinned": [],
                    "unpinned": [
                      { "id": { "rawValue": "si_one" },
                        "content": { "kind": "tab", "value": { "url": "https://a.example", "isAudible": false } },
                        "isArchived": false }
                    ]
                  }
                ]
              }
            ]
          }
        }
        """

        let loaded = try WorkspaceStore(url: try writeTemp(v2, as: "v2-nopanes.json")).load()

        XCTAssertEqual(loaded.windows.count, 1)
        XCTAssertTrue(loaded.archive.isEmpty, "an absent archive decodes as empty")
        XCTAssertTrue(loaded.windows[0].panes.isEmpty, "an absent content key means no panes at all")
        XCTAssertEqual(loaded.windows[0].space(SpaceID(rawValue: "sp_test"))?.unpinned.count, 1)
        XCTAssertEqual(loaded.item(SidebarItemID(rawValue: "si_one"))?.url, URL(string: "https://a.example"))
    }

    /// The M1 guarantees must still hold after the model grew.
    func testRoundTripStillHoldsWithPanesAndArchive() throws {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let itemID = workspace.openTab(url: URL(string: "https://b.example"), in: spaceID)!
        _ = workspace.closePane(workspace.window(windowID)!.activePane!.id)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-rt-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("workspace.json")
        let store = WorkspaceStore(url: url)
        try store.save(workspace)

        let loaded = try store.load()
        XCTAssertEqual(loaded, workspace)
        XCTAssertEqual(loaded.archive.first?.id, itemID)
    }
}
