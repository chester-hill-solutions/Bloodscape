import EngineBridge
import Foundation
import XCTest

@testable import BaseKit

/// Folders group items that still live in the three tiers. The model must never grow a second copy
/// of an item, and a collapsed flag must survive a save/load.
final class SidebarFolderTests: XCTestCase {

    private func makeSpace() -> (Space, SidebarItemID, SidebarItemID) {
        let profile = EngineProfileID.mint()
        let first = SidebarItem(content: .tab(TabContent(url: URL(string: "https://one.example/")!)))
        let second = SidebarItem(content: .tab(TabContent(url: URL(string: "https://two.example/")!)))
        let space = Space(title: "Work", profileID: profile, unpinned: [first, second])
        return (space, first.id, second.id)
    }

    func testAFolderGroupsAnItemWithoutDuplicatingIt() throws {
        var (space, first, _) = makeSpace()
        let folder = space.addFolder(title: "Research")
        XCTAssertTrue(space.move(first, toFolder: folder))
        XCTAssertEqual(space.folder(folder)?.itemIDs, [first])
        XCTAssertEqual(space.looseItems(in: .unpinned).count, 1)
        XCTAssertEqual(space.allItems.count, 2, "the item still lives in the tier exactly once")
        XCTAssertEqual(space.folderContaining(first)?.id, folder)
    }

    func testCollapseAndExpandPersistThroughCoding() throws {
        var (space, first, _) = makeSpace()
        let folder = space.addFolder(title: "Research")
        _ = space.move(first, toFolder: folder)
        space.setAllFoldersCollapsed(true)
        XCTAssertTrue(space.folder(folder)?.isCollapsed == true)

        let data = try JSONEncoder().encode(space)
        let restored = try JSONDecoder().decode(Space.self, from: data)
        XCTAssertEqual(restored.folders, space.folders)
        XCTAssertTrue(restored.folder(folder)?.isCollapsed == true)
        XCTAssertEqual(restored.folder(folder)?.itemIDs, [first])
    }

    func testRenamingAndRemovingAFolderKeepsItsItems() throws {
        var (space, first, _) = makeSpace()
        let folder = space.addFolder(title: "Old")
        _ = space.move(first, toFolder: folder)
        XCTAssertTrue(space.renameFolder(folder, to: "New"))
        XCTAssertEqual(space.folder(folder)?.title, "New")

        XCTAssertTrue(space.removeFolder(folder))
        XCTAssertNil(space.folder(folder))
        XCTAssertEqual(space.item(first)?.id, first, "removing a folder does not remove its tabs")
    }

    func testMovingBetweenTiersUpdatesFolderMembership() throws {
        var (space, first, _) = makeSpace()
        let folder = space.addFolder(title: "Pinned", tier: .pinned)
        XCTAssertTrue(space.move(first, toFolder: folder))
        XCTAssertEqual(space.tier(of: first), .pinned)
        XCTAssertEqual(space.folder(folder)?.itemIDs, [first])
        XCTAssertEqual(space.looseItems(in: .unpinned).count, 1)
    }
}
