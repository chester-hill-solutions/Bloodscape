import XCTest

@testable import AgentSurface
import BaseKit

/// Freezes the agent's verb surface (INTERACTION-SURFACE-PLAN.md, G4).
///
/// The no-ambush gate scans for *calls* to the focus/context verbs. This test closes the other door:
/// a new **verb** added to an agent-facing protocol. Swift has no runtime reflection over protocol
/// requirements, so the check is a source-shape freeze over the declarations — the same technique
/// `PolicyEngineTests` uses over `PolicyRequest`'s stored fields.
///
/// Adding a verb is a deliberate act: it must change this test and the gate's threat model in the
/// same review.
final class AgentVerbSurfaceTests: XCTestCase {

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // AgentSurfaceTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // package root
    }

    private func agentVerbs(in relativePath: String) throws -> Set<String> {
        let url = repoRoot.appendingPathComponent(relativePath)
        let text = try String(contentsOf: url, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"func\s+(agent[A-Za-z0-9_]+)\s*\("#)
        let range = NSRange(text.startIndex..., in: text)
        return Set(regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        })
    }

    func testActionPerformingVerbSetIsFrozen() throws {
        let expected: Set<String> = [
            "agentOpenTab",
            "agentOpenSplit",
            "agentCloseSplit",
            "agentCloseTabs",
            "agentAttributeTab",
            "agentReclaimTabs",
            "agentDetachSession",
            "agentNavigate",
            "agentCloseTab",
            "agentSetPinned",
            "agentMoveTab",
            "agentReload",
            "agentStopLoading",
            "agentGoBack",
            "agentGoForward",
            "agentSetZoom",
            "agentSetPaneWidth",
            "agentRestoreLastClosed",
        ]
        XCTAssertEqual(
            try agentVerbs(in: "Sources/BaseKit/AgentActionPerforming.swift"),
            expected,
            "A verb was added, renamed, or removed. Change this test and the gate together."
        )
    }

    func testPageActingVerbSetIsFrozen() throws {
        // Compared as a **set**: the property is which verbs exist, not the order a source scan happens
        // to emit them in. Point addressing added the two that make a surface without addressable
        // controls reachable — the read and the click.
        XCTAssertEqual(
            Set(try agentVerbs(in: "Sources/BaseKit/AgentPageActing.swift")),
            Set(["agentClick", "agentTypeText", "agentFill", "agentPressKey", "agentScroll",
                 "agentScrollIntoView", "agentClickAt", "agentElementAtPoint", "agentSetField",
                 "agentCheck", "agentUploadFile"]),
            "A page-acting verb was added, renamed, or removed."
        )
    }

    func testNativeControlVerbSetIsFrozen() throws {
        XCTAssertEqual(try agentVerbs(in: "Sources/BaseKit/AgentNativeControls.swift"),
            Set(["agentPageDialog", "agentHandleDialog", "agentNativeSurfaces",
                 "agentCancelNativeSurface", "agentSelectOption"]))
    }

    /// Every acting tool that **changes** the browser must map to a protocol verb. The reads and the
    /// conversation tools deliberately do not: they go through the page reader, the page actor, or
    /// the activity seam, and pretending otherwise would invent a verb that does not exist.
    func testEveryMutationToolHasAVerb() {
        let map: [String: String] = [
            "open_tab": "agentOpenTab",
            "open_split": "agentOpenSplit",
            "close_split": "agentCloseSplit",
            "navigate": "agentNavigate",
            "close_tab": "agentCloseTab",
            "close_tabs": "agentCloseTabs",
            "pin_tab": "agentSetPinned",
            "move_tab": "agentMoveTab",
            "click": "agentClick",
            "type_text": "agentTypeText",
            // A saved credential is typed through the same native path as `type_text`; the
            // store and origin check are the host's, not a second protocol verb.
            "fill_secret": "agentTypeText",
            "fill": "agentFill",
            "press_key": "agentPressKey",
            "scroll": "agentScroll",
            "scroll_into_view": "agentScrollIntoView",
            "click_at": "agentClickAt",
            "set_field": "agentSetField",
            "check": "agentCheck",
            "upload_file": "agentUploadFile",
            "select_option": "agentSelectOption",
            "handle_dialog": "agentHandleDialog",
            "cancel_surface": "agentCancelNativeSurface",
            "reload": "agentReload",
            "stop": "agentStopLoading",
            "go_back": "agentGoBack",
            "go_forward": "agentGoForward",
            "set_zoom": "agentSetZoom",
            "set_pane_width": "agentSetPaneWidth",
            "cycle_pane_width": "agentSetPaneWidth",
            "restore_last_closed": "agentRestoreLastClosed",
        ]

        let acting = Set((ToolCatalog.acting + ToolCatalog.pageActions).map(\.name))
        for (tool, verb) in map {
            XCTAssertTrue(acting.contains(tool), "acting tool '\(tool)' is missing from the catalogue")
            XCTAssertFalse(verb.isEmpty)
        }

        let nonMutation: Set<String> = [
            "get_page_text",
            "get_console",
            "screenshot",
            "get_distilled_dom",
            "get_dom_outline",
            "get_element_handles",
            "read_table",
            // The literal page search changes nothing: it observes the page, and its `output: "file"`
            // form writes the session's own scratch copy of what it was already allowed to read. That
            // is not a browser mutation, so it owns no protocol verb — the spill's location, mode and
            // lifetime are `AgentOutSpill`'s contract, not a controller seam.
            "grep_page",
            "get_field", "get_dialog", "get_surfaces",
            "list_frames",
            "element_at_point",
            "wait_for_selector",
            "wait_for_content_quiet",
            "wait_for_rows",
            "ask_user",
            "request_permission",
            "report_activity",
        ]
        // `run` mutates only through the tools it composes. It owns no verb because it never touches
        // a controller seam — every step is re-dispatched as the tool it names, and the capability
        // union in `perform` authorizes the run as a whole (DEC-25). Filing it under `nonMutation`
        // would be the lie that mattered: it would read as "needs no authority", when it is the one
        // tool whose authority is a union of everything its steps need.
        let composedThroughOtherTools: Set<String> = ["run"]
        XCTAssertEqual(
            acting.subtracting(nonMutation).subtracting(composedThroughOtherTools),
            Set(map.keys),
            "Every acting tool that mutates must be mapped to a protocol verb."
        )
    }
}
