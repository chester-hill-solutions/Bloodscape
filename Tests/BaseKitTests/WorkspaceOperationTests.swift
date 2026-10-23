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

    // MARK: Opening

    func testBootstrapProducesOneWindowOneSpaceOneTab() {
        let (workspace, _, _) = makeWorkspace()
        XCTAssertEqual(workspace.windows.count, 1)
        let window = workspace.windows[0]
        XCTAssertEqual(window.spaces.count, 1)
        XCTAssertEqual(window.content.count, 1, "a fresh window shows one pane")
        XCTAssertEqual(window.activeSpace?.unpinned.count, 1)
    }

    func testOpenTabAddsBothItemAndPane() {
        var (workspace, spaceID, windowID) = makeWorkspace()
        let before = workspace.window(windowID)!.content.count

        let itemID = workspace.openTab(url: URL(string: "https://example.com"), in: spaceID)

        XCTAssertNotNil(itemID)
        let window = workspace.window(windowID)!
        XCTAssertEqual(window.content.count, before + 1, "a tab must be shown, not merely listed")
        XCTAssertEqual(window.activePane?.itemID, itemID, "a new tab becomes active")
        XCTAssertEqual(window.space(spaceID)?.unpinned.last?.id, itemID)
        XCTAssertEqual(workspace.item(itemID!)?.url, URL(string: "https://example.com"))
    }

    func testOpenTabInAMissingSpaceDoesNothing() {
        var (workspace, _, windowID) = makeWorkspace()
        let before = workspace.window(windowID)!.content.count
        XCTAssertNil(workspace.openTab(url: nil, in: SpaceID(rawValue: "sp_nope")))
        XCTAssertEqual(workspace.window(windowID)!.content.count, before)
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
        let itemID = workspace.window(windowID)!.content[0].itemID
        workspace.updateWindow(windowID) { $0.addPane(showing: itemID) }
        XCTAssertEqual(workspace.window(windowID)!.content.count, 2)

        XCTAssertTrue(workspace.closePane(workspace.window(windowID)!.activePane!.id))

        XCTAssertNotNil(workspace.item(itemID), "the item is still shown by the other pane")
        XCTAssertTrue(workspace.archive.isEmpty)
    }

    /// "A window always shows something" is a *product* rule, exposed as a query — not a model
    /// invariant. Enforcing it in the model made undoing the first tab impossible, which a test
    /// caught.
    func testCanClosePaneRefusesTheLastPaneButTheModelStillAllowsIt() {
        var (workspace, _, windowID) = makeWorkspace()
        let paneID = workspace.window(windowID)!.content[0].id

        XCTAssertFalse(workspace.canClosePane(paneID), "a user's close should be refused here")
        XCTAssertTrue(workspace.closePane(paneID), "but the model must allow it, or undo cannot reach zero")
        XCTAssertTrue(workspace.window(windowID)!.content.isEmpty)
    }

    func testCanClosePaneAllowsWhenAnotherPaneRemains() {
        var (workspace, _, windowID) = makeWorkspace()
        let itemID = workspace.window(windowID)!.content[0].itemID
        workspace.updateWindow(windowID) { $0.addPane(showing: itemID) }
        XCTAssertTrue(workspace.canClosePane(workspace.window(windowID)!.content[0].id))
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
        let itemID = workspace.window(windowID)!.content[0].itemID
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

    // MARK: Forward-compatible decoding

    /// A v2 file predates `Window.content` and `Workspace.archive`. Tolerating their absence is
    /// deliberate: an additive field should not require a schema bump, or schema versions stop
    /// meaning anything.
    func testV2DocumentWithoutContentOrArchiveStillLoads() throws {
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

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-v2-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("workspace.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(v2.utf8).write(to: url)

        let loaded = try WorkspaceStore(url: url).load()

        XCTAssertEqual(loaded.windows.count, 1)
        XCTAssertTrue(loaded.archive.isEmpty, "absent archive decodes as empty")
        XCTAssertTrue(loaded.windows[0].content.isEmpty, "absent content decodes as no panes")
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
