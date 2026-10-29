import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The write half of import: only the preview's new rows are added, existing bookmarks and history
/// are left untouched, and the result reports the skips.
@MainActor
@Suite("Import applies only the dry run")
struct BrowserImportApplyTests {

    private func controller(
        workspace: Workspace,
        history: HistoryStore
    ) -> BrowserController {
        BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id,
            history: history
        )
    }

    @Test("existing rows are skipped and counted, new rows are added")
    func appliesOnlyNewRows() throws {
        let profileID = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profileID)
        let existingURL = URL(string: "https://existing.example/")!
        let newURL = URL(string: "https://new.example/")!
        workspace.updateSpace(workspace.windows[0].spaces[0].id) { space in
            space.append(SidebarItem(content: .tab(TabContent(url: existingURL))), to: .topApp)
        }

        var history = HistoryStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-import-apply-\(UUID().uuidString).json"))
        history.record(existingURL, title: "Existing", profileID: profileID)

        let profile = BrowserImportProfile(
            id: "test",
            browserName: "Test",
            profileName: "Default",
            bookmarks: [
                BrowserImportBookmark(url: existingURL, title: "Existing"),
                BrowserImportBookmark(url: newURL, title: "New"),
            ],
            history: [
                BrowserImportHistoryEntry(url: existingURL, title: "Existing", visitedAt: Date(), visitCount: 1),
                BrowserImportHistoryEntry(url: newURL, title: "New", visitedAt: Date(), visitCount: 2),
            ]
        )
        let preview = BrowserImportReader.preview(profile: profile, workspace: workspace, history: history)
        let controller = controller(workspace: workspace, history: history)
        controller.applyBrowserImport(preview)

        let result = try #require(controller.importResult)
        #expect(result.importedBookmarks == 1)
        #expect(result.importedHistory == 1)
        #expect(result.skippedBookmarks == 1)
        #expect(result.skippedHistory == 1)

        let importedSpace = try #require(controller.workspace.windows[0].spaces.first { $0.title == "Imported Bookmarks" })
        #expect(importedSpace.topApps.contains { $0.url == newURL })
        #expect(importedSpace.topApps.contains { $0.url == existingURL } == false)

        let original = try #require(controller.workspace.windows[0].spaces.first { $0.title == "Personal" })
        #expect(original.topApps.contains { $0.url == existingURL })

        #expect(controller.history.entries.contains { $0.url == newURL })
        #expect(controller.history.entries.contains { $0.url == existingURL })
    }

    @Test("an empty preview writes nothing")
    func emptyPreviewIsANoOp() throws {
        let profileID = EngineProfileID.mint()
        let workspace = Workspace.bootstrap(defaultProfileID: profileID)
        let history = HistoryStore(fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-import-empty-\(UUID().uuidString).json"))
        let profile = BrowserImportProfile(
            id: "test", browserName: "Test", profileName: "Default",
            bookmarks: [], history: []
        )
        let preview = BrowserImportReader.preview(profile: profile, workspace: workspace, history: history)
        let controller = controller(workspace: workspace, history: history)
        let before = controller.workspace.windows[0].spaces.count
        controller.applyBrowserImport(preview)
        #expect(controller.importResult?.importedBookmarks == 0)
        #expect(controller.importResult?.importedHistory == 0)
        #expect(controller.workspace.windows[0].spaces.count == before)
    }
}
