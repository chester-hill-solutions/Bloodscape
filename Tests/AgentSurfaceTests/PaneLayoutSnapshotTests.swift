import EngineBridge
import Foundation
import XCTest

@testable import AgentSurface
@testable import BaseKit

/// Read the actual wire JSON: nested placement is app state even when another profile's page is hidden.
final class PaneLayoutSnapshotTests: XCTestCase {
    private let profileID = EngineProfileID(rawValue: "pf_panes_personal")
    private let callerID = EngineProfileID(rawValue: "pf_panes_agent")
    private let windowID = WindowID(rawValue: "ws_panes")

    private func object(_ result: ToolResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
    }

    private func workspace(paneCount: Int = 3) -> Workspace {
        let items = (0..<paneCount).map { index in
            SidebarItem(id: SidebarItemID(rawValue: "si_pane_\(index)"),
                content: .tab(TabContent(url: URL(string: "https://private.example/secret-\(index)"))))
        }
        let panes = items.enumerated().map { ContentPane(id: PaneID(rawValue: "pn_\($0.offset)"), itemID: $0.element.id) }
        var space = Space(id: SpaceID(rawValue: "sp_panes"), title: "Personal", profileID: profileID,
            unpinned: items, content: panes)
        if paneCount == 3 {
            let layout = PaneLayout.split(id: "split_outer", arrangement: .row, fraction: 0.6,
                first: .pane(panes[0].id),
                second: .split(id: "split_right", arrangement: .column, fraction: 0.35,
                    first: .pane(panes[1].id), second: .pane(panes[2].id)))
            _ = space.setPaneLayout(layout)
        }
        return Workspace(profiles: [Profile(id: profileID, name: "Personal"),
            Profile(id: callerID, name: "Agent", isAgentProfile: true)],
            windows: [Window(id: windowID, spaces: [space])])
    }

    func testEveryLayoutProjectionReportsMixedGroupsWithoutPageText() throws {
        let workspace = workspace()
        let windowsResult = BrowserSnapshot.windows(workspace, as: callerID)
        let spacesResult = BrowserSnapshot.spaces(workspace, windowID: nil)
        let activeResult = BrowserSnapshot.activeContext(workspace, windowID: windowID, as: callerID)
        let window = try XCTUnwrap((try object(windowsResult)["windows"] as? [[String: Any]])?.first)
        let space = try XCTUnwrap((try object(spacesResult)["spaces"] as? [[String: Any]])?.first)
        let active = try object(activeResult)
        for (result, projected) in [(windowsResult, window), (spacesResult, space), (activeResult, active)] {
            XCTAssertEqual(result.provenance, .appState)
            XCTAssertFalse(result.data.contains("private.example"))
            XCTAssertEqual(projected["arrangement"] as? String, "row")
            XCTAssertEqual((projected["panes"] as? [[String: Any]])?.count, 3)
            XCTAssertNil(projected["pane_layout_truncated"])
            let root = try XCTUnwrap(projected["pane_layout"] as? [String: Any])
            XCTAssertEqual(root["kind"] as? String, "split")
            XCTAssertEqual(root["id"] as? String, "split_outer")
            XCTAssertEqual(root["arrangement"] as? String, "row")
            XCTAssertEqual(root["fraction"] as? Double, 0.6)
            let left = try XCTUnwrap(root["first"] as? [String: Any])
            XCTAssertEqual(left["kind"] as? String, "pane")
            XCTAssertEqual(left["pane_id"] as? String, "pn_0")
            let right = try XCTUnwrap(root["second"] as? [String: Any])
            XCTAssertEqual(right["arrangement"] as? String, "column")
            XCTAssertEqual(right["fraction"] as? Double, 0.35)
            XCTAssertEqual((right["first"] as? [String: Any])?["pane_id"] as? String, "pn_1")
            XCTAssertEqual((right["second"] as? [String: Any])?["pane_id"] as? String, "pn_2")
        }
        XCTAssertNil(active["tab"], "The layout must not widen the caller's profile grant")
    }

