import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `wait_for_load_state` at the surface: its schema, its validation, and the **refusal that is the point of
/// this slice** — a vocabulary the engine cannot honour is rejected rather than faked.
///
/// The engine reports one bit (`EngineNavigationState.isLoading`), so the honest states are `settled` and
/// `loading`. Richer states other automation tools name (`domcontentloaded`, `networkidle`) are refused as
/// *unavailable*, and the refusal names the state it could not honour — the same class of honesty as
/// deleting a dead shortcut.
@Suite("wait_for_load_state — schema, validation and the vocabulary it refuses")
struct WaitForLoadStateTests {

    @Test("the schema requires a tab and a state, and advertises exactly the two states the engine reports")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.readOnly.first { $0.name == "wait_for_load_state" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["tab_id", "state"])

        let properties = try #require(root["properties"] as? [String: Any])
        let state = try #require(properties["state"] as? [String: Any])
        #expect(state["enum"] as? [String] == ["settled", "loading"], "the schema and the engine agree on the vocabulary")

        let timeout = try #require(properties["timeout_ms"] as? [String: Any])
        #expect(timeout["default"] as? Int == 30_000)
        #expect(timeout["minimum"] as? Int == 1)
        #expect(timeout["maximum"] as? Int == 120_000)

        #expect(descriptor.returnsPageContent, "the observed title and URL are page-authored")
    }

    @Test("both honest states validate, and the timeout is normalised in")
    func acceptsTheHonestStates() {
        for state in ["settled", "loading"] {
            #expect(
                ToolCatalog.validate("wait_for_load_state", arguments: ["tab_id": "si_a", "state": state])
                    == .success(["tab_id": "si_a", "state": state, "timeout_ms": "30000"])
            )
        }
    }

    /// The refusal that is the *point*: a state we cannot report is not "unknown" (which sounds like a
    /// typo) but **unavailable**, and the error names the state it could not honour.
    @Test("the vocabulary refuses the states we cannot honour, naming them")
    func refusesTheStatesWeCannotHonour() {
        for state in ["domcontentloaded", "networkidle", "commit", "interactive"] {
            #expect(throws: ToolArgumentError.unavailable("state", state)) {
                _ = try ToolCatalog.validate(
                    "wait_for_load_state", arguments: ["tab_id": "si_a", "state": state]
                ).get()
            }
        }
    }

    @Test("an absent or blank state is missing, not silently one of the two")
    func stateRequired() {
        #expect(throws: ToolArgumentError.missing("state")) {
            _ = try ToolCatalog.validate("wait_for_load_state", arguments: ["tab_id": "si_a"]).get()
        }
        #expect(throws: ToolArgumentError.missing("state")) {
            _ = try ToolCatalog.validate("wait_for_load_state", arguments: ["tab_id": "si_a", "state": "  "]).get()
        }
    }

    @Test("a wrong-prefix tab id is refused as not-an-id")
    func idShape() {
        #expect(throws: ToolArgumentError.notAnID("tab_id", "sp_a")) {
            _ = try ToolCatalog.validate("wait_for_load_state", arguments: ["tab_id": "sp_a", "state": "settled"]).get()
        }
    }

    // MARK: Evidence

    @Test("the payload reports both the requested and the observed state, and is page content")
    func payload() throws {
        let observation = LoadStateObservation(
            tabID: SidebarItemID(rawValue: "si_a"),
            requestedState: .settled,
            observedState: .loading,
            url: "https://x.example/",
            title: "X",
            observedAt: Date(timeIntervalSince1970: 1_700_000_000),
            timedOut: true
        )
        let result = BrowserSnapshot.loadStateWait(itemID: SidebarItemID(rawValue: "si_a"), observation: observation)

        #expect(result.tool == "wait_for_load_state")
        #expect(result.provenance == .pageContent)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
        #expect(object["tab_id"] as? String == "si_a")
        #expect(object["requested_state"] as? String == "settled")
        #expect(object["observed_state"] as? String == "loading")
        #expect(object["url"] as? String == "https://x.example/")
        #expect(object["timed_out"] as? Bool == true)
        #expect(object["observed_at"] is String, "the observation is timestamped")
        // The answer is a field, not something the caller derives by comparing to its own argument.
        #expect(result.note?.contains("budget ran out") == true)
    }

    @Test("a settled observation reads as settled, with no timeout")
    func settledPayload() throws {
        let observation = LoadStateObservation(
            tabID: SidebarItemID(rawValue: "si_a"),
            requestedState: .settled,
            observedState: .settled,
            url: nil,
            title: "",
            observedAt: Date(),
            timedOut: false
        )
        let result = BrowserSnapshot.loadStateWait(itemID: SidebarItemID(rawValue: "si_a"), observation: observation)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any])
        #expect(object["observed_state"] as? String == "settled")
        #expect(object["timed_out"] as? Bool == false)
        #expect(object["url"] == nil, "a tab with no address reports none rather than an empty string")
    }

    @Test("the capability is read:sidebar — waiting on the current state is not acting")
    func capability() {
        #expect(
            PolicyEngine.capability(forTool: "wait_for_load_state") == .readSidebar,
            "it reports what a tab is doing, which is a read of the browser's model"
        )
    }

    @Test("wait_for_selector is read:page — it reads the page, not the model")
    func selectorCapability() {
        #expect(
            PolicyEngine.capability(forTool: "wait_for_selector") == .readPage,
            "the handle, role and box it returns are the page's own"
        )
    }
}
