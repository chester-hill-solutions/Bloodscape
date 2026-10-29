import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// WS-E E1 (DEC-5 shape 1): one shared workspace, one controller per window. Each window owns its
/// active space and pane selection; closing one leaves the other; the model persists both.
@MainActor
@Suite("Window registry")
struct WindowRegistryTests {

    private struct Harness {
        var registry: WindowRegistry
        var document: WorkspaceDocument
        var first: BrowserController
        var store: WorkspaceStore
    }

    private func makeHarness() -> Harness {
        let engine = FakeEngine()
        let profile = EngineProfileID.mint()
        let workspace = Workspace.bootstrap(defaultProfileID: profile)
        let document = WorkspaceDocument(workspace)
        let agentActivity = AgentActivityModel()
        let history = HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let downloads = DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let sharedHistory = SharedHistory(history)
        let sharedDownloads = SharedDownloads(downloads)
        let sharedSettings = SharedSettings(store: nil)
        let store = WorkspaceStore(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-windows-\(UUID().uuidString).json")
        )
        let registry = WindowRegistry(
            document: document, engine: engine, store: store,
            history: history, downloads: downloads,
            agentActivity: agentActivity,
            sharedHistory: sharedHistory, sharedDownloads: sharedDownloads,
            sharedSettings: sharedSettings
        )
        registry.windowPresenter = { _ in }
        let first = BrowserController(
            engine: engine, document: document, windowID: workspace.windows[0].id,
            store: store, history: history, downloads: downloads,
            agentActivity: agentActivity,
            sharedHistory: sharedHistory, sharedDownloads: sharedDownloads,
            sharedSettings: sharedSettings
        )
        registry.register(first)
        return Harness(registry: registry, document: document, first: first, store: store)
    }

    /// A harness with the agent surface's profile and space, which `BrowserController.make` creates at
    /// launch. The plain harness above deliberately skips it: it is about window mechanics, not agents.
    private struct AgentHarness {
        var registry: WindowRegistry
        var document: WorkspaceDocument
        var first: BrowserController
    }

