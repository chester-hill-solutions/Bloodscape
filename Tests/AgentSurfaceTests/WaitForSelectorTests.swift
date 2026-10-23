import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `wait_for_selector` at the surface: its schema, its validation, and the **evidence** it returns
/// (`AGENT-SURFACE.md` §5 — evidence, not a bare boolean).
///
/// The property this file exists to pin is the one the tool turns on: the honest answers to "is it there
/// yet" are more than two. A selector that matched a hidden element, one that matched nothing, and a page
/// that never answered must all be *distinguishable* in the payload, or a caller waiting for an
/// addressable element cannot tell "not yet" from "never".
@Suite("wait_for_selector — schema, validation and evidence")
struct WaitForSelectorTests {

    @Test("the schema requires a tab and a selector, and declares a bounded, defaulted timeout")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.acting.first { $0.name == "wait_for_selector" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["tab_id", "selector"])

        let properties = try #require(root["properties"] as? [String: Any])
        let timeout = try #require(properties["timeout_ms"] as? [String: Any])
        #expect(timeout["type"] as? String == "integer")
        #expect(timeout["default"] as? Int == 30_000)
        #expect(timeout["minimum"] as? Int == 1)
        #expect(timeout["maximum"] as? Int == 120_000)

        #expect(descriptor.returnsPageContent, "the matched handle, role and box are page-authored")
    }

    @Test("the timeout and the selector are normalised in even when the caller omits one")
    func normalisation() throws {
        guard case .success(let arguments) = ToolCatalog.validate(
            "wait_for_selector", arguments: ["tab_id": "si_a", "selector": "  #go  "]
        ) else {
            _ = Issue.record("a tab_id and selector must validate")
            return
        }
        #expect(arguments["tab_id"] == "si_a")
        #expect(arguments["selector"] == "#go", "surrounding whitespace is not part of a selector")
        #expect(arguments["timeout_ms"] == "30000", "the host must never have to reason about 'absent'")
    }

    @Test("a blank selector, or none at all, is refused as missing")
    func selectorRequired() {
        #expect(throws: ToolArgumentError.missing("selector")) {
            _ = try ToolCatalog.validate("wait_for_selector", arguments: ["tab_id": "si_a"]).get()
        }
        #expect(throws: ToolArgumentError.missing("selector")) {
            _ = try ToolCatalog.validate("wait_for_selector", arguments: ["tab_id": "si_a", "selector": "   "]).get()
        }
    }

    @Test("an out-of-range or unparseable timeout is refused rather than clamped")
    func timeoutBounds() {
        #expect(throws: ToolArgumentError.outOfRange("timeout_ms", 0, 1...120_000)) {
            _ = try ToolCatalog.validate(
                "wait_for_selector", arguments: ["tab_id": "si_a", "selector": "#go", "timeout_ms": "0"]
            ).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("timeout_ms", "soon")) {
            _ = try ToolCatalog.validate(
                "wait_for_selector", arguments: ["tab_id": "si_a", "selector": "#go", "timeout_ms": "soon"]
            ).get()
        }
    }

    @Test("a wrong-prefix tab id is refused as not-an-id, not quietly accepted as a tab")
    func idShape() {
        #expect(throws: ToolArgumentError.notAnID("tab_id", "sp_a")) {
            _ = try ToolCatalog.validate("wait_for_selector", arguments: ["tab_id": "sp_a", "selector": "#go"]).get()
        }
    }

    // MARK: Evidence

    private func observation(
        pageAnswered: Bool = true,
        matched: Bool,
        found: Bool,
        handle: String? = nil,
        role: String? = nil,
        timedOut: Bool
    ) -> SelectorObservation {
        SelectorObservation(
            tabID: SidebarItemID(rawValue: "si_a"),
            selector: "#go",
            pageAnswered: pageAnswered,
            matched: matched,
            found: found,
            handle: handle,
            role: role,
            box: found ? EngineElementHandles.Box(x: 1, y: 2, width: 3, height: 4) : nil,
            observedAt: Date(timeIntervalSince1970: 1_700_000_000),
            timedOut: timedOut
        )
    }

    @Test("a found element reports its handle, role and box, and is page content")
    func foundPayload() throws {
        let result = BrowserSnapshot.selectorWait(
            itemID: SidebarItemID(rawValue: "si_a"),
            observation: observation(matched: true, found: true, handle: "eh_7", role: "button", timedOut: false)
        )

        #expect(result.tool == "wait_for_selector")
        #expect(result.provenance == .pageContent)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
        #expect(object["tab_id"] as? String == "si_a")
        #expect(object["selector"] as? String == "#go")
        #expect(object["page_answered"] as? Bool == true)
        #expect(object["matched"] as? Bool == true)
        #expect(object["found"] as? Bool == true)
        #expect(object["handle"] as? String == "eh_7")
        #expect(object["role"] as? String == "button")
        #expect(object["timed_out"] as? Bool == false)
        #expect(object["observed_at"] is String, "the observation is timestamped")
        let box = try #require(object["box"] as? [String: Any])
        #expect(box["width"] as? Double == 3)
    }

    /// The distinction the whole tool is built on: matched-but-hidden is **not** the same as matched
    /// nothing, and the payload says which. An invisible element has no point to act on, so it is not
    /// "there" for an acting verb — but it *is* present, and a caller waiting for a spinner to disappear
    /// needs to know the difference.
    @Test("matched-but-hidden and matched-nothing are distinguishable in the payload")
    func hiddenVersusNothing() throws {
        let hidden = BrowserSnapshot.selectorWait(
            itemID: SidebarItemID(rawValue: "si_a"),
            observation: observation(matched: true, found: false, timedOut: true)
        )
        let hiddenObject = try #require(try JSONSerialization.jsonObject(with: Data(hidden.data.utf8)) as? [String: Any])
        #expect(hiddenObject["matched"] as? Bool == true)
        #expect(hiddenObject["found"] as? Bool == false)
        #expect(hidden.note?.contains("no positive-area box") == true)
        #expect(hidden.note?.contains("not addressable") == true)

        let nothing = BrowserSnapshot.selectorWait(
            itemID: SidebarItemID(rawValue: "si_a"),
            observation: observation(matched: false, found: false, timedOut: true)
        )
        let nothingObject = try #require(try JSONSerialization.jsonObject(with: Data(nothing.data.utf8)) as? [String: Any])
        #expect(nothingObject["matched"] as? Bool == false)
        #expect(nothing.note?.contains("matched nothing") == true)

        #expect(
            (hiddenObject["matched"] as? Bool) != (nothingObject["matched"] as? Bool),
            "the two must not look alike"
        )
    }

    /// And the third honest answer: no answer at all is not "matched nothing". `page_answered` is what
    /// stops a page that never reported from being read as an empty page.
    @Test("a page that never answered says so rather than reporting no match")
    func unansweredPayload() throws {
        let result = BrowserSnapshot.selectorWait(
            itemID: SidebarItemID(rawValue: "si_a"),
            observation: observation(pageAnswered: false, matched: false, found: false, timedOut: true)
        )
        let object = try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
        #expect(object["page_answered"] as? Bool == false)
        #expect(object["timed_out"] as? Bool == true)
        #expect(result.note?.contains("did not answer") == true)
    }
}