    func testOversizedLayoutIsExplicitlyOmittedWithoutDroppingLegacyPaneMetadata() throws {
        let workspace = workspace(paneCount: 1_025)
        let result = BrowserSnapshot.spaces(workspace, windowID: nil)
        let space = try XCTUnwrap((try object(result)["spaces"] as? [[String: Any]])?.first)
        XCTAssertEqual(result.provenance, .appState)
        XCTAssertNil(space["pane_layout"])
        XCTAssertEqual(space["pane_layout_truncated"] as? Bool, true)
        XCTAssertEqual((space["panes"] as? [[String: Any]])?.count, 1_025)
        XCTAssertLessThan(result.data.utf8.count, 200_000)
    }

    func testEmptySpaceHasNoLayoutAndKeepsExistingEmptyShape() throws {
        let workspace = workspace(paneCount: 0)
        let result = BrowserSnapshot.spaces(workspace, windowID: nil)
        let space = try XCTUnwrap((try object(result)["spaces"] as? [[String: Any]])?.first)
        XCTAssertNil(space["pane_layout"])
        XCTAssertNil(space["pane_layout_truncated"])
        XCTAssertEqual(space["arrangement"] as? String, "row")
        XCTAssertEqual((space["panes"] as? [[String: Any]])?.count, 0)
    }

    func testTransientExpandedPaneIsAppStateAndLeavesConfiguredLayoutIntact() throws {
        let workspace = workspace()
        let expanded = PaneID(rawValue: "pn_1")
        let windows = BrowserSnapshot.windows(workspace, as: callerID, expandedPaneID: expanded)
        let spaces = BrowserSnapshot.spaces(workspace, windowID: nil, expandedPaneID: expanded)
        let active = BrowserSnapshot.activeContext(workspace, windowID: windowID, as: callerID, expandedPaneID: expanded)
        let window = try XCTUnwrap((try object(windows)["windows"] as? [[String: Any]])?.first)
        let space = try XCTUnwrap((try object(spaces)["spaces"] as? [[String: Any]])?.first)
        let activeContext = try object(active)
        let configured = try XCTUnwrap((try object(BrowserSnapshot.activeContext(workspace,
            windowID: windowID, as: callerID)))["pane_layout"] as? NSDictionary)
        for (result, projected) in [(windows, window), (spaces, space), (active, activeContext)] {
            XCTAssertEqual(result.provenance, .appState)
            XCTAssertEqual(projected["expanded_pane_id"] as? String, "pn_1")
            XCTAssertEqual(projected["pane_layout"] as? NSDictionary, configured,
                           "Expanding one pane must not replace the saved mixed layout with a leaf")
            XCTAssertEqual((projected["panes"] as? [[String: Any]])?.count, 3)
            XCTAssertFalse(result.data.contains("private.example"))
        }
        XCTAssertNil(activeContext["tab"], "Transient layout metadata must not widen page access")
    }

    func testExpandedPaneIsOmittedAfterRestoreOrWhenIdentifierIsStaleOrInactive() throws {
        var workspace = workspace()
        let inactivePane = ContentPane(id: PaneID(rawValue: "pn_inactive"), itemID: .mint())
        let inactive = Space(id: SpaceID(rawValue: "sp_inactive"), title: "Other", profileID: profileID,
            content: [inactivePane])
        workspace.windows[0].spaces.append(inactive)
        for expanded in [nil, PaneID(rawValue: "pn_stale"), inactivePane.id] {
            let windows = BrowserSnapshot.windows(workspace, as: callerID, expandedPaneID: expanded)
            let spaces = BrowserSnapshot.spaces(workspace, windowID: nil, expandedPaneID: expanded)
            let active = BrowserSnapshot.activeContext(workspace, windowID: windowID, as: callerID, expandedPaneID: expanded)
            let window = try XCTUnwrap((try object(windows)["windows"] as? [[String: Any]])?.first)
            let projectedSpaces = try XCTUnwrap(try object(spaces)["spaces"] as? [[String: Any]])
            XCTAssertNil(window["expanded_pane_id"])
            XCTAssertNil(try object(active)["expanded_pane_id"])
            XCTAssertTrue(projectedSpaces.allSatisfy { $0["expanded_pane_id"] == nil })
        }
    }
}
