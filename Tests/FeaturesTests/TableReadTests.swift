import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Reading one table through the controller: what comes back, how it pages, and the ways it can fail.
///
/// The engine here is the fake, so this covers the **seam** — which tab may be read, that the row window
/// and both selectors reach the engine, that the paging cursor is the engine's and not arithmetic done
/// here, and what each refusal means. The script half (which rows a `tbody` holds, where the headers come
/// from, where the byte budget stops) is pinned in `CefTableScriptTests`, against the real script.
///
/// **The tab under test is the agent's own**, exactly as `PageReadTests` does: a read of the bootstrapped
/// user tab is refused (`AgentPageReadError.foreignItem` — `SECURITY-REVIEW.md` SR-2), so the setup
/// builds an agent profile and space and reads a tab in *that*.
@MainActor
@Suite("Reading a table")
struct TableReadTests {

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var agentSpace: SpaceID
        var agentTab: SidebarItemID
    }

    private func makeController() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )

        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(title: "Agent", profileID: agentProfile, unpinned: [agentTab])
        workspace.windows[0].spaces.append(space)

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return Harness(controller: controller, engine: engine, agentSpace: space.id, agentTab: agentTab.id)
    }

    /// Gives the agent's tab a browser, which is the precondition the read requires.
    @discardableResult
    private func giveTheTabABrowser(_ harness: Harness) -> FakeEngineTab {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
        return harness.engine.createdTabs[0]
    }

    private func table(rows: [[EngineTable.Cell]], headers: [String] = []) -> EngineTable {
        EngineTable(headers: headers, rows: rows, rowCount: rows.count, nextOffset: rows.count)
    }

    // MARK: The happy path

    @Test("the table's headers and rows come back, and the row window reached the engine")
    func readsTheTable() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.table = EngineTable(
            headers: ["Name", "Qty"],
            rows: [
                [EngineTable.Cell(text: "Apples"), EngineTable.Cell(text: "3")],
                [EngineTable.Cell(text: "Pears"), EngineTable.Cell(text: "4")],
            ],
            rowCount: 2,
            nextOffset: 2
        )

        let read = try await harness.controller.agentPageTable(
            itemID: harness.agentTab,
            query: EngineTableQuery(selector: "#grid", offset: 0, limit: 100),
            timeout: .seconds(1)
        )

        #expect(read.headers == ["Name", "Qty"])
        #expect(read.rows.map { $0.map(\.text) } == [["Apples", "3"], ["Pears", "4"]])
        #expect(read.rowCount == 2)
        #expect(read.nextOffset == 2)
        #expect(!read.isTruncated)
        #expect(
            tab.requestedTableQueries.map(\.selector) == ["#grid"],
            "the selector has to reach the engine; applying it above the seam would hide a backend that cannot honour it"
        )
        #expect(tab.requestedTableQueries.map(\.limit) == [100])
        #expect(tab.requestedTableQueries.map(\.offset) == [0])
    }

    @Test("the row selector and the handle request reach the engine")
    func carriesTheRowSelectorAndHandleRequest() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.table = table(rows: [[EngineTable.Cell(text: "kept")]])

        _ = try await harness.controller.agentPageTable(
            itemID: harness.agentTab,
            query: EngineTableQuery(rowSelector: "tr.data", includeRowHandles: true),
            timeout: .seconds(1)
        )

        #expect(tab.requestedTableQueries.map(\.rowSelector) == ["tr.data"])
        #expect(tab.requestedTableQueries.map(\.includeRowHandles) == [true])
    }

    /// The paging cursor is the **engine's**, not `offset + limit`. The fake reproduces the engine's
    /// window arithmetic, so a controller that recomputed the cursor itself would fail here.
    @Test("a thousand-row table pages in ten calls with no dropped or repeated row")
    func pagesAThousandRowsExactly() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        let rows = (0..<1000).map { index in
            [EngineTable.Cell(text: "row-\(index)"), EngineTable.Cell(text: String(index))]
        }
        tab.table = EngineTable(headers: ["Name", "Value"], rows: rows, rowCount: rows.count, nextOffset: 0)

        var collected: [[String]] = []
        var offset = 0
        var calls = 0
        while true {
            let page = try await harness.controller.agentPageTable(
                itemID: harness.agentTab,
                query: EngineTableQuery(offset: offset, limit: 100),
                timeout: .seconds(1)
            )
            calls += 1
            #expect(page.rowCount == 1000, "the whole-table count is the page's, not the window's")
            collected.append(contentsOf: page.rows.map { $0.map(\.text) })
            if !page.isTruncated { break }
            #expect(page.nextOffset == offset + page.rows.count, "the cursor advances by whole rows")
            offset = page.nextOffset
        }

        #expect(calls == 10)
        #expect(
            collected == (0..<1000).map { ["row-\($0)", String($0)] },
            "every row exactly once, in order — a count assertion cannot see a duplicate or a gap"
        )
    }

    // MARK: Refusals — each with its own repair

    /// The trap this read exists to avoid: "no table matches" is not "no such field", and reusing that
    /// case would send a caller looking for the wrong kind of node.
    @Test("a selector that matches no table is refused as its own error")
    func refusesASelectorThatMatchesNothing() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.table = EngineTable(status: .noSuchTable)

        await #expect(throws: AgentPageReadError.noSuchTable("#grid")) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab, query: EngineTableQuery(selector: "#grid"), timeout: .seconds(1)
            )
        }
    }

    @Test("a selector that matches something which is not a table is a different refusal")
    func refusesANonTable() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.table = EngineTable(status: .notATable)

        await #expect(throws: AgentPageReadError.notATable("#card")) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab, query: EngineTableQuery(selector: "#card"), timeout: .seconds(1)
            )
        }
    }

    @Test("a selector the page's parser refuses is invalidSelector")
    func refusesAnInvalidSelector() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.table = EngineTable(status: .invalidSelector)

        await #expect(throws: AgentPageReadError.invalidSelector(".not(")) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab, query: EngineTableQuery(selector: ".not("), timeout: .seconds(1)
            )
        }
    }

    @Test("an invalid row selector is named, not silently reported as an empty table")
    func refusesAnInvalidRowSelector() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.table = EngineTable(status: .invalidSelector)

        await #expect(throws: AgentPageReadError.invalidSelector("tr:not(")) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab,
                query: EngineTableQuery(selector: "#grid", rowSelector: "tr:not("),
                timeout: .seconds(1)
            )
        }
    }

    @Test("a table read of a foreign tab is refused, exactly as the other reads are (SR-2)")
    func refusesAForeignTab() async throws {
        let harness = makeController()
        let userSpace = try #require(harness.controller.activeSpace?.id)
        let userTab = try #require(harness.controller.workspace.space(userSpace)?.unpinned.first?.id)

        await #expect(throws: AgentPageReadError.foreignItem(userTab)) {
            try await harness.controller.agentPageTable(
                itemID: userTab, query: EngineTableQuery(), timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a foreign refusal must not have touched the engine")
    }

    /// The same capability argument as the other reads: a table read is granted as `read:page`, so it
    /// must not be able to make the browser fetch anything.
    @Test("a table read of a tab with no browser is refused, and does not give it one")
    func refusesATabWithNoBrowser() async throws {
        let harness = makeController()

        await #expect(throws: AgentPageReadError.noBrowser(harness.agentTab)) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab, query: EngineTableQuery(), timeout: .milliseconds(10)
            )
        }
        #expect(harness.engine.createdTabs.isEmpty, "a read must not bring a browser into existence")
    }

    @Test("a page that never answers a table read is a timeout, not a hang and not an empty table")
    func reportsATimeout() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.stallsReads = true

        await #expect(throws: AgentPageReadError.timedOut(harness.agentTab)) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab, query: EngineTableQuery(), timeout: .milliseconds(10)
            )
        }
    }

    // MARK: Row handles and the frame they came from

    /// A row handle is an element handle: it has to be registered against the document it came from, or
    /// a click on a row read inside an iframe re-enters the top document and clicks the wrong thing.
    @Test("a row handle read in a frame clicks through that frame's document")
    func rowHandlesCarryTheirFrame() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.frames = [
            EngineFrame(id: "main", parentID: nil, name: "", url: "http://a.example/index", isMain: true),
            EngineFrame(id: "same", parentID: "main", name: "grid", url: "http://a.example/grid", isMain: false),
        ]
        tab.frameTables["same"] = EngineTable(
            headers: ["Name"],
            rows: [[EngineTable.Cell(text: "Apples")]],
            rowCount: 1,
            nextOffset: 1,
            rowHandles: [EngineTable.RowHandle(handle: "eh_row_1")]
        )
        let box = EngineElementHandles.Box(x: 10, y: 20, width: 30, height: 40)
        tab.elementBoxSlots = [EngineElementBoxSlot(found: true, role: "passage", box: box)]

        let read = try await harness.controller.agentPageTable(
            itemID: harness.agentTab,
            query: EngineTableQuery(frameID: "same", includeRowHandles: true),
            timeout: .seconds(1)
        )
        #expect(read.rowHandles.first?.frameID == "same", "the engine stamps the frame the script cannot know")

        // The click re-derives the box through the frame-addressed request, which only happens if the
        // handle was registered against "same" rather than left to the top document.
        _ = try await harness.controller.agentClick(
            itemID: harness.agentTab, handle: "eh_row_1", clickCount: 1
        )
        #expect(tab.requestedElementBoxHandles == ["eh_row_1"])
    }

    @Test("a stale frame id is noSuchFrame, never a silent top-document read")
    func refusesAStaleFrame() async throws {
        let harness = makeController()
        let tab = giveTheTabABrowser(harness)
        tab.frames = [EngineFrame(id: "main", parentID: nil, name: "", url: "http://a.example/", isMain: true)]
        tab.table = table(rows: [[EngineTable.Cell(text: "x")]])

        await #expect(throws: AgentPageReadError.noSuchFrame("gone")) {
            try await harness.controller.agentPageTable(
                itemID: harness.agentTab, query: EngineTableQuery(frameID: "gone"), timeout: .seconds(1)
            )
        }
    }
}
