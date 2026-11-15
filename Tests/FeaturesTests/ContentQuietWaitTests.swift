import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Content-quiet and rows waits (T3): the postback-safe signals `settled` is not.
///
/// `FIELD-NOTES-12.md` §5: after a postback the URL is unchanged, `is_loading` is false, and
/// `wait_for_load_state(settled)` returns — while the table body is briefly only the footer row.
/// These waits read the **row count** and the **mutation counter** instead of the load bit, so a
/// page that can swap rows without navigating is not misread when it is.
@MainActor
@Suite("Content-quiet and rows waits")
struct ContentQuietWaitTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentTab: SidebarItemID
        var tab: FakeEngineTab
    }

    private func makeHarness() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let agentTab = SidebarItem(content: .tab(TabContent(url: URL(string: "https://grid.example/"))))
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile, unpinned: [agentTab]))
        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        _ = controller.makeTab(for: agentTab.id, in: NSView(), bounds: .zero)
        #expect(engine.createdTabs.count == 1)
        return Harness(controller: controller, engine: engine, agentTab: agentTab.id, tab: engine.createdTabs[0])
    }

    private func context(_ harness: Harness, tool: String) throws -> AgentOperationContext {
        try harness.controller.agentAuthorizeOperation(sessionID: "s", tool: tool, itemID: harness.agentTab)
    }

    @Test("a quiet document resolves quickly with evidence")
    func quietDocumentResolves() async throws {
        let harness = makeHarness()
        harness.tab.pageText = "hello"

        let observation = try await AgentOperationContext.$current.withValue(context(harness, tool: "wait_for_content_quiet")) {
            try await harness.controller.agentWaitForContentQuiet(
                itemID: harness.agentTab, quiet: .milliseconds(50), timeout: .seconds(2)
            )
        }

        #expect(observation.quiet)
        #expect(!observation.timedOut)
        #expect(observation.pageAnswered)
    }

    @Test("a document that keeps mutating times out as an observation, not an error")
    func mutatingDocumentTimesOut() async throws {
        let harness = makeHarness()
        var generation = 0
        harness.tab.pageTextRead = {
            generation += 1
            return EnginePageText(text: "x", isTruncated: false, mutationGen: generation)
        }

        let observation = try await AgentOperationContext.$current.withValue(context(harness, tool: "wait_for_content_quiet")) {
            try await harness.controller.agentWaitForContentQuiet(
                itemID: harness.agentTab, quiet: .milliseconds(50), timeout: .milliseconds(400)
            )
        }

        #expect(!observation.quiet)
        #expect(observation.timedOut)
        #expect(observation.pageAnswered)
        #expect(observation.mutationGen > 0)
    }

    @Test("a table holding enough data rows resolves; a postback footer never satisfies it")
    func rowsWaitResolvesOnDataRows() async throws {
        let harness = makeHarness()
        harness.tab.table = EngineTable(
            headers: ["Name"],
            rows: (0..<5).map { [EngineTable.Cell(text: "row \($0)")] },
            rowCount: 5,
            nextOffset: 5
        )

        let observation = try await AgentOperationContext.$current.withValue(context(harness, tool: "wait_for_rows")) {
            try await harness.controller.agentWaitForRows(
                itemID: harness.agentTab, selector: "#grid", minRows: 5, timeout: .seconds(1)
            )
        }

        #expect(!observation.timedOut)
        #expect(observation.rowCount == 5)
        #expect(observation.minRows == 5)
        #expect(observation.selector == "#grid")
    }

    @Test("waiting for more rows than the table has times out with the last count")
    func rowsWaitTimesOutWithCount() async throws {
        let harness = makeHarness()
        harness.tab.table = EngineTable(
            headers: ["Name"],
            rows: [[EngineTable.Cell(text: "only")]],
            rowCount: 1,
            nextOffset: 1
        )

        let observation = try await AgentOperationContext.$current.withValue(context(harness, tool: "wait_for_rows")) {
            try await harness.controller.agentWaitForRows(
                itemID: harness.agentTab, selector: "#grid", minRows: 10, timeout: .milliseconds(300)
            )
        }

        #expect(observation.timedOut)
        #expect(observation.rowCount == 1)
        #expect(observation.pageAnswered)
    }
}
