import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The navigation and view verbs an agent gained after the surface-gap scan: reload/stop/back/forward,
/// explicit zoom, pane width, restore-own-close, and the live half of `get_tab`.
///
/// The engine is the fake, so this covers the **seam**: which tab may be acted on, that the cache policy
/// reaches the engine, that zoom is explicit and bounded rather than stepped, that pane geometry is
/// refused for a shared or foreign tab, and that restore can only reach a tab this session closed.
@MainActor
@Suite("Agent navigation and view verbs")
struct AgentNavigationCommandTests {

    private func makeController() -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine,
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        return (controller, engine)
    }

    private func openAgentTab(_ controller: BrowserController) throws -> SidebarItemID {
        try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)
    }

    // MARK: Navigation

    @Test("reload, force reload, stop, back and forward reach the engine")
    func navigationCommandsReachTheEngine() throws {
        let (controller, engine) = makeController()
        let tabID = try openAgentTab(controller)
        let tab = try #require(engine.createdTabs.last)

        let reload = try controller.agentReload(itemID: tabID, ignoringCache: false)
        let forced = try controller.agentReload(itemID: tabID, ignoringCache: true)
        let stopped = try controller.agentStopLoading(itemID: tabID)
        let back = try controller.agentGoBack(itemID: tabID)
        let forward = try controller.agentGoForward(itemID: tabID)

        #expect(reload.action == .reload && forced.action == .forceReload)
        #expect(stopped.action == .stop && back.action == .back && forward.action == .forward)
        #expect(tab.calls.contains(.reload(ignoringCache: false)))
        #expect(tab.calls.contains(.reload(ignoringCache: true)))
        #expect(tab.calls.contains(.stopLoading))
        #expect(tab.calls.contains(.goBack))
        #expect(tab.calls.contains(.goForward))
    }

    @Test("the command reports the history state as it is, not a claim that navigation finished")
    func navigationReportsObservedState() throws {
        let (controller, engine) = makeController()
        let tabID = try openAgentTab(controller)
        let tab = try #require(engine.createdTabs.last)
        tab.state = EngineNavigationState(
            url: URL(string: "https://agent.example/"),
            title: "Agent",
            isLoading: true,
            progress: 0.4,
            canGoBack: true,
            canGoForward: false
        )

        let result = try controller.agentGoForward(itemID: tabID)

        #expect(result.isLoading && result.canGoBack && !result.canGoForward)
    }

    @Test("navigation refuses a tab outside this session's own space")
    func navigationRefusesForeignTabs() throws {
        let (controller, _) = makeController()
        let personTab = try #require(controller.activePane?.itemID)

        #expect(throws: AgentActionError.foreignItem(personTab)) {
            try controller.agentReload(itemID: personTab, ignoringCache: false)
        }
        #expect(throws: AgentActionError.foreignItem(personTab)) {
            try controller.agentGoBack(itemID: personTab)
        }
    }

    // MARK: Zoom

    @Test("zoom is explicit, bounded, and reports the factor the engine gives")
    func zoomIsExplicitAndBounded() throws {
        let (controller, engine) = makeController()
        let tabID = try openAgentTab(controller)
        let tab = try #require(engine.createdTabs.last)
        tab.zoomFactor = 1.44

        let explicit = try controller.agentSetZoom(itemID: tabID, level: 0.5)
        #expect(explicit.level == 0.5 && explicit.zoomFactor == 1.44)
        #expect(tab.calls.contains(.setZoom(0.5)))
        #expect(controller.live(tabID).zoom == 0.5)

        // The same call twice is the same zoom, which a step-based verb could not promise.
        let again = try controller.agentSetZoom(itemID: tabID, level: 0.5)
        #expect(again.level == 0.5)

        let beyond = try controller.agentSetZoom(itemID: tabID, level: 99)
        #expect(beyond.level == 2, "the level binds to the range the person's zoom commands reach")
    }

    @Test("zoom refuses a non-finite level and a foreign tab")
    func zoomRefusesInvalidInput() throws {
        let (controller, _) = makeController()
        let tabID = try openAgentTab(controller)
        let personTab = try #require(controller.activePane?.itemID)

        #expect(throws: AgentActionError.invalidZoom(.infinity)) {
            try controller.agentSetZoom(itemID: tabID, level: .infinity)
        }
        #expect(throws: AgentActionError.foreignItem(personTab)) {
            try controller.agentSetZoom(itemID: personTab, level: 0)
        }
    }

    // MARK: Pane width

    @Test("pane width is set on the pane showing the agent's tab")
    func paneWidthChangesTheModel() throws {
        let (controller, _) = makeController()
        let tabID = try openAgentTab(controller)

        let result = try controller.agentSetPaneWidth(itemID: tabID, width: .wide1280, customWidth: nil)

        #expect(result.itemID == tabID && result.widthMode == .wide1280)
        let pane = controller.workspace.spaceContaining(item: tabID)?
            .content.first { $0.itemID == tabID }
        #expect(pane?.widthMode == .wide1280)
        #expect(pane?.customWidth == nil)
        #expect(pane?.id == result.paneID)
    }

    /// The custom half of the verb: the override is what the pane renders and what the result
    /// reports, and an explicit preset choice afterwards clears it — a `set_pane_width(width:)`
    /// that left a stale 900 in place would answer "1440" while rendering 900.
    @Test("a custom width overrides the preset for rendering, and a later preset clears it")
    func customWidthOverridesThenClears() throws {
        let (controller, _) = makeController()
        let tabID = try openAgentTab(controller)
        func paneShowing(_ tab: SidebarItemID) -> ContentPane? {
            controller.workspace.spaceContaining(item: tab)?.content.first { $0.itemID == tab }
        }

        let custom = try controller.agentSetPaneWidth(itemID: tabID, width: .contain, customWidth: 900)

        #expect(custom.widthMode == .contain && custom.customWidth == 900)
        #expect(paneShowing(tabID)?.customWidth == 900)
        #expect(paneShowing(tabID)?.viewportWidth == 900,
                "the override is what renders, not the preset stored beside it")

        let preset = try controller.agentSetPaneWidth(itemID: tabID, width: .wide1440, customWidth: nil)

        #expect(preset.widthMode == .wide1440 && preset.customWidth == nil)
        #expect(paneShowing(tabID)?.customWidth == nil,
                "an explicit preset choice drops the override, or the answer would be a lie")
        #expect(paneShowing(tabID)?.viewportWidth == 1440)
    }

    @Test("pane geometry is the person's arrangement, so a foreign tab is refused")
    func paneWidthRefusesForeignTabs() throws {
        let (controller, _) = makeController()
        let personTab = try #require(controller.activePane?.itemID)

        #expect(throws: AgentActionError.foreignItem(personTab)) {
            try controller.agentSetPaneWidth(itemID: personTab, width: .wide1440, customWidth: nil)
        }
    }

    // MARK: Restore

    @Test("restore brings back the tab this session closed, with a browser again")
    func restoreOwnClosedTab() throws {
        let (controller, engine) = makeController()
        let tabID = try openAgentTab(controller)
        try controller.agentCloseTab(itemID: tabID)
        #expect(controller.workspace.item(tabID) == nil)

        let restored = try controller.agentRestoreLastClosed()

        #expect(restored.itemID == tabID)
        #expect(controller.workspace.item(tabID) != nil)
        #expect(controller.workspace.spaceContaining(item: tabID)?.id == controller.agentSpaceID)
        #expect(engine.createdTabs.count >= 2, "a restored tab gets a new browser, not a dangling id")
        #expect(throws: AgentActionError.nothingToRestore) {
            try controller.agentRestoreLastClosed()
        }
    }

    @Test("restore cannot resurrect a tab the person closed")
    func restoreDoesNotReachThePersonArchive() throws {
        let (controller, _) = makeController()
        let personTab = try #require(controller.activePane?.itemID)
        // A second tab, so closing the first is not the last-pane rule's refusal.
        controller.openTab(url: URL(string: "https://person.example/"), spaceID: nil)
        controller.perform(CommandID("cmd.archiveTab"), target: personTab)
        #expect(controller.workspace.item(personTab) == nil, "the person's close did happen")

        #expect(throws: AgentActionError.nothingToRestore) {
            try controller.agentRestoreLastClosed()
        }
        #expect(controller.workspace.item(personTab) == nil, "the agent did not resurrect it")
    }

    @Test("restore is per session: one agent session cannot restore another's close")
    func restoreIsPerSession() throws {
        let (controller, _) = makeController()
        let tabID = try openAgentTab(controller)

        try AgentOperationContext.$current.withValue(
            AgentOperationContext(sessionID: "as_a", tool: "close_tab")
        ) {
            try controller.agentCloseTab(itemID: tabID)
        }

        try AgentOperationContext.$current.withValue(
            AgentOperationContext(sessionID: "as_b", tool: "restore_last_closed")
        ) {
            #expect(throws: AgentActionError.nothingToRestore) {
                try controller.agentRestoreLastClosed()
            }
        }

        let restored = try AgentOperationContext.$current.withValue(
            AgentOperationContext(sessionID: "as_a", tool: "restore_last_closed")
        ) {
            try controller.agentRestoreLastClosed()
        }
        #expect(restored.itemID == tabID)
    }

    // MARK: Live observation

    @Test("get_tab's live half reports engine state for a tab with a browser, and nil without one")
    func liveObservation() throws {
        let (controller, engine) = makeController()
        let tabID = try openAgentTab(controller)
        let tab = try #require(engine.createdTabs.last)
        tab.state = EngineNavigationState(
            url: URL(string: "https://agent.example/"),
            title: "Agent",
            isLoading: true,
            progress: 0.4,
            canGoBack: true,
            canGoForward: false
        )
        tab.isMuted = true
        tab.zoomFactor = 1.2

        let observation = try #require(controller.agentTabObservation(tabID))
        #expect(observation.isLoading)
        #expect(observation.canGoBack && !observation.canGoForward)
        #expect(observation.progress == 0.4)
        #expect(observation.isMuted)
        #expect(observation.zoomFactor == 1.2)

        let personTab = try #require(controller.activePane?.itemID)
        #expect(controller.ensureTab(for: personTab) != nil)
        #expect(controller.agentTabObservation(personTab) != nil)
        #expect(controller.agentTabObservation(SidebarItemID(rawValue: "si_missing")) == nil)
    }
}
