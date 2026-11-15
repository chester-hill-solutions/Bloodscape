import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// WS-U5: agent tabs are ephemeral. `workspace.json` must not carry them back after a crash,
/// unless the person kept the tab or took it back (`FIELD-NOTES-12.md` §8).
@MainActor
@Suite("Ephemeral agent tabs")
struct EphemeralTabsTests {

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("crab-ephemeral-" + UUID().uuidString)
    }

    private func makeController(root: URL, restoringTabs: Bool = true) -> BrowserController {
        let engine = FakeEngine()
        var values = BrowserSettings.default
        values.restoreSessionOnLaunch = restoringTabs
        let settings = SettingsStore(fileURL: root.appendingPathComponent("settings.json"), settings: values)
        return BrowserController.make(
            engine: engine,
            store: WorkspaceStore(url: root.appendingPathComponent("workspace.json")),
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: settings
        )
    }

    @Test("an agent-opened tab is not written; a kept tab is")
    func agentTabsAreEphemeralOnDisk() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root: root)
        let dropped = try controller.agentOpenTab(url: URL(string: "https://agent.example/heavy"), spaceID: nil)
        let kept = try controller.agentOpenTab(url: URL(string: "https://agent.example/keep"), spaceID: nil)
        controller.keepAgentTab(kept)
        let personal = try #require(controller.activePane?.itemID)

        controller.persistNow()

        let store = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        let saved = try store.load()
        #expect(saved.item(dropped) == nil, "the agent-opened tab is ephemeral")
        #expect(saved.item(kept) != nil, "the kept tab persists")
        #expect(saved.item(personal) != nil, "the person's tab persists")

        let restored = makeController(root: root)
        #expect(restored.workspace.item(kept) != nil, "keeping survives startup, not only encoding")
        #expect(restored.workspace.item(dropped) == nil)
        #expect(restored.tabAuthority(for: kept).isPersonHeld, "a new session must not inherit the kept tab")
        restored.agentDidOpenSession(.init(id: "new-session", name: "New agent",
            profileID: try #require(restored.workspace.agentProfileID)))
        #expect(throws: CooperationError.takenOver) {
            _ = try restored.agentAuthorizeOperation(sessionID: "new-session", tool: "get_page_text", itemID: kept)
        }
        restored.persistNow()
        #expect(makeController(root: root).workspace.item(kept) != nil, "retention survives repeated launches")
    }

    @Test("keeping or claiming a tab saves the decision immediately")
    func retentionIsSavedWithoutAnotherEdit() throws {
        for keeping in [true, false] {
            let root = directory()
            defer { try? FileManager.default.removeItem(at: root) }
            let controller = makeController(root: root)
            let tab = try controller.agentOpenTab(url: URL(string: "https://agent.example/result"), spaceID: nil)
            if keeping { controller.keepAgentTab(tab) } else { controller.personInteracted(with: tab) }
            #expect(makeController(root: root).workspace.item(tab) != nil)
            controller.handAgentTabBack(tab)
            #expect(makeController(root: root).workspace.item(tab) == nil, "handback makes the tab ephemeral again")
        }
    }

    @Test("disabling restore archives kept results instead of dropping them")
    func noRestorePreservesKeptResult() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = makeController(root: root)
        let tab = try controller.agentOpenTab(url: URL(string: "https://agent.example/result"), spaceID: nil)
        controller.keepAgentTab(tab)
        controller.persistNow()
        let restored = makeController(root: root, restoringTabs: false)
        #expect(restored.workspace.item(tab) == nil)
        #expect(restored.workspace.archive.contains { $0.id == tab })
    }

    @Test("saving another window preserves a kept result")
    func retentionIsSharedAcrossWindows() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = makeController(root: root)
        let tab = try first.agentOpenTab(url: URL(string: "https://agent.example/result"), spaceID: nil)
        first.keepAgentTab(tab)
        let secondWindow = Window(spaces: [Space(title: "Other", profileID: try #require(first.workspace.defaultProfileID))])
        first.document.workspace.windows.append(secondWindow)
        let second = BrowserController(engine: FakeEngine(), document: first.document, windowID: secondWindow.id,
            store: WorkspaceStore(url: root.appendingPathComponent("workspace.json")))
        second.persistNow()
        #expect(makeController(root: root).workspace.item(tab) != nil)
    }
}
