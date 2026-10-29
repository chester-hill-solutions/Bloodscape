import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The archive is a list a person can act on, not just a count in the sidebar.
@MainActor
@Suite("Archive")
struct ArchiveTests {

    private func make(archive: [ArchivedItem] = []) throws -> (BrowserController, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-archive-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let profile = Profile(name: "Personal")
        let active = SidebarItem(content: .tab(.init(url: URL(string: "about:blank"))))
        let space = Space(
            title: "Personal",
            profileID: profile.id,
            unpinned: [active],
            content: [.init(itemID: active.id)]
        )
        let window = Window(spaces: [space], activeSpaceID: space.id)
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: .init(profiles: [profile], windows: [window], archive: archive),
            windowID: window.id,
            settings: SettingsStore(fileURL: root.appendingPathComponent("settings.json"))
        )
        return (controller, root)
    }

    private func archived(_ title: String, _ url: String, at time: TimeInterval) -> ArchivedItem {
        ArchivedItem(
            item: SidebarItem(
                content: .tab(.init(url: URL(string: url))),
                customTitle: title
            ),
            archivedAt: Date(timeIntervalSince1970: time)
        )
    }

    @Test("The list is newest first and searchable")
    func listIsNewestFirstAndSearchable() throws {
        let (controller, root) = try make(archive: [
            archived("Alpha", "https://example.com/a", at: 1),
            archived("Beta", "https://example.com/b", at: 2),
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(controller.archiveResults.map(\.item.title) == ["Beta", "Alpha"])

        controller.archiveQuery = "alpha"
        #expect(controller.archiveResults.map(\.item.title) == ["Alpha"])
    }

    @Test("Restoring puts the tab back in the active space and consumes the entry")
    func restoreConsumesTheEntry() throws {
        let entry = archived("Alpha", "https://example.com/a", at: 1)
        let (controller, root) = try make(archive: [entry])
        defer { try? FileManager.default.removeItem(at: root) }

        controller.restoreArchived(entry.id)

        #expect(controller.workspace.archive.isEmpty)
        #expect(controller.activeSpace?.unpinned.contains { $0.id == entry.id } == true)
    }

    @Test("Clearing removes every archived tab")
    func clearRemovesEverything() throws {
        let (controller, root) = try make(archive: [
            archived("Alpha", "https://example.com/a", at: 1),
            archived("Beta", "https://example.com/b", at: 2),
        ])
        defer { try? FileManager.default.removeItem(at: root) }

        controller.clearArchive()

        #expect(controller.workspace.archive.isEmpty)
        #expect(controller.archiveResults.isEmpty)
    }

    @Test("View and clear are no longer advertised as unbuilt")
    func commandsAreImplemented() {
        #expect(!CommandCatalog.isUnimplemented(CommandID("cmd.viewArchive")))
        #expect(!CommandCatalog.isUnimplemented(CommandID("cmd.clearArchive")))
    }
}
