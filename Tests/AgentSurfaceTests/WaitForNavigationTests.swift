import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `wait_for_navigation` at the surface: its schema, its validation, and the **evidence** payload it
/// returns (`AGENT-SURFACE.md` §5 — "return evidence (the observed state + timestamp), not a bare
/// boolean").
@Suite("wait_for_navigation — schema, validation and evidence")
struct WaitForNavigationTests {

    @Test("the schema requires a tab and declares a bounded, defaulted timeout")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.readOnly.first { $0.name == "wait_for_navigation" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["tab_id"])

        let properties = try #require(root["properties"] as? [String: Any])
        let timeout = try #require(properties["timeout_ms"] as? [String: Any])
        #expect(timeout["type"] as? String == "integer")
        #expect(timeout["default"] as? Int == 30_000)
        #expect(timeout["minimum"] as? Int == 1)
        #expect(timeout["maximum"] as? Int == 120_000)

        #expect(descriptor.returnsPageContent, "the observed title and URL are page-authored")
    }

    @Test("the timeout is normalised in even when the caller omits it")
    func defaultTimeout() throws {
        guard case .success(let arguments) = ToolCatalog.validate("wait_for_navigation", arguments: ["tab_id": "si_a"]) else {
            _ = Issue.record("a bare tab_id must validate")
            return
        }
        #expect(arguments["tab_id"] == "si_a")
        #expect(arguments["timeout_ms"] == "30000", "the host must never have to reason about 'absent'")
    }

    @Test("an out-of-range or unparseable timeout is refused rather than clamped")
    func timeoutBounds() {
        #expect(throws: ToolArgumentError.outOfRange("timeout_ms", 0, 1...120_000)) {
            _ = try ToolCatalog.validate("wait_for_navigation", arguments: ["tab_id": "si_a", "timeout_ms": "0"]).get()
        }
        #expect(throws: ToolArgumentError.outOfRange("timeout_ms", 120_001, 1...120_000)) {
            _ = try ToolCatalog.validate("wait_for_navigation", arguments: ["tab_id": "si_a", "timeout_ms": "120001"]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("timeout_ms", "soon")) {
            _ = try ToolCatalog.validate("wait_for_navigation", arguments: ["tab_id": "si_a", "timeout_ms": "soon"]).get()
        }
    }

    @Test("a wrong-prefix id is refused as not-an-id, not quietly accepted as a tab")
    func idShape() {
        #expect(throws: ToolArgumentError.notAnID("tab_id", "sp_a")) {
            _ = try ToolCatalog.validate("wait_for_navigation", arguments: ["tab_id": "sp_a"]).get()
        }
    }

    /// The whole point of §5's "evidence, not a boolean": `timed_out` is a **separate field** from
    /// `is_loading`, so a client never has to deduce "we gave up" from a flag's value.
    @Test("the payload carries timed_out beside is_loading, and is page content")
    func payload() throws {
        let observation = NavigationObservation(
            tabID: SidebarItemID(rawValue: "si_a"),
            url: "https://x.example/",
            title: "X",
            isLoading: true,
            observedAt: Date(timeIntervalSince1970: 1_700_000_000),
            timedOut: true
        )
        let result = BrowserSnapshot.navigationWait(
            itemID: SidebarItemID(rawValue: "si_a"),
            observation: observation
        )

        #expect(result.tool == "wait_for_navigation")
        #expect(result.provenance == .pageContent)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
        #expect(object["tab_id"] as? String == "si_a")
        #expect(object["url"] as? String == "https://x.example/")
        #expect(object["is_loading"] as? Bool == true)
        #expect(object["timed_out"] as? Bool == true)
        #expect(object["observed_at"] is String, "the observation is timestamped")
        // And the note says plainly that a budget running out is not a failure, because a client that
        // reads only the note should not conclude the tool broke.
        #expect(result.note?.contains("still loading") == true)
    }

    @Test("a settled observation reads as settled, with no timeout")
    func settledPayload() throws {
        let observation = NavigationObservation(
            tabID: SidebarItemID(rawValue: "si_a"),
            url: nil,
            title: "",
            isLoading: false,
            observedAt: Date(),
            timedOut: false
        )
        let result = BrowserSnapshot.navigationWait(itemID: SidebarItemID(rawValue: "si_a"), observation: observation)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
        #expect(object["is_loading"] as? Bool == false)
        #expect(object["timed_out"] as? Bool == false)
        #expect(object["url"] == nil, "a tab with no address reports none rather than an empty string")
    }
}
