import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// `run` — the multi-step executor (WS-J; DEC-13 for the shape, DEC-25 for the capability union,
/// DEC-26 for shipping the loop without `$ref`).
///
/// The tests are weighted the way the slice is: the **union test** is the security boundary — a
/// run must never let a session do, as a step, what it could not do as a call — and everything
/// else exists so that boundary has a well-formed envelope to judge. Validation is asserted with
/// the exact ``ToolArgumentError`` for the same reason the catalogue's other tests are: a refusal
/// a caller cannot act on is one that gets worked around.
@MainActor
@Suite("run — schema, validation, the capability union and the executor")
struct RunToolTests {

    // MARK: Fixtures

    private func makeState() -> (state: AgentSurfaceState, agentProfile: EngineProfileID) {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        let state = AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
        return (state, agentProfile)
    }

    /// A short name on purpose. The host's socket lives under this directory, and a `sockaddr_un`
    /// path is capped at 104 bytes — a full UUID makes the path long enough that the host silently
    /// falls back to the *shared* `$TMPDIR/crab-<uid>.sock`, where another test's host may already
    /// be listening. Short, unique and explicit beats shared.
    private func makeDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-run-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A host with no performers and no reporter, the `ReadOnlyObserverTests` shape: the model
    /// reads answer from state, everything that needs a seam fails in-band (a step failure, not a
    /// call failure), and no question can block on a person who is not there.
    private func makeHost(
        state: AgentSurfaceState, in directory: URL,
        pageReader: (any AgentPageReading)? = nil
    ) -> AgentSurfaceHost {
        AgentSurfaceHost(
            configuration: .init(supportDirectory: directory,
                                 socketPath: directory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { state },
            pageReader: pageReader
        )
    }

    /// The host refuses page reads on the main thread by design, so every call is made from a
    /// detached task — the same idiom the observer tests use.
    private func call(
        _ host: AgentSurfaceHost,
        _ tool: String,
        _ arguments: [String: String],
        sessionID: String = "as_run",
        readOnly: Bool = false
    ) async throws -> String {
        try await Task.detached {
            try host.call(tool, arguments: arguments, transport: .stdio,
                          sessionID: sessionID, readOnly: readOnly)
        }.value
    }

    /// A one-step `steps` envelope for `tool` with `arguments`.
    private func stepsJSON(tool: String, arguments: [String: String]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
        let encoded = try #require(String(data: data, encoding: .utf8))
        return #"[{"tool": "\#(tool)", "arguments": \#(encoded)}]"#
    }

    /// Decodes a `run` reply into its provenance label and its payload. The reply is a
    /// `ToolResult` as `MCPToolWire.text` renders it, and `data` inside is itself JSON text — the
    /// same nested shape every payload-carrying tool has.
    private func runPayload(_ reply: String) throws -> (provenance: String, payload: [String: Any]) {
        let outer = try #require(
            try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
        )
        let provenance = try #require(outer["provenance"] as? String)
        let data = try #require(outer["data"] as? String)
        let payload = try #require(
            try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
        )
        return (provenance, payload)
    }

    private func stepEntries(_ payload: [String: Any]) throws -> [[String: Any]] {
        try #require(payload["steps"] as? [[String: Any]])
    }

    /// A reader whose text read takes a fixed wall-clock while, so a run's *total* budget can be
    /// observed against real elapsed time without a real page.
    @MainActor
    private final class SlowPageReader: AgentPageReading {
        let delay: Duration
        init(delay: Duration) { self.delay = delay }

        func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText {
            try await Task.sleep(for: delay)
            return AgentPageText(text: "Observed page", isTruncated: false,
                                 title: "Page", url: "https://example.test")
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

    /// Records what the activity seam saw, so "one begin/end pair for the whole run" is a fact a
    /// test reads rather than an absence of failures.
    @MainActor
    private final class RecordingReporter: AgentActivityReporting {
        var begins: [AgentInFlightAction] = []
        var ends: [AgentActivityEntry] = []
        func agentDidOpenSession(_ session: AgentSessionInfo) {}
        func agentDidCloseSession(id: String) {}
        func agentDidBegin(_ action: AgentInFlightAction) { begins.append(action) }
        func agentDidEnd(_ entry: AgentActivityEntry) { ends.append(entry) }
        func agentDidReportStatus(_ status: AgentStatusUpdate) {}
        func agentRequests(_ request: AgentRequest) async -> AgentRequestReply { .denied }
        func agentDidLoadHistory(_ entries: [AgentActivityEntry]) {}
    }

    // MARK: Schema

    @Test("the schema requires steps and declares a bounded, defaulted total budget")
    func schema() throws {
        let descriptor = try #require(ToolCatalog.acting.first { $0.name == "run" })
        let root = try #require(
            try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8)) as? [String: Any]
        )
        #expect(root["required"] as? [String] == ["steps"])

        let properties = try #require(root["properties"] as? [String: Any])
        let steps = try #require(properties["steps"] as? [String: Any])
        #expect(steps["type"] as? String == "string", "a *string* holding JSON: the transport passes every argument as a scalar")

        let timeout = try #require(properties["timeout_ms"] as? [String: Any])
        #expect(timeout["type"] as? String == "integer")
        #expect(timeout["default"] as? Int == 60_000)
        #expect(timeout["minimum"] as? Int == 1)
        #expect(timeout["maximum"] as? Int == 120_000)

        let summary = try #require(properties["summary_only"] as? [String: Any])
        #expect(summary["type"] as? String == "boolean")
        #expect(summary["default"] as? Bool == false, "the default is the unchanged full envelope")

        #expect(descriptor.returnsPageContent, "the envelope embeds steps' results, and a step can be a page read")
    }

    // MARK: Validation — every refusal, with the error it must be

    @Test("an absent or blank steps value is missing, and the budget defaults")
    func missingSteps() throws {
        #expect(ToolCatalog.validate("run", arguments: [:]) == .failure(.missing("steps")))
        #expect(ToolCatalog.validate("run", arguments: ["steps": "   "]) == .failure(.missing("steps")))
        #expect(
            ToolCatalog.validate("run", arguments: ["steps": #"[{"tool":"list_tabs","arguments":{}}]"#])
                == .success([
                    "steps": #"[{"tool":"list_tabs","arguments":{}}]"#,
                    "timeout_ms": "60000",
                    "summary_only": "false",
                ]),
            "the steps are carried through verbatim and the budget is normalised in, so the host never sees an absent one"
        )
    }

    @Test("steps that are not a JSON array are refused without being interpreted")
    func notAnArray() {
        #expect(throws: ToolArgumentError.unknownValue("steps", "Expected a JSON array of steps.")) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": "not json"]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("steps", "Expected a JSON array of steps.")) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": #"{"tool":"list_tabs"}"#]).get()
        }
    }

    @Test("the byte cap is 32 768 and is checked before the parse")
    func byteCap() {
        #expect(throws: ToolArgumentError.outOfRange("steps", 32_769, 1...32_768)) {
            _ = try ToolCatalog.validate(
                "run", arguments: ["steps": String(repeating: "a", count: 32_769)]
            ).get()
        }
    }

    @Test("the step count is 1…50, both ends enforced")
    func stepCount() throws {
        #expect(throws: ToolArgumentError.outOfRange("steps", 0, 1...50)) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": "[]"]).get()
        }
        let one = #"{"tool":"list_tabs","arguments":{}}"#
        let fiftyOne = "[" + Array(repeating: one, count: 51).joined(separator: ",") + "]"
        #expect(throws: ToolArgumentError.outOfRange("steps", 51, 1...50)) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": fiftyOne]).get()
        }
        let fifty = "[" + Array(repeating: one, count: 50).joined(separator: ",") + "]"
        guard case .success(let normalised) = ToolCatalog.validate("run", arguments: ["steps": fifty]) else {
            _ = Issue.record("fifty steps is the advertised ceiling and must be accepted")
            return
        }
        #expect(normalised["timeout_ms"] == "60000")
    }

    @Test("a step must be an object with exactly the keys tool and arguments")
    func stepShape() {
        // A missing key, an extra key, and — the shape a later slice might be tempted to accept —
        // a `$ref`-shaped step: all refused, because a step the executor silently ignores half of
        // is a step the caller believes ran and did not.
        #expect(throws: ToolArgumentError.unknownValue("steps", "Step 0 is not an object.")) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": #"["list_tabs"]"#]).get()
        }
        for bad in [
            #"{"tool":"list_tabs"}"#,
            #"{"arguments":{}}"#,
            #"{"tool":"list_tabs","arguments":{},"note":"x"}"#,
            #"{"$ref":"0","arguments":{}}"#,
        ] {
            #expect(
                throws: ToolArgumentError.unknownValue(
                    "steps", #"Step 0 must have the keys "tool" and "arguments", and optionally "keep"."#
                )
            ) {
                _ = try ToolCatalog.validate("run", arguments: ["steps": "[\(bad)]"]).get()
            }
        }
        #expect(throws: ToolArgumentError.unknownValue("steps", #"Step 1 must have the keys "tool" and "arguments", and optionally "keep"."#)) {
            _ = try ToolCatalog.validate(
                "run",
                arguments: ["steps": #"[{"tool":"list_tabs","arguments":{}},{"tool":"list_tabs"}]"#]
            ).get()
        }
    }

    @Test("a step tool must be a string, a served tool, and never run itself")
    func stepTool() {
        #expect(throws: ToolArgumentError.unknownValue("steps", #"Step 0 has a "tool" that is not a string."#)) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": #"[{"tool":5,"arguments":{}}]"#]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("steps", "Step 0 names 'navigatee', which is not a tool.")) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": #"[{"tool":"navigatee","arguments":{}}]"#]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("steps", "Step 0 names 'run'; a run cannot nest another run.")) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": #"[{"tool":"run","arguments":{}}]"#]).get()
        }
    }

    @Test("a step's arguments must be an object of strings")
    func stepArgumentShape() {
        #expect(throws: ToolArgumentError.unknownValue("steps", #"Step 0 has "arguments" that are not an object."#)) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": #"[{"tool":"list_tabs","arguments":[]}]"#]).get()
        }
        #expect(
            throws: ToolArgumentError.unknownValue(
                "steps", "Step 0 has an argument 'tab_id' whose value is not a string."
            )
        ) {
            _ = try ToolCatalog.validate(
                "run", arguments: ["steps": #"[{"tool":"get_tab","arguments":{"tab_id":7}}]"#]
            ).get()
        }
        #expect(
            throws: ToolArgumentError.unknownValue(
                "steps", "Step 0 has an argument 'filter' whose value is not a string."
            )
        ) {
            _ = try ToolCatalog.validate(
                "run", arguments: ["steps": #"[{"tool":"list_tabs","arguments":{"filter":{"deep":true}}}]"#]
            ).get()
        }
    }

    @Test("a bad step argument is the step tool's own typed error, before any side effect")
    func stepArgumentsAreValidatedThroughTheStepTool() {
        // The error is the one the direct call would have produced, unchanged: a `tab_id` that is
        // not an id says so on `tab_id`, whether it arrived as an argument or inside an envelope.
        #expect(throws: ToolArgumentError.notAnID("tab_id", "sp_1")) {
            _ = try ToolCatalog.validate(
                "run", arguments: ["steps": #"[{"tool":"get_tab","arguments":{"tab_id":"sp_1"}}]"#]
            ).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("pinned", "maybe")) {
            _ = try ToolCatalog.validate(
                "run", arguments: ["steps": #"[{"tool":"list_tabs","arguments":{"pinned":"maybe"}}]"#]
            ).get()
        }
        // And the first failure is reported, not the last: of two bad steps, the caller is told
        // about the earlier one — the envelope is walked in order, exactly as a caller reads it.
        #expect(throws: ToolArgumentError.notAnID("tab_id", "sp_1")) {
            _ = try ToolCatalog.validate(
                "run",
                arguments: ["steps": #"[{"tool":"get_tab","arguments":{"tab_id":"sp_1"}},{"tool":"get_tab","arguments":{"tab_id":"sp_2"}}]"#]
            ).get()
        }
    }

    @Test("the total budget is bounded 1…120 000 and defaults to 60 000")
    func timeoutBounds() {
        // A valid envelope, so the failure names the budget and not the steps: schema order means
        // a steps problem is always reported first.
        let steps = #"[{"tool":"list_tabs","arguments":{}}]"#
        #expect(throws: ToolArgumentError.outOfRange("timeout_ms", 0, 1...120_000)) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": steps, "timeout_ms": "0"]).get()
        }
        #expect(throws: ToolArgumentError.outOfRange("timeout_ms", 120_001, 1...120_000)) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": steps, "timeout_ms": "120001"]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue("timeout_ms", "soon")) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": steps, "timeout_ms": "soon"]).get()
        }
    }

    // MARK: Execution — through the host

    @Test("a one-step run of a read tool succeeds and returns that step's data verbatim")
    func oneStepRunReturnsTheStepData() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = try stepsJSON(tool: "list_tabs", arguments: [:])

        let reply = try await call(host, "run", ["steps": steps])
        let (provenance, payload) = try runPayload(reply)

        #expect(payload["status"] as? String == "ok")
        #expect(payload["failed_step"] == nil)
        #expect(payload["elapsed_ms"] is Int)
        let entries = try stepEntries(payload)
        #expect(entries.count == 1)
        #expect(entries[0]["index"] as? Int == 0)
        #expect(entries[0]["tool"] as? String == "list_tabs")
        #expect(entries[0]["ok"] as? Bool == true)

        // The step's data is the direct call's data, byte for byte: a run is a carrier, not a
        // re-implementation, of the tools inside it.
        let direct = try await call(host, "list_tabs", [:])
        let directOuter = try #require(
            try JSONSerialization.jsonObject(with: Data(direct.utf8)) as? [String: Any]
        )
        #expect(entries[0]["data"] as? String == directOuter["data"] as? String)

        // And the envelope's single provenance label is the most untrusted one its steps carry:
        // a tabs payload is page content (titles and URLs), so the run says so.
        #expect(provenance == "pageContent")
    }

    @Test("a run of an app-state read stays app state")
    func provenanceIsTheMostUntrustedAcrossSteps() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let reply = try await call(host, "run", ["steps": try stepsJSON(tool: "capabilities", arguments: [:])])
        #expect(try runPayload(reply).provenance == "appState")
    }

    @Test("a failing step stops the run and is reported in-band with the completed steps")
    func failingStepStopsTheRun() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        // list_tabs succeeds; get_tab on an id that does not exist fails; list_windows must never
        // run, because it was composed against the second step's success.
        let steps = #"[{"tool":"list_tabs","arguments":{}},{"tool":"get_tab","arguments":{"tab_id":"si_missing"}},{"tool":"list_windows","arguments":{}}]"#

        let reply = try await call(host, "run", ["steps": steps])
        let (_, payload) = try runPayload(reply)

        #expect(payload["status"] as? String == "failed")
        #expect(payload["failed_step"] as? Int == 1)
        let entries = try stepEntries(payload)
        #expect(entries.count == 2, "the third step never ran and is absent, not reported as a failure")
        #expect(entries[0]["ok"] as? Bool == true)
        #expect(entries[0]["data"] != nil)
        #expect(entries[1]["ok"] as? Bool == false)
        #expect(entries[1]["data"] == nil)
        let error = try #require(entries[1]["error"] as? String)
        #expect(error.contains("No tab with id si_missing"), "the failure prose is the step tool's own error, verbatim")
    }

    @Test("a budget that runs out is an observation, reported with the completed steps")
    func timedOutStopsBetweenSteps() async throws {
        let (state, _) = makeState()
        // One step that always outlasts the 50 ms budget, then one that must never start: the
        // budget is checked between steps, and Task.sleep never returns early, so the first step
        // always completes and the second never begins.
        let host = makeHost(state: state, in: makeDirectory(), pageReader: SlowPageReader(delay: .milliseconds(80)))
        let steps = #"[{"tool":"get_page_text","arguments":{"tab_id":"si_1"}},{"tool":"get_page_text","arguments":{"tab_id":"si_1"}}]"#

        let reply = try await call(host, "run", ["steps": steps, "timeout_ms": "50"])
        let (_, payload) = try runPayload(reply)

        #expect(payload["status"] as? String == "timed_out")
        #expect(payload["failed_step"] == nil, "a budget is not a step's failure")
        let entries = try stepEntries(payload)
        #expect(entries.count == 1)
        #expect(entries[0]["ok"] as? Bool == true)
        #expect(entries[0]["data"] != nil, "the completed step's result is still reported")
    }

    @Test("a bad envelope is a thrown caller error, not an in-band step failure")
    func envelopeErrorsThrow() async {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        // Nested run, through the host: the same typed error the catalogue produces, arriving as
        // an MCP error rather than as a run envelope — envelope-time problems are pre-dispatch
        // caller errors and are audited as denials, exactly like every other tool's.
        await #expect(throws: ToolArgumentError.unknownValue("steps", "Step 0 names 'run'; a run cannot nest another run.")) {
            _ = try await call(host, "run", ["steps": #"[{"tool":"run","arguments":{}}]"#])
        }
    }

    // MARK: The capability union — the security boundary

    /// Happy-path arguments for every tool that may appear as a step, so the union test's
    /// envelopes pass validation and the decision turns on policy alone. A tool missing here
    /// fails the enumeration's own coverage assertion rather than being silently skipped.
    private let happyPathArguments: [String: [String: String]] = [
        // reads of the browser's model
        "list_windows": [:], "list_spaces": [:], "list_tabs": [:],
        "get_tab": ["tab_id": "si_1"], "get_active_context": [:], "list_profiles": [:],
        "search_history": [:], "list_downloads": [:],
        "wait_for_navigation": ["tab_id": "si_1"],
        "wait_for_load_state": ["tab_id": "si_1", "state": "settled"],
        "capabilities": [:],
        // page reads
        "get_page_text": ["tab_id": "si_1"], "get_console": ["tab_id": "si_1"],
        "screenshot": ["tab_id": "si_1"],
        "get_distilled_dom": ["tab_id": "si_1"], "get_dom_outline": ["tab_id": "si_1"],
        "get_element_handles": ["tab_id": "si_1"], "get_field": ["tab_id": "si_1", "selector": "#a"],
        "read_table": ["tab_id": "si_1"],
        // The literal page search. Its `output` is left at the default so the union test exercises the
        // inline form; the file form is a spill, and a step that wrote one into a union test's temp
        // directory would be testing `AgentOutSpill` again rather than the grant.
        "grep_page": ["tab_id": "si_1", "query": "needle"],
        "get_dialog": ["tab_id": "si_1"], "get_surfaces": ["tab_id": "si_1"],
        "list_frames": ["tab_id": "si_1"], "element_at_point": ["tab_id": "si_1", "x": "1", "y": "1"],
        "wait_for_selector": ["tab_id": "si_1", "selector": "#a"],
        "wait_for_content_quiet": ["tab_id": "si_1"],
        "wait_for_rows": ["tab_id": "si_1", "selector": "#a"],
        // page actions
        "click": ["tab_id": "si_1", "handle": "eh_1"],
        "type_text": ["tab_id": "si_1", "handle": "eh_1", "text": "x"],
        "fill_secret": ["tab_id": "si_1", "handle": "eh_1"],
        "fill": ["tab_id": "si_1", "handle": "eh_1", "text": "hi"],
        "set_field": ["tab_id": "si_1", "selector": "#a", "value": "v"],
        "check": ["tab_id": "si_1", "selector": "#a", "checked": "true"],
        "upload_file": ["tab_id": "si_1", "selector": "#file", "name": "gate.txt"],
        "press_key": ["tab_id": "si_1", "handle": "eh_1", "key": "Enter"],
        "select_option": ["tab_id": "si_1", "handle": "eh_1", "label": "One"],
        "scroll": ["tab_id": "si_1", "delta_y": "10"],
        "scroll_into_view": ["tab_id": "si_1", "handle": "eh_1"],
        "click_at": ["tab_id": "si_1", "x": "1", "y": "1"],
        "handle_dialog": ["tab_id": "si_1", "dialog_id": "dlg_1", "accept": "true"],
        "cancel_surface": ["tab_id": "si_1", "surface_id": "ns_1"],
        // tab verbs
        "open_tab": [:], "open_split": ["tab_id": "si_1"], "close_split": ["tab_id": "si_1"],
        "navigate": ["tab_id": "si_1", "url": "https://example.com/"],
        "close_tab": ["tab_id": "si_1"], "close_tabs": ["url_prefix": "https://example.com/"], "pin_tab": ["tab_id": "si_1", "pinned": "true"],
        "move_tab": ["tab_id": "si_1", "to": "pinned"], "reload": ["tab_id": "si_1"],
        "stop": ["tab_id": "si_1"], "go_back": ["tab_id": "si_1"], "go_forward": ["tab_id": "si_1"],
        "set_zoom": ["tab_id": "si_1", "level": "1"],
        "set_pane_width": ["tab_id": "si_1", "width": "1280"],
        "cycle_pane_width": ["tab_id": "si_1"],
        "restore_last_closed": [:],
        // the person-facing verbs
        "ask_user": ["question": "Proceed?"],
        "request_permission": ["capability": "read:page", "reason": "to read the page"],
        "report_activity": ["status": "Working"],
        "send_feedback": ["message": "The cursor jumps after a re-render", "area": "mcp"],
        // cooperation, work and page-session tools
        "get_cooperation": [:], "list_work": [:], "get_journal": [:],
        "submit_work": ["title": "Findings", "summary": "Three links checked."],
        "select_page_session": ["tab_id": "si_1"],
        "get_person_turns": [:],
        "answer_turn": ["turn_id": "pt_11111111-1111-1111-1111-111111111111", "answer": "Done"],
    ]

    /// **The union test (DEC-25, A2).** Every tool in the catalogue, wrapped as a single step of a
    /// `run`, is allowed or refused *strictly* as the session's grant says — enumerated over the
    /// whole catalogue, not a sample, because a sample is exactly how a step tool that bypasses
    /// the boundary would ship unnoticed.
    ///
    /// `run` itself is excluded from the enumeration: it cannot be a step (DEC-7 — nesting is
    /// refused structurally at validation, before any grant is consulted), and its refusal is
    /// asserted in `envelopeErrorsThrow` above.
    ///
    /// The expected outcome is **derived from the grant**, not hand-listed: the same grant shapes
    /// the host mints (`SessionGrant.observer` for a read-only connection, `SessionGrant.acting`
    /// otherwise), so a future tool mapped to a capability neither grant holds is automatically
    /// expected to be refused — the test cannot drift into blessing an escalation.
    ///
    /// "Allowed" here means the call does not throw: the step runs and its *outcome* (ok or
    /// in-band failure, e.g. "no such tab" in this performer-less fixture) is the step's own
    /// business. "Refused" means a `PolicyDenial` thrown before any step dispatched.
    @Test("every catalogue tool as a single step is allowed or refused strictly by the grant")
    func theWholeCatalogueAsStepsFollowsTheGrant() async throws {
        let (state, agentProfile) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let observer = SessionGrant.observer(profileID: agentProfile, transport: .stdio)
        let acting = SessionGrant.acting(profileID: agentProfile, transport: .stdio)

        let stepTools = ToolCatalog.all.map(\.name).filter { $0 != "run" }
        #expect(
            Set(stepTools) == Set(happyPathArguments.keys),
            "the happy-path table must cover every step tool, or the enumeration silently skips one"
        )
        #expect(stepTools.count == 68, "the whole catalogue, minus run itself, is enumerated")

        for name in stepTools {
            let arguments = try #require(happyPathArguments[name])
            let capability = try #require(
                PolicyEngine.capability(forTool: name), "\(name) declares no capability"
            )
            let steps = try stepsJSON(tool: name, arguments: arguments)

            // A read-only session: refused every mutating step, before anything dispatches.
            if observer.permits(capability) {
                _ = try await call(host, "run", ["steps": steps], sessionID: "as_union_read", readOnly: true)
            } else {
                await #expect(throws: PolicyDenial.self) {
                    _ = try await call(host, "run", ["steps": steps], sessionID: "as_union_read", readOnly: true)
                }
            }
            // An acting session: allowed exactly what its grant covers, and nothing more.
            if acting.permits(capability) {
                _ = try await call(host, "run", ["steps": steps], sessionID: "as_union_acting")
            } else {
                await #expect(throws: PolicyDenial.self) {
                    _ = try await call(host, "run", ["steps": steps], sessionID: "as_union_acting")
                }
            }
        }
    }

    /// The DEC-25 hole, closed and pinned: a run step's requirement is resolved from the step's
    /// own destination, so an acting session — which may `navigate` to any web page — cannot use
    /// a run to reach the local disk, which a direct `navigate` to `file:` already refuses.
    @Test("a run cannot escalate a file destination past an acting grant")
    func fileDestinationsResolveToTheStricterCapability() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())

        for tool in ["navigate", "open_tab"] {
            let arguments: [String: String]
            if tool == "navigate" {
                arguments = ["tab_id": "si_1", "url": "file:///etc/hosts"]
            } else {
                arguments = ["url": "file:///etc/hosts"]
            }
            let steps = try stepsJSON(tool: tool, arguments: arguments)
            do {
                _ = try await call(host, "run", ["steps": steps], sessionID: "as_union_file")
                Issue.record("\(tool) to a file: URL must be refused inside a run, not run")
            } catch let denial as PolicyDenial {
                #expect(String(describing: denial).contains("navigate:file"),
                        "the refusal names the capability that would allow it")
            }
        }
    }

    /// A read-only session is refused a run containing `navigate` **before anything dispatches** —
    /// the demo condition DEC-25 ships in this slice, stated as its own assertion so its failure
    /// reads as the boundary failing rather than as one line of a big enumeration.
    @Test("a read-only session is refused a run containing navigate")
    func readOnlyIsRefusedANavigatingRun() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = try stepsJSON(
            tool: "navigate", arguments: ["tab_id": "si_1", "url": "https://example.com/"]
        )
        do {
            _ = try await call(host, "run", ["steps": steps], sessionID: "as_readonly_nav", readOnly: true)
            Issue.record("a read-only session must not be able to run a navigate step")
        } catch let denial as PolicyDenial {
            #expect(String(describing: denial).contains("act:tabs(own)"),
                    "the refusal names the capability the step needs")
        }
    }

    /// A `tb_…` handle inside a step is canonicalised **before** the union reads the target profile —
    /// the run twin of `AgentConversationTests`' direct-call test. Without it, rule 3 cannot see
    /// through the handle, and handles are the *normal* addressing form: a step naming a personal
    /// tab by its live alias would pass the union and be caught one layer later as a controller
    /// *failure* instead of the denial it is. This is the case where the union check's own comment —
    /// "the same profile-resolution a direct call gets" — is either true or a lie.
    @Test("a run step addressed by a tb_ handle for a personal tab is denied before any step runs")
    func runStepLiveHandleCannotReachAnotherProfile() async throws {
        var (state, _) = makeState()
        let personalTab = SidebarItem(
            id: SidebarItemID(rawValue: "si_private"),
            content: .tab(TabContent(url: nil, engineTabID: EngineTabID(rawValue: "tb_private")))
        )
        // Space 0 is the person's; `makeState` appends the agent's space.
        state.workspace.windows[0].spaces[0].append(personalTab, to: .unpinned)
        let host = makeHost(state: state, in: makeDirectory())
        let steps = try stepsJSON(tool: "set_zoom", arguments: ["tab_id": "tb_private", "level": "1"])

        do {
            _ = try await call(host, "run", ["steps": steps], sessionID: "as_union_alias")
            Issue.record("a personal tab addressed by its live handle must be denied inside the union, not run")
        } catch let denial as PolicyDenial {
            #expect(String(describing: denial).contains("targets profile"),
                    "the refusal is the profile rule, not a generic denial")
        }
    }

    // MARK: One call, one record

    /// The reason steps re-enter `dispatch` and never `call`: N steps must not become N audit
    /// rows and N activity pairs for one call. Asserted against a three-step run whose middle
    /// step fails, so both the success and the in-band failure paths are covered by the *same*
    /// single row and single begin/end pair.
    @Test("a multi-step run is one audit row and one activity pair")
    func oneRowAndOneActivityPair() async throws {
        let (state, _) = makeState()
        let directory = makeDirectory()
        let host = makeHost(state: state, in: directory)
        let reporter = RecordingReporter()
        host.activityReporter = reporter

        let steps = #"[{"tool":"list_tabs","arguments":{}},{"tool":"get_tab","arguments":{"tab_id":"si_missing"}},{"tool":"list_windows","arguments":{}}]"#
        _ = try await call(host, "run", ["steps": steps], sessionID: "as_one_row")

        let entries = AuditLog.load(from: directory.appendingPathComponent("audit.jsonl")).entries
        #expect(entries.count == 1, "one audit row for the whole run, steps included; per-step rows are a later slice")
        #expect(entries.first?.tool == "run")
        #expect(entries.first?.outcome == .allowed, "the call itself ran; a step's in-band failure is not the run's outcome")

        #expect(reporter.begins.count == 1)
        #expect(reporter.begins.first?.tool == "run")
        #expect(reporter.ends.count == 1)
        #expect(reporter.ends.first?.tool == "run")
    }

    /// FND-2's envelope discipline, applied to `run`: the run's own result carries the `call_id`
    /// (a fifty-step run is still one call, and the id that says so is stamped in `call`, after
    /// `perform`), but **no** `change` and **no** `outcome` — `run` is not on the whitelist, and a
    /// run-level diff would be a lie about which step moved what. Steps' own results ride inside
    /// `data`, where each step's tool decides what to report.
    @Test("run's result carries call_id and no change or outcome of its own")
    func runCarriesCallIDAndNoChangeEnvelope() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = try stepsJSON(tool: "list_tabs", arguments: [:])

        let reply = try await call(host, "run", ["steps": steps])
        let outer = try #require(
            try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
        )

        let callID = try #require(outer["call_id"] as? String)
        #expect(!callID.isEmpty, "the run carries the same identity its activity row reported")
        #expect(UUID(uuidString: callID) != nil, "it is the activity UUID, not a tool-level token")

        #expect(outer["change"] == nil, "run is not on the change whitelist; a run-level diff would misattribute every step's effect")
        #expect(outer["outcome"] == nil, "delivered/changed/verified are per-action facts; a run that only carried reads has none")
    }

    // MARK: Keeping intermediates out of the caller's context (#19)

    /// The whole point: every step's outcome is still reported, and no payload is.
    @Test("summary_only reports every step's outcome and omits every payload")
    func summaryOnlyOmitsPayloads() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = #"[{"tool":"list_tabs","arguments":{}},{"tool":"capabilities","arguments":{}}]"#

        let reply = try await call(host, "run", ["steps": steps, "summary_only": "true"])
        let (provenance, payload) = try runPayload(reply)

        #expect(payload["status"] as? String == "ok")
        let entries = try stepEntries(payload)
        #expect(entries.count == 2)
        for entry in entries {
            #expect(entry["ok"] as? Bool == true)
            #expect(entry["data"] == nil, "summary_only omits the payload, not an empty one")
            #expect((entry["note"] as? String)?.isEmpty == false, "the short note is the step's own")
        }
        #expect(provenance == "pageContent", "a withheld tabs payload is still page content")
    }

    /// Withholding is presentation, never outcome: a failure is still a failure with its error.
    @Test("summary_only cannot turn a failed step into a successful one or change the run status")
    func summaryOnlyDoesNotChangeFailure() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = #"[{"tool":"list_tabs","arguments":{}},{"tool":"get_tab","arguments":{"tab_id":"si_missing"}},{"tool":"list_windows","arguments":{}}]"#

        let reply = try await call(host, "run", ["steps": steps, "summary_only": "true"])
        let (_, payload) = try runPayload(reply)

        #expect(payload["status"] as? String == "failed")
        #expect(payload["failed_step"] as? Int == 1)
        let entries = try stepEntries(payload)
        #expect(entries.count == 2, "the third step never ran")
        #expect(entries[0]["ok"] as? Bool == true)
        #expect(entries[0]["data"] == nil)
        #expect(entries[1]["ok"] as? Bool == false)
        #expect(entries[1]["data"] == nil)
        #expect((entries[1]["error"] as? String)?.contains("No tab with id si_missing") == true)
    }

    /// A per-step projection keeps the named top-level fields and drops the rest.
    @Test("a step's keep returns only the requested fields")
    func keepProjectsTheStepPayload() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = #"[{"tool":"list_tabs","arguments":{},"keep":["count"]}]"#

        let reply = try await call(host, "run", ["steps": steps])
        let (_, payload) = try runPayload(reply)
        let entry = try #require(try stepEntries(payload).first)
        #expect(entry["ok"] as? Bool == true)
        let data = try #require(entry["data"] as? String)
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
        )
        #expect(Set(object.keys) == ["count"], "only the named field survived: \(object)")
    }

    /// `summary_only` wins over a step's `keep`: the payload is omitted entirely, not projected.
    @Test("summary_only wins over a step's keep")
    func summaryOnlyWinsOverKeep() async throws {
        let (state, _) = makeState()
        let host = makeHost(state: state, in: makeDirectory())
        let steps = #"[{"tool":"list_tabs","arguments":{},"keep":["count"]}]"#

        let reply = try await call(host, "run", ["steps": steps, "summary_only": "true"])
        let (_, payload) = try runPayload(reply)
        let entry = try #require(try stepEntries(payload).first)
        #expect(entry["data"] == nil)
    }

    /// The provenance promise survives withholding. A page read that is summarised is still page
    /// content; withholding must never launder it into app state.
    @Test("a withheld page-derived value cannot become app-state provenance")
    func withheldPageContentStaysPageContent() async throws {
        let (state, _) = makeState()
        let host = makeHost(
            state: state, in: makeDirectory(),
            pageReader: SlowPageReader(delay: .zero)
        )
        let steps = try stepsJSON(tool: "get_page_text", arguments: ["tab_id": "si_1"])

        let reply = try await call(host, "run", ["steps": steps, "summary_only": "true"])
        let (provenance, payload) = try runPayload(reply)

        #expect(payload["status"] as? String == "ok")
        #expect(try stepEntries(payload).first?["data"] == nil)
        #expect(provenance == "pageContent",
                "the envelope's label is the step's actual provenance, not what survived the projection")
    }

    /// A projection names top-level fields; a payload that is not an object has none, so it projects
    /// to `{}` rather than silently returning the whole thing.
    @Test("projecting a non-object payload yields an empty object")
    func projectionOfNonObjectIsEmpty() {
        #expect(ToolCatalog.projectedRunData("[]", keeping: ["count"]) == "{}")
        #expect(ToolCatalog.projectedRunData("not json", keeping: ["count"]) == "{}")
        #expect(ToolCatalog.projectedRunData(#"{"a":1,"b":2}"#, keeping: ["b"]) == #"{"b":2}"#)
    }

    @Test("keep is validated as a bounded, non-empty list of field names")
    func keepValidation() {
        let step: (String) -> String = { #"[{"tool":"list_tabs","arguments":{},\#( $0 )}]"# }
        #expect(throws: ToolArgumentError.unknownValue(
            "steps", #"Step 0 has a "keep" that is not a non-empty array of strings."#
        )) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": step(#""keep":[]"#)]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue(
            "steps", #"Step 0 has a "keep" that is not a non-empty array of strings."#
        )) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": step(#""keep":"count""#)]).get()
        }
        #expect(throws: ToolArgumentError.unknownValue(
            "steps", #"Step 0 has a "keep" that is not a non-empty array of strings."#
        )) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": step(#""keep":[7]"#)]).get()
        }
        #expect(throws: ToolArgumentError.outOfRange("steps", 33, 1...32)) {
            let names = Array(repeating: #""a""#, count: 33).joined(separator: ",")
            _ = try ToolCatalog.validate(
                "run", arguments: ["steps": step(#""keep":[\#(names)]"#)]
            ).get()
        }
        #expect(throws: ToolArgumentError.unknownValue(
            "steps", #"Step 0 has a "keep" field that is empty or over 256 bytes."#
        )) {
            _ = try ToolCatalog.validate("run", arguments: ["steps": step(#""keep":[""]"#)]).get()
        }
    }

}
