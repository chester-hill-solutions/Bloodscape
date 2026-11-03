import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `read_table` through the whole surface: catalogue, validation, dispatch, payload.
///
/// The seam tests prove the controller asks the engine the right question; this proves the *wire shape*
/// a caller receives — the exact keys, the normalised defaults, and that a page's refusal arrives as a
/// typed failure rather than as an empty table. Those are the two things a caller codes against and a
/// refactor can break silently.
@MainActor
@Suite("The read_table tool")
struct TableToolTests {

    /// A page whose table read the test scripts, recording every query the host built.
    @MainActor
    private final class FakeTablePage: AgentPageReading {
        var table = AgentTable(headers: [], rows: [], rowCount: 0, nextOffset: 0, isTruncated: false)
        var error: AgentPageReadError?
        private(set) var queries: [EngineTableQuery] = []

        func agentPageTable(
            itemID: SidebarItemID,
            query: EngineTableQuery,
            timeout: Duration
        ) async throws -> AgentTable {
            queries.append(query)
            if let error { throw error }
            return table
        }

        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            throw AgentPageReadError.unsupported
        }
        func agentDistilledPage(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDistilledPage {
            throw AgentPageReadError.unsupported
        }
        func agentPageElements(itemID: SidebarItemID, maxHandles: Int, timeout: Duration) async throws -> AgentPageElements {
            throw AgentPageReadError.unsupported
        }
        func agentDOMOutline(itemID: SidebarItemID, maxNodes: Int, timeout: Duration) async throws -> AgentDOMOutline {
            throw AgentPageReadError.unsupported
        }
        func agentPageScreenshot(itemID: SidebarItemID, maxPixelSize: Int, timeout: Duration) async throws -> AgentPageScreenshot {
            throw AgentPageReadError.unsupported
        }
    }

    @MainActor
    private final class World {
        let page = FakeTablePage()
        var state: AgentSurfaceState
        let directory: URL
        private var cachedHost: AgentSurfaceHost?

        init() {
            var workspace = Workspace.bootstrap(defaultProfileID: .mint())
            let agentProfile = EngineProfileID.mint()
            workspace.profiles.append(
                Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
            )
            var agentSpace = Space(title: "Agent", profileID: agentProfile)
            agentSpace.append(
                SidebarItem(id: SidebarItemID(rawValue: "si_table"),
                            content: .tab(TabContent(url: URL(string: "https://a.test/grid")))),
                to: .unpinned
            )
            workspace.windows[0].spaces.append(agentSpace)
            state = AgentSurfaceState(
                workspace: workspace,
                history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
                activeWindowID: workspace.windows[0].id
            )
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("crab-table-\(UUID().uuidString.prefix(8))")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        func host() -> AgentSurfaceHost {
            if let cachedHost { return cachedHost }
            let host = AgentSurfaceHost(
                configuration: .init(supportDirectory: directory,
                                     socketPath: directory.appendingPathComponent("agent.sock").path,
                                     waitForCDPPort: false),
                stateProvider: { self.state },
                pageReader: page
            )
            cachedHost = host
            return host
        }

        func call(_ tool: String, _ arguments: [String: String]) async throws -> [String: Any] {
            let host = host()
            let reply = try await Task.detached {
                try host.call(tool, arguments: arguments, transport: .stdio, sessionID: "as_table")
            }.value
            return try #require(
                try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
            )
        }
    }

    /// The envelope's `data` is a JSON **string**, so a payload assertion decodes it once more.
    private func payloadData(_ payload: [String: Any]) throws -> [String: Any] {
        let raw = try #require(payload["data"] as? String)
        return try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
    }

