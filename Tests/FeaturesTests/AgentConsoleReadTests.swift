import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The console read at the controller seam: same scope rules as the other page reads, and a backend
/// with no buffer is `unsupported` rather than an empty list.
@MainActor
@Suite("Reading the console")
struct AgentConsoleReadTests {

    private struct Harness {
        var controller: BrowserController
        var tab: FakeEngineTab
        var itemID: SidebarItemID
    }

    private func makeHarness() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let item = SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.test/"))))
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [item],
            content: [ContentPane(itemID: item.id)]
        )
        workspace.windows[0].spaces.append(space)
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        _ = controller.makeTab(for: item.id, in: NSView(), bounds: .zero)
        return Harness(controller: controller, tab: engine.createdTabs.last!, itemID: item.id)
    }

    @Test("the console read returns the engine's bounded snapshot")
    func readsTheBuffer() async throws {
        let harness = makeHarness()
        harness.tab.consoleLogResult = EngineConsoleLog(
            entries: [
                EngineConsoleEntry(level: .error, message: "boom", source: "a.js", line: 3, sequence: 1)
            ],
            total: 4, dropped: 3, matched: 1
        )

        let log = try await harness.controller.agentConsoleLog(
            itemID: harness.itemID, limit: 20, level: .error, timeout: .seconds(1)
        )

        #expect(log.entries.first?.message == "boom")
        #expect(log.dropped == 3)
        #expect(harness.tab.consoleLogRequests.count == 1)
        #expect(harness.tab.consoleLogRequests.first?.level == .error)
    }

    @Test("a backend with no buffer says so instead of inventing an empty console")
    func unsupportedIsRefused() async throws {
        let harness = makeHarness()

        await #expect(throws: AgentPageReadError.unsupported) {
            _ = try await harness.controller.agentConsoleLog(
                itemID: harness.itemID, limit: 20, level: nil, timeout: .seconds(1)
            )
        }
    }
}
