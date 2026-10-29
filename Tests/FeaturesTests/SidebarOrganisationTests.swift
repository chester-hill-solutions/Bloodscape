import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// Folder and space commands through the controller: the active tab becomes a folder's first
/// member, collapse/expand is persisted, and a space rename changes the model rather than a view.
@MainActor
@Suite("Sidebar organisation")
struct SidebarOrganisationTests {

    private func makeController() -> (BrowserController, Workspace) {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        // A second space makes the reorder assertion meaningful.
        _ = workspace.addSpace(title: "Second", profileID: profile, to: workspace.windows[0].id)
        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return (controller, controller.workspace)
    }

    @Test("New Folder groups the active unpinned tab")
    func newFolderGroupsActiveTab() throws {
        let (controller, _) = makeController()
        let active = try #require(controller.activePane?.itemID)
        controller.newFolder()

        let space = try #require(controller.activeSpace)
        let folder = try #require(space.folders.first)
        #expect(folder.title == "New Folder")
        #expect(folder.itemIDs == [active])
        #expect(space.looseItems(in: .unpinned).contains { $0.id == active } == false)
    }

    @Test("collapse and expand are persisted on the active space")
    func collapseAndExpand() throws {
        let (controller, _) = makeController()
        controller.newFolder()
        let folder = try #require(controller.activeSpace?.folders.first)

        controller.collapseAllFolders()
        #expect(controller.activeSpace?.folder(folder.id)?.isCollapsed == true)
        controller.expandAllFolders()
        #expect(controller.activeSpace?.folder(folder.id)?.isCollapsed == false)
    }

    @Test("renaming a space updates the model")
    func renameSpace() throws {
        let (controller, _) = makeController()
        let active = try #require(controller.activeSpace?.id)
        controller.openSpaceManager(focusActive: true)
        controller.spaceRenameDraft = "Renamed"
        controller.commitSpaceRename()
        #expect(controller.workspace.space(active)?.title == "Renamed")
    }

    @Test("reordering spaces changes their order and persists")
    func reorderSpaces() throws {
        let (controller, _) = makeController()
        let first = try #require(controller.window?.spaces.first?.id)
        let second = try #require(controller.window?.spaces.dropFirst().first?.id)
        controller.moveSpace(second, by: -1)
        #expect(controller.window?.spaces.first?.id == second)
        #expect(controller.window?.spaces.dropFirst().first?.id == first)
    }

    @Test("a folder can be renamed and removed without losing its tabs")
    func renameAndRemoveFolder() throws {
        let (controller, _) = makeController()
        let active = try #require(controller.activePane?.itemID)
        controller.newFolder()
        let folder = try #require(controller.activeSpace?.folders.first)
        controller.beginFolderRename(folder.id)
        controller.folderRenameDraft = "Research"
        controller.commitFolderRename()
        #expect(controller.activeSpace?.folder(folder.id)?.title == "Research")

        controller.deleteFolder(folder.id)
        #expect(controller.activeSpace?.folder(folder.id) == nil)
        #expect(controller.activeSpace?.item(active) != nil)
    }
}
