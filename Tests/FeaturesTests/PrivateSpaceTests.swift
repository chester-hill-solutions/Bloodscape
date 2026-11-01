import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// A private space is the single-window equivalent of an incognito window. Its whole promise is
/// that nothing it holds reaches disk, so the tests check the four ways it could leak: history, the
/// workspace file, the archive, and the download store.
@MainActor
@Suite("Private space")
struct PrivateSpaceTests {

    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-private-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func makeController(store: WorkspaceStore?) -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine,
            store: store,
            history: HistoryStore(fileURL: temporaryURL("history.json")),
            downloads: DownloadStore(fileURL: temporaryURL("downloads.json")),
            settings: nil
        )
        return (controller, engine)
    }

    /// Drives a settled load, the only thing that records a visit.
    private func settle(
        _ controller: BrowserController, itemID: SidebarItemID, url: String, title: String
    ) throws {
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))
        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(url: URL(string: url), title: title, isLoading: false)
        )
    }

    @Test("the command opens an incognito space and reuses it")
    func opensAndReusesAPrivateSpace() throws {
        let (controller, engine) = makeController(store: nil)
        let spacesBefore = controller.window?.spaces.count ?? 0

        controller.perform(CommandID("cmd.newIncognitoWindow"))

        let privateSpace = try #require(controller.activeSpace)
        #expect(privateSpace.title == "Private")
        let profile = try #require(controller.workspace.profile(privateSpace.profileID))
        #expect(profile.isIncognito, "a private space must use an in-memory profile")
        #expect(!profile.isAgentProfile, "the private profile is not the agent's")
        #expect(engine.profileRequests.contains { $0.name == "Private" && $0.incognito },
                "the engine must have been asked for an incognito profile")

        controller.perform(CommandID("cmd.newIncognitoWindow"))
        #expect(controller.window?.spaces.count == spacesBefore + 1,
                "a second invocation must reuse the one private space, not add another")
    }

    @Test("a private space writes no history")
    func privateSpaceKeepsNoHistory() throws {
        let (controller, _) = makeController(store: nil)
        controller.perform(CommandID("cmd.newIncognitoWindow"))
        controller.openTab(url: URL(string: "https://private.example/secret"))
        let itemID = try #require(controller.activePane?.itemID)

        try settle(controller, itemID: itemID, url: "https://private.example/secret", title: "Secret")

        #expect(controller.history.entries.isEmpty,
                "an incognito profile writes nothing, which is what makes the space private")
    }

    @Test("the private space and its profile are never written to the workspace file")
    func privateSpaceIsNotPersisted() throws {
        let store = WorkspaceStore(url: temporaryURL("workspace.json"))
        let (controller, _) = makeController(store: store)

        controller.perform(CommandID("cmd.newIncognitoWindow"))
        controller.openTab(url: URL(string: "https://private.example/never-on-disk"))
        let privateSpaceID = try #require(controller.activeSpace?.id)

        let saved = try store.load()
        #expect(!saved.windows[0].spaces.contains { $0.id == privateSpaceID },
                "the private space must not survive a relaunch")
        #expect(!saved.profiles.contains { $0.isIncognito && !$0.isAgentProfile },
                "the private profile must not survive a relaunch")
        #expect(saved.windows[0].activeSpaceID != privateSpaceID,
                "the saved active space must not name the space that was dropped")

        let raw = try String(contentsOf: store.url, encoding: .utf8)
        #expect(!raw.contains("private.example"),
                "a private tab's URL is exactly what the workspace file must not contain")
        #expect(!raw.contains("never-on-disk"))
    }

    @Test("closing a tab in a private space does not archive it")
    func closingInAPrivateSpaceDoesNotArchive() throws {
        let (controller, _) = makeController(store: nil)
        controller.perform(CommandID("cmd.newIncognitoWindow"))
        controller.openTab(url: URL(string: "https://private.example/close-me"))
        let itemID = try #require(controller.activePane?.itemID)

        controller.perform(CommandID("cmd.archiveTab"))

        #expect(controller.workspace.archive.isEmpty,
                "an archive entry is workspace state that is written to disk, so a private close must not create one")
        #expect(controller.workspace.item(itemID) == nil, "the tab left the sidebar")
        #expect(controller.commandContext.canUndo, "the close is still undoable in-session")
    }

    @Test("undo restores a tab closed in a private space")
    func undoRestoresAPrivateClose() throws {
        let (controller, _) = makeController(store: nil)
        controller.perform(CommandID("cmd.newIncognitoWindow"))
        controller.openTab(url: URL(string: "https://private.example/undo-me"))
        let itemID = try #require(controller.activePane?.itemID)
        let panesBefore = controller.panes.count

        controller.perform(CommandID("cmd.archiveTab"))
        controller.perform(CommandID("cmd.undo"))

        #expect(controller.workspace.item(itemID) != nil, "undo must put the private tab back")
        #expect(controller.panes.count == panesBefore)
        #expect(controller.workspace.archive.isEmpty,
                "the revert must not leave an archive entry it never created")
    }

    @Test("a download started in a private space is not recorded")
    func privateDownloadsAreNotRecorded() throws {
        let (controller, _) = makeController(store: nil)
        controller.perform(CommandID("cmd.newIncognitoWindow"))
        controller.openTab(url: URL(string: "https://private.example/file"))
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))

        _ = controller.engineTab(tab, decideDownload: EngineDownload(
            id: 1,
            url: URL(string: "https://private.example/secret.pdf"),
            suggestedName: "secret.pdf"
        ))

        #expect(controller.downloads.items.isEmpty,
                "the download store is persisted, so a private download must not create a row")
    }

    @Test("the same download in the ordinary space is recorded")
    func ordinaryDownloadsAreRecorded() throws {
        let (controller, _) = makeController(store: nil)
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))

        _ = controller.engineTab(tab, decideDownload: EngineDownload(
            id: 2,
            url: URL(string: "https://public.example/report.pdf"),
            suggestedName: "report.pdf"
        ))

        #expect(controller.downloads.items.count == 1,
                "the control: an ordinary download is still recorded")
        // The record carries the **tab's** profile, not the session's. That is what makes the scoped
        // read in `list_downloads` correct when the tab is the person's and shared with an agent session
        // (`FIELD-NOTES-10.md` §4): the row exists, under the person's profile, and a session bound to
        // another profile sees nothing.
        let profile = try #require(controller.workspace.spaceContaining(item: itemID)?.profileID)
        #expect(controller.downloads.items.first?.profileID == profile)
    }

    @Test("a private space cannot consume an archived tab")
    func privateSpaceDoesNotRestoreFromTheArchive() throws {
        let (controller, _) = makeController(store: nil)
        // Give the personal space a second tab so closing one is allowed, then archive it.
        controller.openTab(url: URL(string: "https://personal.example/archived"))
        let archivedItem = try #require(controller.activePane?.itemID)
        controller.perform(CommandID("cmd.archiveTab"), target: archivedItem)
        #expect(controller.workspace.archive.count == 1)

        controller.perform(CommandID("cmd.newIncognitoWindow"))
        controller.perform(CommandID("cmd.reopenClosedTab"))

        #expect(controller.workspace.archive.count == 1,
                "a private space would drop the restored tab on quit, so the archive entry must survive")
        #expect(controller.panes.isEmpty, "nothing was restored into the private space")
    }
}