    @Test("read_table returns the contract's keys and the page's own values")
    func returnsTheContractShape() async throws {
        let world = World()
        world.page.table = AgentTable(
            headers: ["Name", "Qty"],
            rows: [
                [EngineTable.Cell(text: "Apples", rowspan: 1, colspan: 1),
                 EngineTable.Cell(text: "3", rowspan: 1, colspan: 1)],
                [EngineTable.Cell(text: "Pears", rowspan: 2, colspan: 1),
                 EngineTable.Cell(text: "4", rowspan: 1, colspan: 1)],
            ],
            rowCount: 2,
            nextOffset: 2,
            mutationGen: 5,
            isTruncated: false
        )

        let payload = try await world.call("read_table", ["tab_id": "si_table"])
        let data = try payloadData(payload)

        #expect(data["tab_id"] as? String == "si_table")
        #expect(data["headers"] as? [String] == ["Name", "Qty"])
        #expect(data["row_count"] as? Int == 2)
        #expect(data["next_offset"] as? Int == 2)
        #expect(data["mutation_gen"] as? Int == 5)
        #expect(data["truncated"] as? Bool == false)

        let rows = try #require(data["rows"] as? [[[String: Any]]])
        #expect(rows.count == 2)
        #expect(rows[0][0]["text"] as? String == "Apples")
        #expect(rows[0][0]["rowspan"] as? Int == 1)
        #expect(rows[1][0]["rowspan"] as? Int == 2, "a span is the page's integer")

        // The row window is normalised in even when the caller omitted it, so nothing downstream sees
        // an absent one — the same rule every defaulted argument follows.
        let query = try #require(world.page.queries.first)
        #expect(query.offset == 0)
        #expect(query.limit == 100)
        #expect(query.includeRowHandles == false)
        #expect(query.selector == nil)
        #expect(query.rowSelector == nil)
        #expect(data["row_handles"] == nil, "a caller that did not ask for handles must not see an empty list")
    }

    @Test("include_row_handles returns one handle per row, aligned with rows")
    func returnsRowHandles() async throws {
        let world = World()
        world.page.table = AgentTable(
            headers: ["Name"],
            rows: [[EngineTable.Cell(text: "Apples")], [EngineTable.Cell(text: "Pears")]],
            rowCount: 2,
            nextOffset: 2,
            isTruncated: false,
            rowHandles: [
                EngineTable.RowHandle(handle: "eh_1", frameID: "f-1"),
                EngineTable.RowHandle(handle: "eh_2"),
            ]
        )

        let payload = try await world.call(
            "read_table", ["tab_id": "si_table", "include_row_handles": "true", "limit": "2"]
        )
        let data = try payloadData(payload)
        let handles = try #require(data["row_handles"] as? [[String: Any]])

        #expect(handles.count == 2)
        #expect(handles[0]["handle"] as? String == "eh_1")
        #expect(handles[0]["frame_id"] as? String == "f-1")
        #expect(handles[1]["frame_id"] == nil, "a top-document handle carries no frame")
        #expect(world.page.queries.first?.includeRowHandles == true)
    }

    @Test("a truncated page's note names the cursor to continue from")
    func namesTheCursorInTheNote() async throws {
        let world = World()
        world.page.table = AgentTable(
            headers: [],
            rows: [[EngineTable.Cell(text: "a")]],
            rowCount: 4,
            nextOffset: 1,
            isTruncated: true
        )

        let payload = try await world.call("read_table", ["tab_id": "si_table", "limit": "1"])
        let note = try #require(payload["note"] as? String)
        #expect(note.contains("offset=1"), "the note must name next_offset: offset+limit would skip rows")
        #expect(note.contains("of 4"), "the whole-table count is what makes the cursor meaningful")
    }

    /// The trap the error case exists for: "no table matches" must not arrive as an empty table, and
    /// must not be reported as a form-field failure either.
    @Test("a page's refusal arrives as a typed failure, not an empty table")
    func aRefusalIsTyped() async throws {
        let world = World()
        world.page.error = .noSuchTable("#grid")

        do {
            _ = try await world.call("read_table", ["tab_id": "si_table", "selector": "#grid"])
            Issue.record("expected noSuchTable")
        } catch let error as AgentPageReadError {
            #expect(error == .noSuchTable("#grid"))
        }
    }
}