    private func makeAgentHarness() -> AgentHarness {
        let engine = FakeEngine()
        let agentActivity = AgentActivityModel()
        let history = HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let downloads = DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let settings = SettingsStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-settings-\(UUID().uuidString).json")
        )
        let sharedHistory = SharedHistory(history)
        let sharedDownloads = SharedDownloads(downloads)
        let sharedSettings = SharedSettings(store: settings)
        let first = BrowserController.make(
            engine: engine, store: nil,
            history: history, downloads: downloads, settings: settings,
            agentActivity: agentActivity,
            sharedHistory: sharedHistory, sharedDownloads: sharedDownloads,
            sharedSettings: sharedSettings
        )
        let document = first.document
        let registry = WindowRegistry(
            document: document, engine: engine, store: nil,
            history: history, downloads: downloads, settings: settings,
            agentActivity: agentActivity,
            sharedHistory: sharedHistory, sharedDownloads: sharedDownloads,
            sharedSettings: sharedSettings
        )
        registry.windowPresenter = { _ in }
        registry.register(first)
        return AgentHarness(registry: registry, document: document, first: first)
    }

    @Test("a new window gets its own empty space in the same profile")
    func newWindowIsIndependent() throws {
        let harness = makeHarness()
        let firstSpace = try #require(harness.first.activeSpace)
        let second = try #require(harness.registry.newWindow())

        #expect(harness.registry.controllers.count == 2)
        #expect(harness.document.workspace.windows.count == 2)
        #expect(second.windowID != harness.first.windowID)
        #expect(second.activeSpace?.id != firstSpace.id)
        #expect(second.activeSpace?.profileID == firstSpace.profileID)
        #expect(second.activeSpace?.isEmpty == true)
    }

    @Test("changing one window's active space leaves the other window's selection alone")
    func activeSpaceIsPerWindow() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let secondSpaceID = try #require(second.activeSpace?.id)

        var workspace = harness.document.workspace
        let firstWindowID = harness.first.windowID
        let extra = Space(title: "Second space", profileID: try #require(harness.document.workspace.defaultProfileID))
        let index = try #require(workspace.windows.firstIndex { $0.id == firstWindowID })
        workspace.windows[index].spaces.append(extra)
        harness.document.workspace = workspace
        harness.first.select(space: extra.id)

        #expect(harness.first.activeSpace?.id == extra.id)
        #expect(second.activeSpace?.id == secondSpaceID)
    }

    @Test("closing one window removes it and leaves the other controller running")
    func closingOneLeavesTheOther() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let secondID = second.windowID
        var terminated = false

        #expect(harness.registry.closeWindow(secondID, terminate: { terminated = true }))

        #expect(terminated == false)
        #expect(harness.registry.controllers[secondID] == nil)
        #expect(harness.registry.controller(for: harness.first.windowID) === harness.first)
        #expect(harness.document.workspace.windows.map(\.id) == [harness.first.windowID])
    }

    @Test("closing the last window asks the app to quit")
    func closingTheLastWindowQuits() throws {
        let harness = makeHarness()
        var terminated = false

        #expect(harness.registry.closeWindow(harness.first.windowID, terminate: { terminated = true }) == false)
        #expect(terminated)
        #expect(harness.document.workspace.windows.count == 1,
                "quitting does not erase the session that will be restored")
    }

    @Test("cmd.newWindow reaches the registry's creator")
    func newWindowCommandIsWired() {
        let harness = makeHarness()
        var calls = 0
        harness.first.windowCreator = { calls += 1 }

        harness.first.perform(CommandID("cmd.newWindow"))

        #expect(calls == 1)
        #expect(CommandCatalog.isUnimplemented(CommandID("cmd.newWindow")) == false)
    }

    // MARK: - Little windows

    /// A little window is a peek, not a place: compact, on the profile the person is already in, and
    /// deliberately absent from the saved workspace. The last part is the one worth pinning — a
    /// throwaway window that comes back at launch is a surprise, not a convenience.
    @Test("a little window is compact, one-space, and never restored")
    func littleWindowIsThrowaway() throws {
        let harness = makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.store.url) }
        let profile = try #require(harness.first.activeSpace?.profileID)

        let little = try #require(harness.registry.newLittleWindow())

        #expect(little.window?.mode == .little)
        #expect(little.window?.spaces.count == 1, "the plain harness has no agent profile to add")
        #expect(little.activeSpace?.profileID == profile,
                "a peek stays in the profile the person is browsing in")
        #expect(little.isSidebarVisible == false,
                "a 520-point window does not spend a third of itself on a one-space sidebar")
        #expect(harness.registry.keyController === little)
        #expect(harness.document.workspace.windows.count == 2)

        let restored = try harness.store.load()
        #expect(restored.windows.count == 1, "the little window must not be written to disk")
        #expect(restored.windows.allSatisfy { $0.mode != .little })
    }

    @Test("a normal window still persists while a little window is open")
    func littleWindowDoesNotHideNormalWindows() throws {
        let harness = makeHarness()
        defer { try? FileManager.default.removeItem(at: harness.store.url) }

        let second = try #require(harness.registry.newWindow())
        _ = try #require(harness.registry.newLittleWindow())

        let restored = try harness.store.load()
        #expect(restored.windows.count == 2, "the little window is dropped, the normal one is not")
        #expect(restored.window(second.windowID) != nil)
    }

    @Test("a little window opens at the compact size and closes without taking the app with it")
    func littleWindowSizeAndClose() throws {
        let harness = makeHarness()
        let little = try #require(harness.registry.newLittleWindow())

        let window = harness.registry.makeWindow(for: little)
        // Content, not frame: the frame includes the 28-point title bar, and asserting it would pin
        // a chrome height that is AppKit's business.
        #expect(window.contentLayoutRect.width == WindowRegistry.littleWindowSize.width)
        #expect(window.contentLayoutRect.height == WindowRegistry.littleWindowSize.height)
        #expect(window.isReleasedWhenClosed == false,
                "the registry owns it, exactly like a normal window")

        #expect(harness.registry.closeWindow(little.windowID))
        #expect(harness.registry.controllers.count == 1)
        #expect(harness.registry.keyController === harness.first,
                "the surviving window takes the key back")
        #expect(harness.document.workspace.windows.count == 1)
    }

    /// A little window in front is still a window an agent can open a tab in. Without its own agent
    /// space, `open_tab` aimed at the key window failed with `noAgentSpace` — a person's peek broke
    /// the agent's next action.
    @Test("a little window carries the shared agent space so open_tab still works")
    func littleWindowHasAnAgentSpace() throws {
        let harness = makeAgentHarness()
        let firstAgentSpace = try #require(harness.first.agentSpaceID)

        let little = try #require(harness.registry.newLittleWindow())

        let littleAgentSpace = try #require(little.agentSpaceID)
        #expect(littleAgentSpace != firstAgentSpace)
        #expect(harness.document.workspace.space(littleAgentSpace)?.profileID
            == harness.document.workspace.agentProfileID)
        #expect(little.activeSpace?.profileID != harness.document.workspace.agentProfileID,
                "the little window shows the page the person asked for, not the agent's space")
        let opened = try harness.registry.agentOpenTab(url: nil, spaceID: nil)
        #expect(harness.document.workspace.spaceContaining(item: opened)?.profileID
            == harness.document.workspace.agentProfileID,
            "the key little window can still host an agent tab")
    }

    @Test("cmd.newLittleWindow reaches the registry's creator")
    func littleWindowCommandIsWired() {
        let harness = makeHarness()
        var calls = 0
        harness.first.littleWindowCreator = { calls += 1 }

        harness.first.perform(CommandID("cmd.newLittleWindow"))

        #expect(calls == 1)
        #expect(CommandCatalog.isUnimplemented(CommandID("cmd.newLittleWindow")) == false)
        let command = CommandCatalog.all.first { $0.id == CommandID("cmd.newLittleWindow") }
        #expect(command?.shortcut == KeyChord("n", [.option, .command]))
    }

    @Test("two windows round-trip through the workspace store with their selections")
    func twoWindowsPersist() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let secondSpaceID = try #require(second.activeSpace?.id)
        defer { try? FileManager.default.removeItem(at: harness.store.url) }

        try harness.store.save(harness.document.workspace)
        let restored = try harness.store.load()

        #expect(restored.windows.count == 2)
        #expect(restored.windows.map(\.id) == harness.document.workspace.windows.map(\.id))
        let restoredSecond = try #require(restored.window(second.windowID))
        #expect(restoredSecond.activeSpaceID == secondSpaceID)
    }

    // MARK: - Agent routing across windows (E1 follow-up)

    @Test("a window created at runtime gets its own agent space")
    func newWindowGetsAnAgentSpace() throws {
        let harness = makeAgentHarness()
        let firstAgentSpace = try #require(harness.first.agentSpaceID)
        let second = try #require(harness.registry.newWindow())
        let secondAgentSpace = try #require(second.agentSpaceID)

        #expect(secondAgentSpace != firstAgentSpace)
        #expect(harness.document.workspace.space(secondAgentSpace)?.profileID
            == harness.document.workspace.agentProfileID)
        #expect(second.activeSpace?.id != secondAgentSpace,
                "the new window shows its empty personal space, not the agent's")
    }

    @Test("an agent read reaches a tab owned by the second window")
    func agentReadRoutesToTheOwningWindow() async throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        let space = try #require(second.agentSpaceID)
        let tab = try harness.registry.agentOpenTab(
            url: URL(string: "https://second.example/"), spaceID: space
        )

        #expect(harness.document.workspace.spaceContaining(item: tab)?.id == space)
        #expect(harness.first.tab(for: tab) == nil,
                "the first controller must not be the one holding the browser")
        let live = try #require(second.tab(for: tab) as? FakeEngineTab)
        live.pageText = "the second window's page"

        let read = try await harness.registry.agentPageText(
            itemID: tab, maxBytes: 1_000, timeout: .seconds(1)
        )
        #expect(read.text == "the second window's page")
        #expect(harness.registry.agentTabObservation(tab) != nil,
                "get_tab's live half must resolve to the controller that owns the browser")
        #expect(harness.first.agentTabObservation(tab) == nil)
    }

    @Test("an item in the key window is opened there when no space is named")
    func agentOpenTabUsesTheKeyWindow() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        harness.registry.activate(second.windowID)

        let tab = try harness.registry.agentOpenTab(url: nil, spaceID: nil)

        #expect(harness.document.workspace.spaceContaining(item: tab)?.id == second.agentSpaceID)
    }

    @Test("reclaim closes a session's tab in the window that owns it")
    func reclaimFansOutAcrossWindows() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        let space = try #require(second.agentSpaceID)
        let session = "as_cross_window_reclaim"
        let tab = try harness.registry.agentOpenTab(url: nil, spaceID: space)
        harness.registry.agentAttributeTab(tab, toSession: session)

        harness.registry.agentReclaimTabs(sessionID: session)

        #expect(harness.document.workspace.item(tab) == nil,
                "the second window's reclaim must close the tab it opened")
    }

    @Test("a page session selected through the registry resolves on the session's window")
    func pageSessionRoutingUsesTheSessionHome() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        let agentProfile = try #require(harness.document.workspace.agentProfileID)
        let session = "as_cross_window_page"
        harness.first.agentActivity.agentDidOpenSession(
            AgentSessionInfo(id: session, name: "Cross-window", profileID: agentProfile)
        )
        let tab = try harness.registry.agentOpenTab(url: nil, spaceID: second.agentSpaceID)

        let page = try harness.registry.agentSelectPageSession(
            sessionID: session, identifier: tab.rawValue
        )

        #expect(page.tabID == tab)
        #expect(harness.registry.agentCurrentPageSession(sessionID: session)?.tabID == tab)
    }

    @Test("every window reports agent events through the registry's sink")
    func eventReporterIsSharedAcrossWindows() throws {
        let harness = makeAgentHarness()
        let recorder = RecordingEventReporter()
        harness.registry.attachAgentEventReporter(recorder)
        let second = try #require(harness.registry.newWindow())

        #expect(harness.first.eventReporter === recorder)
        #expect(second.eventReporter === recorder)
    }

    @Test("a registry window is not released by AppKit when it closes")
    func windowIsNotReleasedOnClose() {
        let harness = makeHarness()

        let window = harness.registry.makeWindow(for: harness.first)

        // The registry owns the window and releases it when the controller goes. Letting AppKit also
        // release it on close crashed inside the engine's view teardown with a second window open
        // (`EXC_BAD_ACCESS` from an autorelease-pool pop), so this is a regression gate, not a style
        // preference.
        #expect(window.isReleasedWhenClosed == false)
    }

    // MARK: - The menu bar is a projection of the registry

    @Test("the menu bar's registry survives the first window closing")
    func menuBarSurvivesTheFirstWindow() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        let agentProfile = try #require(harness.document.workspace.agentProfileID)
        let session = "as_menu_bar"
        harness.first.agentActivity.agentDidOpenSession(
            AgentSessionInfo(id: session, name: "Menu bar", profileID: agentProfile)
        )

        _ = harness.registry.closeWindow(harness.first.windowID)

        // The label reads the shared model, which the closed window's controller also wrote to.
        #expect(harness.registry.agentActivity.sessions.contains { $0.id == session })
        // Every action resolves to a live controller, not the one that just went away.
        #expect(harness.registry.activeController === second)
        harness.registry.perform(CommandID("cmd.toggleAgentPause"))
        #expect(second.cooperation.isPaused)
        #expect(harness.registry.isAgentPaused)
        // Enablement follows the key window.
        #expect(harness.registry.commandContext.hasActiveTab == second.commandContext.hasActiveTab)
    }

    // MARK: - Shared stores (gap 4)

    @Test("a visit recorded in the second window appears in the first")
    func historyIsSharedAcrossWindows() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        second.openTab(url: URL(string: "https://shared.example/"))
        let itemID = try #require(second.activePane?.itemID)
        let tab = try #require(second.makeTab(for: itemID, in: NSView(), bounds: .zero))

        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(
                url: URL(string: "https://shared.example/"), title: "Shared page", isLoading: false
            )
        )

        #expect(harness.first.history.recent().first?.title == "Shared page",
                "the first window must read the same log the second window wrote")
        #expect(second.historyStore === harness.first.historyStore)
    }

    @Test("a download recorded in the second window appears in the first")
    func downloadsAreSharedAcrossWindows() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        second.openTab(url: URL(string: "https://download.example/file"))
        let itemID = try #require(second.activePane?.itemID)
        let tab = try #require(second.makeTab(for: itemID, in: NSView(), bounds: .zero))

        let decision = second.engineTab(
            tab,
            decideDownload: EngineDownload(
                id: 7,
                url: URL(string: "https://download.example/file.pdf"),
                suggestedName: "file.pdf"
            )
        )

        guard case .allow = decision else {
            Issue.record("the download should be allowed")
            return
        }
        #expect(harness.first.downloads.items.first?.fileName == "file.pdf")
        #expect(second.downloadsStore === harness.first.downloadsStore)
    }

    @Test("a setting changed in the second window is visible in the first")
    func settingsAreSharedAcrossWindows() throws {
        let harness = makeAgentHarness()
        let second = try #require(harness.registry.newWindow())
        let homepage = URL(string: "https://home.example/")

        second.settings.homepage = homepage
        second.settings.blocksAdsAndTrackers = false

        #expect(harness.first.settings.homepage == homepage)
        #expect(harness.first.blockedRuleCount == 0,
                "the blocklist is compiled once by the shared settings box, not per window")
        #expect(second.settingsStore === harness.first.settingsStore)
    }
}

/// Records what the surface is told, so the test can prove a second window reports at all.
@MainActor
private final class RecordingEventReporter: AgentEventReporting {
    func agentEvent(_ event: AgentEvent) {}
}
