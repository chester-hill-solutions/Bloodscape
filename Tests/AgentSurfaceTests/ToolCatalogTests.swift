import XCTest

@testable import AgentSurface

/// The tool catalogue is the contract an agent reads before it does anything, and the schema is the
/// only thing telling it what a call may contain. Both fail *quietly* when wrong — a missing required
/// argument becomes "no such tab", a `pinned` near-miss becomes an inverted filter — so these tests
/// concentrate on the invariants that a caller cannot see: that `tools/list` is stable, that every
/// schema is a real JSON Schema, and that every rejection is a typed `ToolArgumentError` rather than
/// a silent default.
final class ToolCatalogTests: XCTestCase {

    /// Declared in the contract (`M4 pipeline plan` → "Required tools and their schemas"). Kept as
    /// a literal here so a stray addition or rename in the catalogue fails loudly instead of
    /// silently widening what an agent may call.
    private let expectedNames = [
        "list_windows", "list_spaces", "list_tabs", "get_tab", "get_active_context",
        "list_profiles", "search_history", "list_downloads", "wait_for_navigation",
        "wait_for_load_state", "capabilities", "get_journal",
    ]

    /// The arguments each tool is documented to accept, used to prove the happy path validates and
    /// to cross-check that the schema and the validator declare the same fields.
    private let happyPath: [String: [String: String]] = [
        "list_windows": [:],
        "list_spaces": ["window_id": "ws_1"],
        "list_tabs": ["space_id": "sp_1", "pinned": "true", "profile_id": "pf_1"],
        "get_tab": ["tab_id": "tb_1"],
        "get_active_context": [:],
        "list_profiles": [:],
        "search_history": ["query": "swift", "limit": "10"],
        "list_downloads": ["limit": "10"],
        "wait_for_navigation": ["tab_id": "tb_1", "timeout_ms": "5000"],
        "wait_for_load_state": ["tab_id": "tb_1", "state": "settled", "timeout_ms": "5000"],
        "capabilities": [:],
        "get_journal": [:],
    ]

    /// Everything beyond `readOnly`, in `tools/list` order. A literal for the same reason as
    /// `expectedNames`: a stray addition, rename or reorder must fail loudly rather than quietly
    /// change what an agent may call.
    ///
    /// **Thirty-three, and eight of them are page tools.** `get_page_text` was written alongside the acting verbs
    /// and held back while it could only fail — its engine read is asynchronous and the call path is not.
    /// It leads the list now, for two reasons: reading before acting is the order a caller should work
    /// in, and its capability is `read:page` rather than `act:*`. `screenshot` is next because it is the
    /// same reach as the text read — the page's own rendering, returned rather than described — and it
    /// exists for surfaces where text and structure are not enough. `get_distilled_dom` follows it as the
    /// second read (the page's structure) and `get_element_handles` as the third (the page's addressable
    /// elements), all on the same console channel and the same `read:page` authority. `read_table` reads
    /// a table's rows by structure rather than by selector, and `grep_page` searches the rendered text
    /// literally and page-side, so a large page is searched without being returned. `wait_for_selector`
    /// is the fourth: the same reach, asked repeatedly until the element appears. Then `click` and
    /// `type_text` put those handles to use under `act:page`. The last three are the conversation verbs
    /// (§8): `ask_user`, `request_permission` and `report_activity`, all under `ask:user`. `run` closes
    /// the list: the multi-step executor, mapped to `read:sidebar` because it grants no authority its
    /// steps do not each carry. That is why
    /// `testNoToolThatActsReturnsPageContent` states its rule in terms of **capability** rather than in
    /// terms of which array a tool happens to sit in.
    private let actingNames = [
        "get_page_text", "get_console", "screenshot", "get_distilled_dom", "get_dom_outline", "get_element_handles",
        "read_table",
        "grep_page",
        "get_dialog", "get_surfaces", "get_field",
        "list_frames",
        "element_at_point",
        "wait_for_selector", "wait_for_content_quiet", "wait_for_rows",
        "click", "type_text", "open_tab", "open_split", "close_split", "navigate", "close_tab", "close_tabs", "pin_tab", "move_tab",
        "reload", "stop", "go_back", "go_forward", "set_zoom", "set_pane_width", "cycle_pane_width",
        "restore_last_closed",
        "ask_user", "request_permission", "report_activity",
        "run",
    ]

    /// The arguments each acting verb is documented to accept. Used to prove the happy path validates
    /// and to cross-check that the validator only normalises keys the schema declares.
    private let actingHappyPath: [String: [String: String]] = [
        "get_page_text": ["tab_id": "si_1", "limit": "1024"],
        "get_console": ["tab_id": "si_1", "limit": "50", "level": "all"],
        "screenshot": ["tab_id": "si_1", "max_pixel_size": "1200"],
        "get_distilled_dom": ["tab_id": "si_1", "max_nodes": "100"],
        "get_dom_outline": ["tab_id": "si_1", "max_nodes": "100"],
        "get_element_handles": ["tab_id": "si_1", "max_handles": "100"],
        "read_table": ["tab_id": "si_1", "limit": "100"],
        "grep_page": ["tab_id": "si_1", "query": "brown", "max_matches": "20", "output": "inline"],
        "get_dialog": ["tab_id": "si_1"],
        "get_surfaces": ["tab_id": "si_1"],
        "get_field": ["tab_id": "si_1", "selector": "textarea[name='model']", "max_bytes": "65536"],
        "list_frames": ["tab_id": "si_1", "max_frames": "32"],
        "element_at_point": ["tab_id": "si_1", "x": "100", "y": "100"],
        "wait_for_selector": ["tab_id": "si_1", "selector": "#go", "timeout_ms": "5000"],
        "wait_for_content_quiet": ["tab_id": "si_1", "quiet_ms": "300", "timeout_ms": "5000"],
        "wait_for_rows": ["tab_id": "si_1", "selector": "#grid", "min_rows": "10", "timeout_ms": "5000"],
        "click": ["tab_id": "si_1", "handle": "eh_1", "click_count": "1"],
        "type_text": ["tab_id": "si_1", "handle": "eh_1", "text": "hello"],
        "open_tab": ["url": "https://example.com", "space_id": "sp_1"],
        "open_split": ["tab_id": "si_1", "url": "https://example.com"],
        "close_split": ["tab_id": "si_1"],
        "navigate": ["tab_id": "si_1", "url": "https://example.com"],
        "close_tab": ["tab_id": "si_1"],
        "close_tabs": ["url_prefix": "https://example.com", "limit": "10"],
        "pin_tab": ["tab_id": "si_1", "pinned": "true"],
        "move_tab": ["tab_id": "si_1", "to": "pinned"],
        "reload": ["tab_id": "si_1", "ignore_cache": "true"],
        "stop": ["tab_id": "si_1"],
        "go_back": ["tab_id": "si_1"],
        "go_forward": ["tab_id": "si_1"],
        "set_zoom": ["tab_id": "si_1", "level": "1"],
        "set_pane_width": ["tab_id": "si_1", "width": "1280"],
        "cycle_pane_width": ["tab_id": "si_1"],
        "restore_last_closed": [:],
        // `options` is a **string holding a JSON array**, not a JSON array: the transport passes every
        // argument as a scalar (`MCPServer`), so the tool's wire shape has to be a string and the
        // catalogue parses it once at the boundary. See `ToolCatalog.optionList`.
        "ask_user": ["question": "Which tab?", "options": #"["Yes","No"]"#],
        "request_permission": ["capability": "navigate:file", "reason": "to read a local file"],
        "report_activity": ["status": "Reading the page"],
        // `steps` is a string holding JSON for the same scalar-transport reason, and one step is
        // the happy path that proves the envelope parses and normalises at all.
        "run": ["steps": #"[{"tool":"list_tabs","arguments":{}}]"#],
    ]

    private func actingDescriptor(_ name: String) throws -> ToolDescriptor {
        try XCTUnwrap(
            ToolCatalog.acting.first { $0.name == name },
            "\(name) is missing from the acting catalogue"
        )
    }

    private func schemaObject(_ descriptor: ToolDescriptor) throws -> [String: Any] {
        let data = try XCTUnwrap(descriptor.inputSchema.data(using: .utf8))
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any],
            "\(descriptor.name) inputSchema must parse as a JSON object"
        )
    }

    private func schemaProperties(_ descriptor: ToolDescriptor) throws -> [String: Any] {
        try XCTUnwrap(schemaObject(descriptor)["properties"] as? [String: Any])
    }

    // MARK: Catalogue shape

    func testCatalogueIsExactlyTheReadOnlyTools() {
        XCTAssertEqual(
            Set(ToolCatalog.readOnly.map(\.name)), Set(expectedNames),
            "an extra or renamed tool changes what an agent may call; the read-only set is fixed, so every addition is a deliberate contract change"
        )
        XCTAssertEqual(
            ToolCatalog.readOnly.count, expectedNames.count,
            "a duplicate descriptor would make one tool silently shadow another in tools/list"
        )
    }

    func testToolsListOrderIsStableAndMatchesTheContract() {
        XCTAssertEqual(
            ToolCatalog.readOnly.map(\.name), expectedNames,
            "tools/list order is part of the contract and must not depend on hashing or a Set"
        )
        XCTAssertEqual(
            ToolCatalog.readOnly.map(\.name), ToolCatalog.readOnly.map(\.name),
            "two listings of the same catalogue must be byte-identical or a client's diff is noise"
        )
    }

    func testToolNamesAreUniqueLowercaseSnakeCase() {
        for name in ToolCatalog.readOnly.map(\.name) {
            XCTAssertEqual(name, name.lowercased(), "\(name) must be lowercase — it is a wire identifier, not a label")
            XCTAssertFalse(
                name.contains("-") || name.contains(" "),
                "\(name) must be snake_case so every MCP client parses it the same way"
            )
        }
    }

    func testEveryDescriptorCarriesATitleAndASummary() {
        for descriptor in ToolCatalog.readOnly {
            XCTAssertFalse(descriptor.title.isEmpty, "\(descriptor.name) has no title")
            XCTAssertFalse(descriptor.summary.isEmpty, "\(descriptor.name) has no summary, so an agent cannot choose it")
            XCTAssertFalse(
                descriptor.summary.contains("\n"),
                "\(descriptor.name)'s summary must be one sentence — a multi-line summary reads as prose in tools/list"
            )
        }
    }

    // MARK: Schemas

    func testEveryInputSchemaIsAValidJSONSchemaObject() throws {
        for descriptor in ToolCatalog.readOnly {
            let root = try schemaObject(descriptor)
            XCTAssertEqual(
                root["type"] as? String, "object",
                "\(descriptor.name) must declare type:object, because every tool takes named arguments"
            )
            XCTAssertNotNil(root["properties"] as? [String: Any], "\(descriptor.name) has no properties object")
            let required = try XCTUnwrap(root["required"] as? [String], "\(descriptor.name) has no required array")
            let properties = try schemaProperties(descriptor)
            for key in required {
                XCTAssertNotNil(
                    properties[key],
                    "\(descriptor.name) marks '\(key)' required but never declares it, so the schema contradicts itself"
                )
            }
        }
    }

    func testGetTabSchemaRequiresTabID() throws {
        let descriptor = try XCTUnwrap(ToolCatalog.readOnly.first { $0.name == "get_tab" })
        let required = try XCTUnwrap(schemaObject(descriptor)["required"] as? [String])
        XCTAssertEqual(
            required, ["tab_id"],
            "get_tab is one of the tools with a required argument; dropping it from the schema invites a call that can only fail"
        )
    }

    func testEveryToolValidatesItsHappyPathAndEveryArgumentIsDeclaredInItsSchema() throws {
        XCTAssertEqual(
            Set(happyPath.keys), Set(ToolCatalog.readOnly.map(\.name)),
            "the happy-path table must cover every tool, or a new tool can go untested"
        )
        for descriptor in ToolCatalog.readOnly {
            let arguments = try XCTUnwrap(happyPath[descriptor.name])
            guard case .success(let normalised) = ToolCatalog.validate(descriptor.name, arguments: arguments) else {
                return XCTFail("\(descriptor.name) must accept its documented happy path: \(arguments)")
            }
            let properties = try schemaProperties(descriptor)
            for key in normalised.keys {
                XCTAssertNotNil(
                    properties[key],
                    "\(descriptor.name) normalised '\(key)', which its schema never declares — the validator and the schema have drifted"
                )
            }
        }
    }

    func testDeclaredLimitDefaultMatchesTheNormalisedDefault() throws {
        for name in ["search_history", "list_downloads"] {
            let descriptor = try XCTUnwrap(ToolCatalog.readOnly.first { $0.name == name })
            let limit = try XCTUnwrap(schemaProperties(descriptor)["limit"] as? [String: Any])
            XCTAssertEqual(
                limit["default"] as? Int, 50,
                "\(name) advertises a default the validator does not apply, so tools/list would lie about what happens with no limit"
            )
            guard case .success(let normalised) = ToolCatalog.validate(name, arguments: [:]) else {
                return XCTFail("\(name) must validate with no arguments at all")
            }
            XCTAssertEqual(normalised["limit"], "50", "\(name) must fill in its default limit even when absent")
        }
    }

    func testDeclaredLimitBoundsMatchTheValidatorRange() throws {
        for name in ["search_history", "list_downloads"] {
            let descriptor = try XCTUnwrap(ToolCatalog.readOnly.first { $0.name == name })
            let limit = try XCTUnwrap(schemaProperties(descriptor)["limit"] as? [String: Any])
            XCTAssertEqual(limit["type"] as? String, "integer", "\(name)'s limit is a count, not a string")
            XCTAssertEqual(limit["minimum"] as? Int, 1, "\(name)'s advertised minimum must match the validator's lower bound")
            XCTAssertEqual(limit["maximum"] as? Int, 200, "\(name)'s advertised maximum must match the validator's upper bound")
        }
    }

    // MARK: Provenance (D3)

    /// The point of the whole envelope. A tool that can hand an agent a page-authored title or URL
    /// must say so on the descriptor, because that is the one warning a caller gets *before* it ever
    /// parses a payload.
    func testReturnsPageContentIsSetExactlyForToolsThatCanCarryPageAuthoredValues() {
        let flagged = Set(ToolCatalog.readOnly.filter(\.returnsPageContent).map(\.name))
        XCTAssertEqual(
            flagged,
            Set(["list_windows", "list_tabs", "get_tab", "get_active_context", "search_history", "list_downloads", "wait_for_navigation", "wait_for_load_state", "get_journal"]),
            "page-content tools are exactly those whose payloads can contain a page-written title or URL"
        )
        // `search_history` and `list_downloads` are included deliberately: storage does not launder
        // provenance. A history row is a title the page wrote; a download row is a source URL the
        // page chose plus a `Content-Disposition` filename, which `DownloadDestination` sanitises
        // precisely because it is attacker-controlled.
        XCTAssertFalse(
            flagged.contains("list_profiles") || flagged.contains("capabilities"),
            "profiles and capabilities are pure app state; flagging them would train a caller to ignore the warning"
        )
        XCTAssertFalse(
            flagged.contains("list_spaces"),
            "a space payload is identity, name, order and counts — it carries no page-authored value"
        )
    }

    /// The element read is page content and says so on its own descriptor: the field a caller reads
    /// *before* it ever parses a payload. It is the same warning the other two page reads carry, and a
    /// caller that saw `false` here would treat page-authored element text as ours.
    func testGetElementHandlesReturnsPageContent() throws {
        let descriptor = try actingDescriptor("get_element_handles")
        XCTAssertTrue(
            descriptor.returnsPageContent,
            "an element's text, role and position are the page's, so the descriptor must warn before the payload is parsed"
        )
    }

    // MARK: Parameterless tools

    func testParameterlessToolsAreThoseThatDeclareNoArguments() throws {
        XCTAssertEqual(
            ToolCatalog.parameterless.map(\.name),
            ["list_windows", "get_active_context", "list_profiles", "capabilities",
             "restore_last_closed", "get_cooperation"],
            "parameterless is what capabilities reports and what a test can invoke with [:]"
        )
        for descriptor in ToolCatalog.parameterless {
            XCTAssertTrue(
                try schemaProperties(descriptor).isEmpty,
                "\(descriptor.name) is listed as parameterless but its schema declares arguments"
            )
        }
    }

    // MARK: The acting verbs (M5b)

    func testTheCatalogueBeyondReadOnlyIsExactlyTheseVerbsInContractOrder() {
        XCTAssertEqual(
            Set(ToolCatalog.acting.map(\.name)), Set(actingNames),
            "an extra or renamed verb changes what an agent may do; this pass ships exactly these verbs"
        )
        XCTAssertEqual(
            ToolCatalog.acting.map(\.name), actingNames,
            "tools/list order is part of the contract and must not depend on hashing"
        )
        XCTAssertEqual(
            ToolCatalog.acting.count, actingNames.count,
            "a duplicate descriptor would make one verb silently shadow another"
        )
    }

    /// `type_text` **is served now**, and this pins the two facts that must not drift: the descriptor stays
    /// declared *and* the name is out of the withheld set. What moved it was a **measurement, named**: on a
    /// scratch instance the fixture's own instrumentation reported `value=hello` with the full trusted
    /// keystroke sequence (`keydown → keypress → beforeinput → input → keyup`) landing on its `text-field`,
    /// through the window's own delivery of an `NSEvent` — the path a real keystroke takes. That is the
    /// demonstration `ToolCatalog.unimplemented`'s maintenance rule requires, so the set is empty. The loop
    /// below is the set's guard for the day a verb has to go back in.
    func testTypeTextIsServedAndTheWithheldSetIsEmpty() {
        XCTAssertTrue(
            ToolCatalog.acting.contains { $0.name == "type_text" },
            "the descriptor stays declared; the verb is a capability, not a spike to delete once it works"
        )
        XCTAssertTrue(
            ToolCatalog.all.contains { $0.name == "type_text" },
            "and it is served, because typing was measured reaching a page"
        )
        XCTAssertTrue(
            ToolCatalog.unimplemented.isEmpty,
            "nothing is withheld: a measured-working verb is not left in this set 'to be safe'"
        )
        for name in ToolCatalog.unimplemented {
            XCTAssertTrue(
                (ToolCatalog.readOnly + ToolCatalog.acting + ToolCatalog.cooperation + ToolCatalog.pageActions + ToolCatalog.personTurns + ToolCatalog.feedback).contains { $0.name == name },
                "\(name) is in `unimplemented` but is not a declared tool — a typo would silently serve nothing"
            )
        }
    }

    /// The split is the point of W4: `readOnly` must keep meaning "nothing here changes the browser"
    /// even though the same server now serves mutating verbs.
    func testAllIsReadOnlyThenActingAndReadOnlyStaysReadOnly() {
        XCTAssertEqual(
            ToolCatalog.all.map(\.name),
            (ToolCatalog.readOnly + ToolCatalog.acting + ToolCatalog.cooperation + ToolCatalog.pageActions + ToolCatalog.personTurns + ToolCatalog.feedback)
                .map(\.name)
                .filter { !ToolCatalog.unimplemented.contains($0) },
            "all is the concatenation the server serves, in read-only-then-acting order, minus what is declared but not served"
        )
        XCTAssertEqual(
            ToolCatalog.all.count,
            ToolCatalog.readOnly.count + ToolCatalog.acting.count + ToolCatalog.cooperation.count + ToolCatalog.pageActions.count + ToolCatalog.personTurns.count + ToolCatalog.feedback.count - ToolCatalog.unimplemented.count,
            "a duplicated name would appear twice in tools/list"
        )
        XCTAssertEqual(
            Set(ToolCatalog.all.map(\.name)).count, ToolCatalog.all.count,
            "every served tool name must be unique"
        )
        XCTAssertTrue(
            Set(ToolCatalog.readOnly.map(\.name)).isDisjoint(with: Set(actingNames)),
            "a mutating verb folded into readOnly would make that name a lie and widen a read-only grant"
        )
    }

    /// The pane structure SP7 exposes rides in payloads that already exist; it adds **no tool**, and
    /// this pins that. Nothing is withheld (`type_text`'s measurement is named on
    /// `testTypeTextIsServedAndTheWithheldSetIsEmpty`), so served == declared and the count is a
    /// number a change to the surface must move deliberately rather than by accident.
    func testExposingThePaneStructureAddedNoTool() {
        XCTAssertEqual(
            ToolCatalog.readOnly.count + ToolCatalog.acting.count, 50,
            "50 core tools are declared (12 read-only + 38 acting, including the run executor, read_table, grep_page, the console read, close_tabs and the postback waits)"
        )
        XCTAssertEqual(
            ToolCatalog.all.count, 69,
            "69 tools are served; the run executor, read_table, grep_page, get_console, upload_file, cycle_pane_width, scroll_into_view, check, close_tabs and the postback waits are deliberate additions — one envelope over the existing catalogue, granting no authority its steps do not each carry, one row-aware page read under read:page, and one literal page search that runs page-side"
        )
        XCTAssertTrue(ToolCatalog.unimplemented.isEmpty, "no tool is withheld any more")
        XCTAssertTrue(ToolCatalog.all.contains { $0.name == "type_text" }, "type_text is served, and must stay so")
    }

    func testEveryActingToolNameIsLowercaseSnakeCase() {
        for name in ToolCatalog.acting.map(\.name) {
            XCTAssertEqual(name, name.lowercased(), "\(name) must be lowercase — it is a wire identifier")
            XCTAssertFalse(name.contains("-") || name.contains(" "), "\(name) must be snake_case")
        }
    }

    func testEveryActingDescriptorCarriesATitleAndASingleLineSummary() {
        for descriptor in ToolCatalog.acting {
            XCTAssertFalse(descriptor.title.isEmpty, "\(descriptor.name) has no title")
            XCTAssertFalse(descriptor.summary.isEmpty, "\(descriptor.name) has no summary, so an agent cannot choose it")
            XCTAssertFalse(
                descriptor.summary.contains("\n"),
                "\(descriptor.name)'s summary must be one sentence — tools/list reads it as prose"
            )
        }
    }

    func testEveryActingInputSchemaIsAValidJSONSchemaObject() throws {
        for descriptor in ToolCatalog.acting {
            let root = try schemaObject(descriptor)
            XCTAssertEqual(root["type"] as? String, "object", "\(descriptor.name) must declare type:object")
            let properties = try schemaProperties(descriptor)
            let required = try XCTUnwrap(root["required"] as? [String], "\(descriptor.name) has no required array")
            for key in required {
                XCTAssertNotNil(
                    properties[key],
                    "\(descriptor.name) marks '\(key)' required but never declares it, so the schema contradicts itself"
                )
            }
        }
    }

    /// The frozen contract's argument table, encoded so a drift is a test failure rather than a
    /// schema/validator disagreement discovered by a caller.
    func testActingRequiredArgumentsMatchTheContract() throws {
        let expected: [String: [String]] = [
            "open_tab": [],
            "open_split": ["tab_id"],
            "close_split": ["tab_id"],
            "navigate": ["tab_id", "url"],
            "close_tab": ["tab_id"],
            "close_tabs": [],
            "pin_tab": ["tab_id", "pinned"],
            "move_tab": ["tab_id", "to"],
            "reload": ["tab_id"],
            "stop": ["tab_id"],
            "go_back": ["tab_id"],
            "go_forward": ["tab_id"],
            "set_zoom": ["tab_id", "level"],
            "set_pane_width": ["tab_id", "width"],
            "cycle_pane_width": ["tab_id"],
            "restore_last_closed": [],
            "get_page_text": ["tab_id"],
            "get_console": ["tab_id"],
            "screenshot": ["tab_id"],
            "get_distilled_dom": ["tab_id"],
            "get_dom_outline": ["tab_id"],
            "get_element_handles": ["tab_id"],
            "read_table": ["tab_id"],
            "grep_page": ["tab_id", "query"],
            "get_field": ["tab_id", "selector"],
            "get_dialog": ["tab_id"],
            "get_surfaces": ["tab_id"],
            "list_frames": ["tab_id"],
            "element_at_point": ["tab_id", "x", "y"],
            "wait_for_selector": ["tab_id", "selector"],
            "wait_for_content_quiet": ["tab_id"],
            "wait_for_rows": ["tab_id", "selector"],
            "click": ["tab_id", "handle"],
            "type_text": ["tab_id", "handle", "text"],
            "ask_user": ["question"],
            "request_permission": ["capability"],
            "report_activity": ["status"],
            "run": ["steps"],
            ]
        XCTAssertEqual(Set(expected.keys), Set(actingNames))
        for (name, required) in expected {
            let descriptor = try actingDescriptor(name)
            XCTAssertEqual(
                try schemaObject(descriptor)["required"] as? [String], required,
                "\(name)'s required list drifted from the frozen contract"
            )
        }
    }

    /// A verb that **changes the browser's model** reports that it did, and not what the page says.
    ///
    /// The rule is stated over the *capability* rather than over the array, because the array is
    /// "everything `readOnly` does not cover" and it now holds the page-acting verbs too. Those two are a
    /// deliberate exception and are excluded by their capability: `click`/`type_text` change *the page*,
    /// not the browser, and their evidence includes the element's role, which the page authored — so they
    /// are flagged `pageContent` on purpose, and it would be a lie to call them model reads. A verb gated
    /// by `act:tabs(own)`, by contrast, mutates the model and has no business handing back page-authored
    /// text to be mistaken for the state it just set.
    func testNoBrowserModelVerbReturnsPageContent() throws {
        let mutating = ToolCatalog.all.filter { descriptor in
            PolicyEngine.capability(forTool: descriptor.name) == .actTabsOwn
        }
        XCTAssertEqual(
            mutating.count, 16,
            "this filter must actually find the sixteen tab-model verbs, or it proves nothing"
        )
        XCTAssertEqual(
            mutating.filter(\.returnsPageContent).map(\.name), [],
            "a verb that changes a tab reports that it did, not what the page says"
        )
        for name in ["open_tab", "open_split", "close_split", "navigate", "close_tab", "close_tabs", "pin_tab", "move_tab",
                     "reload", "stop", "go_back", "go_forward", "set_zoom",
                     "set_pane_width", "cycle_pane_width", "restore_last_closed"] {
            let descriptor = try actingDescriptor(name)
            XCTAssertFalse(
                descriptor.returnsPageContent,
                "\(name) mutates; flagging it would train a caller to ignore the warning"
            )
        }
    }

    /// The page-acting verbs *are* page content, and say so on their descriptors: their evidence echoes the
    /// page's own handle and the element's role as re-derived when acting, so a caller is warned before it
    /// treats either as ours. It is the same warning the three page reads carry.
    func testPageActingVerbsReturnPageContent() throws {
        for name in ["click", "type_text"] {
            let descriptor = try actingDescriptor(name)
            XCTAssertTrue(
                descriptor.returnsPageContent,
                "\(name)'s evidence includes the page's own handle and the element's role, so it must warn before the payload is parsed"
            )
        }
    }

    func testEveryActingToolValidatesItsHappyPathAndEveryArgumentIsDeclaredInItsSchema() throws {
        XCTAssertEqual(
            Set(actingHappyPath.keys), Set(ToolCatalog.acting.map(\.name)),
            "the happy-path table must cover every acting verb, or a new one can go untested"
        )
        for descriptor in ToolCatalog.acting {
            let arguments = try XCTUnwrap(actingHappyPath[descriptor.name])
            guard case .success(let normalised) = ToolCatalog.validate(descriptor.name, arguments: arguments) else {
                return XCTFail("\(descriptor.name) must accept its documented happy path: \(arguments)")
            }
            let properties = try schemaProperties(descriptor)
            for key in normalised.keys {
                XCTAssertNotNil(
                    properties[key],
                    "\(descriptor.name) normalised '\(key)', which its schema never declares — the validator and the schema have drifted"
                )
            }
        }
    }

    /// The core W4 invariant: every argument the schema marks `required` must actually be *rejected*
    /// when absent. A schema without a matching rule is a contract the server does not honour.
    func testAnArgumentTheSchemaMarksRequiredIsRejectedWhenMissing() throws {
        for descriptor in ToolCatalog.acting {
            let required = try XCTUnwrap(schemaObject(descriptor)["required"] as? [String])
            for field in required {
                var arguments = try XCTUnwrap(actingHappyPath[descriptor.name])
                arguments.removeValue(forKey: field)
                guard case .failure(let error) = ToolCatalog.validate(descriptor.name, arguments: arguments) else {
                    return XCTFail("\(descriptor.name) advertises '\(field)' as required but accepts it absent")
                }
                XCTAssertEqual(
                    error, .missing(field),
                    "an absent required argument must be .missing, and must name the field the schema named"
                )
            }
        }
    }

    /// `get_field` is a read with a byte budget, and `set_field` is a write with a hard ceiling.
    /// The two limits are the same number on purpose: a value that can be read can be written back.
    func testFieldArgumentsAreBoundedAndAnEmptyValueIsAllowed() throws {
        guard case .success(let read) = ToolCatalog.validate(
            "get_field", arguments: ["tab_id": "si_1", "selector": "#model"]
        ) else { return XCTFail("get_field must accept its documented happy path") }
        XCTAssertEqual(read["max_bytes"], "65536", "the default byte budget must be filled in")
        guard case .success(let capped) = ToolCatalog.validate(
            "get_field", arguments: ["tab_id": "si_1", "selector": "#model", "max_bytes": "262144"]
        ) else { return XCTFail("the ceiling must be accepted") }
        XCTAssertEqual(capped["max_bytes"], "262144")

        guard case .failure(let tooSmall) = ToolCatalog.validate(
            "get_field", arguments: ["tab_id": "si_1", "selector": "#model", "max_bytes": "0"]
        ) else { return XCTFail("zero bytes must be refused") }
        XCTAssertEqual(tooSmall, .outOfRange("max_bytes", 0, 1...262_144))

        guard case .failure(let missingSelector) = ToolCatalog.validate(
            "get_field", arguments: ["tab_id": "si_1"]
        ) else { return XCTFail("a field read without a selector must be refused") }
        XCTAssertEqual(missingSelector, .missing("selector"))

        // An empty value clears a field, so it is a valid write rather than a missing argument.
        guard case .success(let cleared) = ToolCatalog.validate(
            "set_field", arguments: ["tab_id": "si_1", "selector": "#model", "value": ""]
        ) else { return XCTFail("an empty value is how a field is cleared") }
        XCTAssertEqual(cleared["value"], "")

        guard case .failure(let missingValue) = ToolCatalog.validate(
            "set_field", arguments: ["tab_id": "si_1", "selector": "#model"]
        ) else { return XCTFail("a write without a value must be refused") }
        XCTAssertEqual(missingValue, .missing("value"))

        let huge = String(repeating: "x", count: 262_145)
        guard case .failure(let tooLarge) = ToolCatalog.validate(
            "set_field", arguments: ["tab_id": "si_1", "selector": "#model", "value": huge]
        ) else { return XCTFail("a value over the ceiling must be refused") }
        XCTAssertEqual(tooLarge, .outOfRange("value", 262_145, 0...262_144))

        guard case .success(let frames) = ToolCatalog.validate(
            "list_frames", arguments: ["tab_id": "si_1"]
        ) else { return XCTFail("list_frames must accept its documented happy path") }
        XCTAssertEqual(frames["max_frames"], "32")

        guard case .success(let frameRead) = ToolCatalog.validate(
            "get_page_text", arguments: ["tab_id": "si_1", "frame_id": "frame-1"]
        ) else { return XCTFail("a frame-scoped read must validate") }
        XCTAssertEqual(frameRead["frame_id"], "frame-1")

        guard case .success(let shot) = ToolCatalog.validate(
            "screenshot", arguments: ["tab_id": "si_1", "full_page": "true"]
        ) else { return XCTFail("a full-page screenshot must validate") }
        XCTAssertEqual(shot["full_page"], "true")
        XCTAssertEqual(shot["max_pixel_size"], "1200")

        guard case .failure = ToolCatalog.validate(
            "screenshot", arguments: ["tab_id": "si_1", "full_page": "yes"]
        ) else { return XCTFail("full_page must be strictly true or false") }
    }

    func testActingSchemaBoundsAndEnumsMatchTheValidator() throws {
        let move = try actingDescriptor("move_tab")
        let to = try XCTUnwrap(schemaProperties(move)["to"] as? [String: Any])
        XCTAssertEqual(to["type"] as? String, "string", "a destination is a name, not a number")
        XCTAssertEqual(
            to["enum"] as? [String], ["favourites", "pinned", "unpinned"],
            "the advertised destinations must be exactly the three the validator accepts"
        )

        // `get_page_text`'s bounds assertions, restored with the verb. They are the point of this
        // test: the schema advertises a byte budget, the validator enforces one, and a silent
        // disagreement between the two would make `tools/list` a lie about the contract it publishes.
        let read = try actingDescriptor("get_page_text")
        let limit = try XCTUnwrap(schemaProperties(read)["limit"] as? [String: Any])
        XCTAssertEqual(limit["type"] as? String, "integer")
        XCTAssertEqual(limit["minimum"] as? Int, 1)
        XCTAssertEqual(limit["maximum"] as? Int, 32_768, "the advertised ceiling must be the enforced one")
        XCTAssertEqual(limit["default"] as? Int, 8_192)

        // The cursor is a **byte** offset, not a row index, and it has its own range and default.
        let offset = try XCTUnwrap(schemaProperties(read)["offset"] as? [String: Any])
        XCTAssertEqual(offset["type"] as? String, "integer")
        XCTAssertEqual(offset["minimum"] as? Int, 0)
        XCTAssertEqual(offset["maximum"] as? Int, 1_000_000)
        XCTAssertEqual(offset["default"] as? Int, 0)
        // The token is optional, and its only contract is that a generation cannot be negative.
        let generation = try XCTUnwrap(schemaProperties(read)["mutation_gen"] as? [String: Any])
        XCTAssertEqual(generation["type"] as? String, "integer")
        XCTAssertEqual(generation["minimum"] as? Int, 0)
        XCTAssertNil(generation["default"], "an absent token is a first read, not a token of 0")

        // And the enforced range is the advertised one, from both ends: the minimum and the maximum
        // are accepted, one past either is refused, and the refusal names the range it enforced.
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "limit": "1"]),
            .success(["tab_id": "si_1", "limit": "1", "offset": "0", "include_option_lists": "false"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "limit": "32768"]),
            .success(["tab_id": "si_1", "limit": "32768", "offset": "0", "include_option_lists": "false"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "limit": "32769"]),
            .failure(.outOfRange("limit", 32_769, 1...32_768)),
            "the bound must be a byte budget, not the 1...200 that counts use"
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1"]),
            .success(["tab_id": "si_1", "limit": "8192", "offset": "0", "include_option_lists": "false"]),
            "an absent budget normalises to the advertised default, so nothing downstream sees an absent one"
        )
        let optionLists = try XCTUnwrap(schemaProperties(read)["include_option_lists"] as? [String: Any])
        XCTAssertEqual(optionLists["type"] as? String, "boolean")
        XCTAssertEqual((optionLists["default"] as? NSNumber)?.boolValue, false)
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "include_option_lists": "true"]),
            .success(["tab_id": "si_1", "limit": "8192", "offset": "0", "include_option_lists": "true"])
        )

        // The cursor: a byte offset in its own range, and a token that must accompany it.
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "offset": "0"]),
            .success(["tab_id": "si_1", "limit": "8192", "offset": "0", "include_option_lists": "false"]),
            "offset 0 is the start of the document and needs no token"
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "get_page_text",
                arguments: ["tab_id": "si_1", "offset": "4", "mutation_gen": "7"]
            ),
            .success(["tab_id": "si_1", "limit": "8192", "offset": "4", "mutation_gen": "7", "include_option_lists": "false"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "offset": "4"]),
            .failure(.missing("mutation_gen")),
            "paging without the token is the silent shift DEC-22 exists to prevent"
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "offset": "-1"]),
            .failure(.outOfRange("offset", -1, 0...1_000_000))
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_page_text", arguments: ["tab_id": "si_1", "offset": "1000001"]),
            .failure(.outOfRange("offset", 1_000_001, 0...1_000_000))
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "get_page_text",
                arguments: ["tab_id": "si_1", "offset": "4", "mutation_gen": "-1"]
            ),
            .failure(.outOfRange("mutation_gen", -1, 0...Int.max))
        )

        // `read_table`'s window: a row count with its own range, and an offset that starts at the first
        // data row. The schema advertises both, the validator enforces both, and the defaults are the
        // ones the tool's note quotes — a silent disagreement would make `tools/list` a lie.
        let table = try actingDescriptor("read_table")
        let tableLimit = try XCTUnwrap(schemaProperties(table)["limit"] as? [String: Any])
        XCTAssertEqual(tableLimit["type"] as? String, "integer")
        XCTAssertEqual(tableLimit["minimum"] as? Int, 1)
        XCTAssertEqual(tableLimit["maximum"] as? Int, 500)
        XCTAssertEqual(tableLimit["default"] as? Int, 100)
        let tableOffset = try XCTUnwrap(schemaProperties(table)["offset"] as? [String: Any])
        XCTAssertEqual(tableOffset["minimum"] as? Int, 0)
        XCTAssertEqual(tableOffset["default"] as? Int, 0)

        XCTAssertEqual(
            ToolCatalog.validate("read_table", arguments: ["tab_id": "si_1"]),
            .success(["tab_id": "si_1", "offset": "0", "limit": "100", "include_row_handles": "false"]),
            "an absent window normalises to the advertised defaults, so nothing downstream sees an absent one"
        )
        XCTAssertEqual(
            ToolCatalog.validate("read_table", arguments: ["tab_id": "si_1", "limit": "500"]),
            .success(["tab_id": "si_1", "offset": "0", "limit": "500", "include_row_handles": "false"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("read_table", arguments: ["tab_id": "si_1", "limit": "501"]),
            .failure(.outOfRange("limit", 501, 1...500)),
            "the row window is a count of rows, not the byte budget get_page_text takes"
        )
        XCTAssertEqual(
            ToolCatalog.validate("read_table", arguments: ["tab_id": "si_1", "offset": "-1"]),
            .failure(.outOfRange("offset", -1, 0...1_000_000))
        )

        // The pane-width set is closed, and the schema's enum is exactly the validator's list.
        let width = try actingDescriptor("set_pane_width")
        let widthProperty = try XCTUnwrap(schemaProperties(width)["width"] as? [String: Any])
        XCTAssertEqual(
            widthProperty["enum"] as? [String], ["contain", "1024", "1280", "1440"],
            "the advertised widths must be exactly the four the validator accepts"
        )
        XCTAssertEqual(
            ToolCatalog.validate("set_pane_width", arguments: ["tab_id": "si_1", "width": "999"]),
            .failure(.unknownValue("width", "999"))
        )

        // The custom width is a **separate** argument with an advertised range, so a value outside
        // it is a caller error the schema already promised to catch — refused, not clamped, unlike
        // the deliberately maximum-less `set_zoom` above (DEC-6/DEC-17).
        let widthPx = try XCTUnwrap(schemaProperties(width)["width_px"] as? [String: Any])
        XCTAssertEqual(widthPx["type"] as? String, "integer")
        XCTAssertEqual(widthPx["minimum"] as? Int, 320, "the advertised floor must be the enforced one")
        XCTAssertEqual(widthPx["maximum"] as? Int, 2_400, "the advertised ceiling must be the enforced one")
        XCTAssertEqual(
            ToolCatalog.validate("set_pane_width", arguments: ["tab_id": "si_1", "width": "1280", "width_px": "900"]),
            .success(["tab_id": "si_1", "width": "1280", "width_px": "900"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("set_pane_width", arguments: ["tab_id": "si_1", "width": "1280"]),
            .success(["tab_id": "si_1", "width": "1280"]),
            "an absent width_px normalises to absent, never \"0\" — nil means the preset governs"
        )
        XCTAssertEqual(
            ToolCatalog.validate("set_pane_width", arguments: ["tab_id": "si_1", "width": "1280", "width_px": "319"]),
            .failure(.outOfRange("width_px", 319, 320...2400))
        )
        XCTAssertEqual(
            ToolCatalog.validate("set_pane_width", arguments: ["tab_id": "si_1", "width": "1280", "width_px": "2401"]),
            .failure(.outOfRange("width_px", 2_401, 320...2400))
        )
        XCTAssertEqual(
            ToolCatalog.validate("set_pane_width", arguments: ["tab_id": "si_1", "width": "1280", "width_px": "widescreen"]),
            .failure(.unknownValue("width_px", "widescreen")),
            "the schema says integer; a float or word is a spelling error, not a range error"
        )

        // Zoom is clamped to the range the person's own commands reach, and the schema says so rather
        // than advertising a maximum the server does not enforce.
        XCTAssertEqual(
            ToolCatalog.validate("set_zoom", arguments: ["tab_id": "si_1", "level": "99"]),
            .success(["tab_id": "si_1", "level": "2.0"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("set_zoom", arguments: ["tab_id": "si_1", "level": "-99"]),
            .success(["tab_id": "si_1", "level": "-2.0"])
        )
        let zoom = try actingDescriptor("set_zoom")
        let level = try XCTUnwrap(schemaProperties(zoom)["level"] as? [String: Any])
        XCTAssertNil(level["maximum"], "a clamped value must not be advertised as a maximum the caller has to honour")

        // `screenshot`'s bound is a **pixel size**, not a count or a byte budget: it is the longest edge
        // of the image that comes back, and the schema and validator have to agree on where it stops.
        let shot = try actingDescriptor("screenshot")
        let pixels = try XCTUnwrap(schemaProperties(shot)["max_pixel_size"] as? [String: Any])
        XCTAssertEqual(pixels["type"] as? String, "integer")
        XCTAssertEqual(pixels["minimum"] as? Int, 1)
        XCTAssertEqual(pixels["maximum"] as? Int, 4_000, "the advertised ceiling must be the enforced one")
        XCTAssertEqual(pixels["default"] as? Int, 1_200)

        XCTAssertEqual(
            ToolCatalog.validate("screenshot", arguments: ["tab_id": "si_1", "max_pixel_size": "1"]),
            .success(["tab_id": "si_1", "max_pixel_size": "1", "full_page": "false", "output": "inline"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("screenshot", arguments: ["tab_id": "si_1", "max_pixel_size": "4000"]),
            .success(["tab_id": "si_1", "max_pixel_size": "4000", "full_page": "false", "output": "inline"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("screenshot", arguments: ["tab_id": "si_1", "max_pixel_size": "4001"]),
            .failure(.outOfRange("max_pixel_size", 4_001, 1...4_000)),
            "the bound must be a pixel size, not one of the count or byte ranges"
        )
        XCTAssertEqual(
            ToolCatalog.validate("screenshot", arguments: ["tab_id": "si_1"]),
            .success(["tab_id": "si_1", "max_pixel_size": "1200", "full_page": "false", "output": "inline"]),
            "an absent size normalises to the advertised default, so the host never sees an absent one"
        )

        // `get_distilled_dom`'s bound, which is a **node count** and not the byte budget above — the
        // ranges differ by an order of magnitude, and a schema that advertised one while the validator
        // enforced the other would be the lie this test exists to catch.
        let distilled = try actingDescriptor("get_distilled_dom")
        let nodes = try XCTUnwrap(schemaProperties(distilled)["max_nodes"] as? [String: Any])
        XCTAssertEqual(nodes["type"] as? String, "integer")
        XCTAssertEqual(nodes["minimum"] as? Int, 1)
        XCTAssertEqual(nodes["maximum"] as? Int, 2_000, "the advertised ceiling must be the enforced one")
        XCTAssertEqual(nodes["default"] as? Int, 400)

        XCTAssertEqual(
            ToolCatalog.validate("get_distilled_dom", arguments: ["tab_id": "si_1", "max_nodes": "1"]),
            .success(["tab_id": "si_1", "max_nodes": "1"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_distilled_dom", arguments: ["tab_id": "si_1", "max_nodes": "2000"]),
            .success(["tab_id": "si_1", "max_nodes": "2000"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_distilled_dom", arguments: ["tab_id": "si_1", "max_nodes": "2001"]),
            .failure(.outOfRange("max_nodes", 2_001, 1...2_000)),
            "the bound must be a node count, not the 1...200 that counts use nor the byte range above"
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_distilled_dom", arguments: ["tab_id": "si_1"]),
            .success(["tab_id": "si_1", "max_nodes": "400"]),
            "an absent node budget normalises to the advertised default"
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_distilled_dom", arguments: ["tab_id": "si_1", "max_nodes": "many"]),
            .failure(.unknownValue("max_nodes", "many")),
            "a bound that is not a number is not a number, and the error must say so on the right field"
        )

        // `get_element_handles`'s bound, another **count** with another range: the schema advertises
        // 1…1000 defaulting to 200, and the validator enforces exactly that — a mismatch would make
        // `tools/list` a lie. The failure names `max_handles` and its own range, never `max_nodes`'.
        let handles = try actingDescriptor("get_element_handles")
        let maxHandles = try XCTUnwrap(schemaProperties(handles)["max_handles"] as? [String: Any])
        XCTAssertEqual(maxHandles["type"] as? String, "integer")
        XCTAssertEqual(maxHandles["minimum"] as? Int, 1)
        XCTAssertEqual(maxHandles["maximum"] as? Int, 1_000, "the advertised ceiling must be the enforced one")
        XCTAssertEqual(maxHandles["default"] as? Int, 200)

        XCTAssertEqual(
            ToolCatalog.validate("get_element_handles", arguments: ["tab_id": "si_1", "max_handles": "1"]),
            .success(["tab_id": "si_1", "max_handles": "1"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_element_handles", arguments: ["tab_id": "si_1", "max_handles": "1000"]),
            .success(["tab_id": "si_1", "max_handles": "1000"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_element_handles", arguments: ["tab_id": "si_1", "max_handles": "1001"]),
            .failure(.outOfRange("max_handles", 1_001, 1...1_000)),
            "the bound must be the element count's own range, not the node count's"
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_element_handles", arguments: ["tab_id": "si_1"]),
            .success(["tab_id": "si_1", "max_handles": "200"]),
            "an absent handle budget normalises to the advertised default"
        )
        XCTAssertEqual(
            ToolCatalog.validate("get_element_handles", arguments: ["tab_id": "si_1", "max_handles": "many"]),
            .failure(.unknownValue("max_handles", "many")),
            "a bound that is not a number must name max_handles, not max_nodes"
        )

        // The optional scope: absent means the interactive read, present reaches the engine as a
        // selector. Schema and validator are cross-checked because `tools/list` is the contract.
        let scope = try XCTUnwrap(schemaProperties(handles)["selector"] as? [String: Any])
        XCTAssertEqual(scope["type"] as? String, "string")
        XCTAssertEqual(
            ToolCatalog.validate(
                "get_element_handles",
                arguments: ["tab_id": "si_1", "selector": "  .DNoYtb  "]
            ),
            .success(["tab_id": "si_1", "max_handles": "200", "selector": ".DNoYtb"]),
            "a scope is trimmed, kept verbatim, and lands beside the defaulted budget"
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "get_element_handles", arguments: ["tab_id": "si_1", "selector": "   "]
            ),
            .failure(.missing("selector")),
            "a blank scope is refused as missing rather than treated as an empty selector"
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "get_element_handles", arguments: ["tab_id": "si_1", "selector": String(repeating: "a", count: 4_097)]
            ),
            .failure(.outOfRange("selector", 4_097, 0...4_096)),
            "a selector is echoed into the note, so it is bounded like other caller-authored strings"
        )

        // `click`'s click count: the schema advertises 1…2 defaulting to 1, and the validator enforces
        // exactly that. A mismatch would make `tools/list` a lie, so the two are cross-checked both ways.
        let click = try actingDescriptor("click")
        let clickCount = try XCTUnwrap(schemaProperties(click)["click_count"] as? [String: Any])
        XCTAssertEqual(clickCount["type"] as? String, "integer")
        XCTAssertEqual(clickCount["minimum"] as? Int, 1)
        XCTAssertEqual(clickCount["maximum"] as? Int, 2, "the advertised ceiling must be the enforced one")
        XCTAssertEqual(clickCount["default"] as? Int, 1)

        XCTAssertEqual(
            ToolCatalog.validate("click", arguments: ["tab_id": "si_1", "handle": "eh_1", "click_count": "1"]),
            .success(["tab_id": "si_1", "handle": "eh_1", "click_count": "1", "diff": "summary"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("click", arguments: ["tab_id": "si_1", "handle": "eh_1", "click_count": "2"]),
            .success(["tab_id": "si_1", "handle": "eh_1", "click_count": "2", "diff": "summary"]),
            "a double click is the largest count this pass supports"
        )
        XCTAssertEqual(
            ToolCatalog.validate("click", arguments: ["tab_id": "si_1", "handle": "eh_1", "click_count": "3"]),
            .failure(.outOfRange("click_count", 3, 1...2)),
            "a triple click is a selection gesture, not an activation, and must be refused"
        )
        XCTAssertEqual(
            ToolCatalog.validate("click", arguments: ["tab_id": "si_1", "handle": "eh_1"]),
            .success(["tab_id": "si_1", "handle": "eh_1", "click_count": "1", "diff": "summary"]),
            "an absent click count normalises to a single click, and an absent diff mode to the bounded summary diff"
        )
        XCTAssertEqual(
            ToolCatalog.validate("click", arguments: ["tab_id": "si_1", "handle": "eh_1", "click_count": "twice"]),
            .failure(.unknownValue("click_count", "twice")),
            "a count that is not a number must name click_count"
        )
    }

    // MARK: The element handle — the `eh_` prefix the addressable model requires

    /// The `diff` argument (DEC-9): declared by exactly the page-action whitelist (WS-K, DEC-18) and
    /// by nothing else, with the schema's enum and default agreeing with the validator's. The
    /// negative half is the load-bearing one — `scroll` and `element_at_point` are the two nearest
    /// neighbours that must **not** carry it, and a descriptor that quietly grew the argument would
    /// advertise a diff the host never takes.
    func testTheDiffArgumentIsDeclaredByExactlyTheChangeWhitelist() throws {
        let whitelist: Set<String> = [
            "click", "click_at", "type_text", "fill", "set_field", "press_key", "select_option", "handle_dialog",
        ]
        for descriptor in ToolCatalog.all {
            let properties = try schemaProperties(descriptor)
            let declares = properties["diff"] as? [String: Any]
            if whitelist.contains(descriptor.name) {
                let diff = try XCTUnwrap(declares, "\(descriptor.name) is on the change whitelist and must declare diff")
                XCTAssertEqual(diff["type"] as? String, "string")
                XCTAssertEqual(diff["enum"] as? [String], ["none", "summary", "full"])
                XCTAssertEqual(diff["default"] as? String, "summary",
                               "the schema's default must be the validator's, or tools/list is a lie")
            } else {
                XCTAssertNil(declares, "\(descriptor.name) is not on the change whitelist and must not declare diff")
            }
        }
        // The two nearest non-members, named so a failure reads as the boundary moving:
        XCTAssertFalse(whitelist.contains("scroll"), "a viewport pan moves no node")
        XCTAssertFalse(whitelist.contains("element_at_point"), "a read delivers no input and verifies nothing")
    }

    /// The mode is validated, not just declared: an unknown value is refused by name, every
    /// whitelisted tool normalises an absent mode to `summary`, and the modes survive normalisation
    /// verbatim. `handle_dialog` and `select_option` are covered here because their host paths run
    /// through `performAction`, which the fake-reader tests cannot drive.
    func testDiffModesValidateAndNormaliseOnEveryWhitelistedTool() throws {
        let happyPath: [String: [String: String]] = [
            "click": ["tab_id": "si_1", "handle": "eh_1"],
            "type_text": ["tab_id": "si_1", "handle": "eh_1", "text": "x"],
            "fill": ["tab_id": "si_1", "handle": "eh_1", "text": "x"],
            "press_key": ["tab_id": "si_1", "handle": "eh_1", "key": "Enter"],
            "set_field": ["tab_id": "si_1", "selector": "#a", "value": "v"],
            "select_option": ["tab_id": "si_1", "selector": "#s", "value": "b"],
            "handle_dialog": ["tab_id": "si_1", "dialog_id": "dlg_1", "accept": "true"],
            "click_at": ["tab_id": "si_1", "x": "1", "y": "1"],
        ]
        for (tool, arguments) in happyPath {
            guard case .success(let normalised) = ToolCatalog.validate(tool, arguments: arguments) else {
                return XCTFail("\(tool) must accept its happy path")
            }
            XCTAssertEqual(normalised["diff"], "summary", "\(tool) normalises an absent mode to the default")
            for mode in ["none", "summary", "full"] {
                var withMode = arguments
                withMode["diff"] = mode
                guard case .success(let chosen) = ToolCatalog.validate(tool, arguments: withMode) else {
                    return XCTFail("\(tool) must accept diff \(mode)")
                }
                XCTAssertEqual(chosen["diff"], mode)
            }
            var bad = arguments
            bad["diff"] = "verbose"
            XCTAssertEqual(
                ToolCatalog.validate(tool, arguments: bad),
                .failure(.unknownValue("diff", "verbose")),
                "\(tool) must refuse a mode outside the enum, naming the field"
            )
        }
    }

    /// The handle argument of `click`/`type_text` accepts the `eh_` shape the element script writes and
    /// refuses the *other* kinds of id. Refusing with `.notAnID` — rather than looking the value up and
    /// reporting "no such element" — is the difference between "you passed a tab id" and "that element is
    /// gone", and the caller needs the first one to know it sent the wrong field.
    func testPageActingHandleArgumentsRequireTheEhPrefix() throws {
        for tool in ["click", "type_text"] {
            var arguments: [String: String] = ["tab_id": "si_1", "handle": "eh_7"]
            // `type_text` needs a body too; the handle is what this test varies.
            if tool == "type_text" { arguments["text"] = "x" }
            guard case .success(let normalised) = ToolCatalog.validate(tool, arguments: arguments) else {
                return XCTFail("\(tool) must accept an `eh_` handle: \(arguments)")
            }
            XCTAssertEqual(normalised["handle"], "eh_7")

            let bad = ["si_1", "tb_1", "sp_1", "1", "eh_"]
            for handle in bad {
                var refused: [String: String] = ["tab_id": "si_1", "handle": handle]
                if tool == "type_text" { refused["text"] = "x" }
                XCTAssertEqual(
                    ToolCatalog.validate(tool, arguments: refused),
                    .failure(.notAnID("handle", handle)),
                    "\(tool) must refuse a handle of the wrong kind (\(handle)), not look it up"
                )
            }
        }
    }

    /// `type_text`'s text is **content**, not an id or a filter, so it is kept verbatim — a leading or
    /// trailing space is a character the caller asked to type, and trimming it would be the silent mangling
    /// the verb promises to avoid. Only a truly empty string is refused.
    func testTypeTextKeepsItsTextVerbatimAndRefusesOnlyAnEmptyOne() {
        XCTAssertEqual(
            ToolCatalog.validate("type_text", arguments: ["tab_id": "si_1", "handle": "eh_1", "text": "  a b  "]),
            .success(["tab_id": "si_1", "handle": "eh_1", "text": "  a b  ", "diff": "summary"]),
            "whitespace is content here; trimming would type something the caller did not ask for"
        )
        XCTAssertEqual(
            ToolCatalog.validate("type_text", arguments: ["tab_id": "si_1", "handle": "eh_1", "text": ""]),
            .failure(.missing("text")),
            "an empty string is a call that names nothing to type"
        )
        XCTAssertEqual(
            ToolCatalog.validate("type_text", arguments: ["tab_id": "si_1", "handle": "eh_1"]),
            .failure(.missing("text"))
        )
    }

    // MARK: Accepted acting calls

    func testOpenTabAcceptsAnAbsoluteURLAndASpaceIDAndTrimsBoth() {
        XCTAssertEqual(
            ToolCatalog.validate(
                "open_tab",
                arguments: ["url": "  https://example.com/x ", "space_id": " sp_3 "]
            ),
            .success(["url": "https://example.com/x", "space_id": "sp_3"])
        )
    }

    func testOpenTabAllowsEveryArgumentToBeAbsent() {
        XCTAssertEqual(
            ToolCatalog.validate("open_tab", arguments: [:]),
            .success([:]),
            "a bare open_tab is valid — it opens at the browser's own start page"
        )
    }

    func testOpenTabAcceptsANonHTTPScheme() {
        XCTAssertEqual(
            ToolCatalog.validate("open_tab", arguments: ["url": "about:blank"]),
            .success(["url": "about:blank"]),
            "the catalogue checks that a URL is absolute, not that it is http — file: is gated by policy, not by spelling"
        )
    }

    func testNavigateAcceptsAnAddressAndATabID() {
        XCTAssertEqual(
            ToolCatalog.validate("navigate", arguments: ["tab_id": " tb_7 ", "url": " https://example.com/path "]),
            .success(["tab_id": "tb_7", "url": "https://example.com/path", "wait_for": "load"])
        )
    }

    func testCloseTabAcceptsATabID() {
        XCTAssertEqual(ToolCatalog.validate("close_tab", arguments: ["tab_id": "si_9"]), .success(["tab_id": "si_9"]))
    }

    func testPinTabAcceptsOnlyTheLiteralTrueAndFalse() {
        XCTAssertEqual(
            ToolCatalog.validate("pin_tab", arguments: ["tab_id": "si_1", "pinned": "true"]),
            .success(["tab_id": "si_1", "pinned": "true"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("pin_tab", arguments: ["tab_id": "si_1", "pinned": "false"]),
            .success(["tab_id": "si_1", "pinned": "false"])
        )
    }

    func testMoveTabAcceptsEachOfTheThreeGroups() {
        for target in ["favourites", "pinned", "unpinned"] {
            XCTAssertEqual(
                ToolCatalog.validate("move_tab", arguments: ["tab_id": "si_1", "to": target]),
                .success(["tab_id": "si_1", "to": target]),
                "\(target) is one of the three groups the schema advertises"
            )
        }
    }

    // MARK: Rejected acting calls

    func testOpenTabRejectsANonURL() {
        for bad in ["not a url", "example.com", "://nope"] {
            guard case .failure(let error) = ToolCatalog.validate("open_tab", arguments: ["url": bad]) else {
                return XCTFail("url: \(bad) is not an absolute URL and must be rejected")
            }
            XCTAssertEqual(error, .unknownValue("url", bad))
        }
    }

    func testOpenTabRejectsASpaceIDWithTheWrongPrefix() {
        XCTAssertEqual(
            ToolCatalog.validate("open_tab", arguments: ["space_id": "tb_1"]),
            .failure(.notAnID("space_id", "tb_1"))
        )
    }

    func testNavigateWithoutURLIsMissing() {
        guard case .failure(let error) = ToolCatalog.validate("navigate", arguments: ["tab_id": "si_1"]) else {
            return XCTFail("navigate's url is required by the schema, so its absence must fail")
        }
        XCTAssertEqual(error, .missing("url"))
    }

    func testNavigateRejectsANonURL() {
        XCTAssertEqual(
            ToolCatalog.validate("navigate", arguments: ["tab_id": "si_1", "url": "example.com"]),
            .failure(.unknownValue("url", "example.com"))
        )
    }

    func testNavigateRejectsATabIDWithTheWrongPrefix() {
        XCTAssertEqual(
            ToolCatalog.validate("navigate", arguments: ["tab_id": "sp_1", "url": "https://example.com"]),
            .failure(.notAnID("tab_id", "sp_1"))
        )
    }

    func testCloseTabWithoutTabIDIsMissing() {
        guard case .failure(let error) = ToolCatalog.validate("close_tab", arguments: [:]) else {
            return XCTFail("a required tab_id that is absent must fail, not close some tab")
        }
        XCTAssertEqual(error, .missing("tab_id"))
    }

    func testPinTabWithoutPinnedIsMissingNotUnpinned() {
        guard case .failure(let error) = ToolCatalog.validate("pin_tab", arguments: ["tab_id": "si_1"]) else {
            return XCTFail("an absent pinned must not default to false — that would silently undo a pin")
        }
        XCTAssertEqual(error, .missing("pinned"))
    }

    func testPinTabRejectsATruthyNearMiss() {
        for bad in ["yes", "1", "TRUE"] {
            guard case .failure(let error) = ToolCatalog.validate("pin_tab", arguments: ["tab_id": "si_1", "pinned": bad]) else {
                return XCTFail("pinned: \(bad) must be rejected; a truthy near-miss would pin when the caller meant not to")
            }
            XCTAssertEqual(error, .unknownValue("pinned", bad))
        }
    }

    func testMoveTabWithoutToIsMissing() {
        XCTAssertEqual(
            ToolCatalog.validate("move_tab", arguments: ["tab_id": "si_1"]),
            .failure(.missing("to"))
        )
    }

    func testMoveTabRejectsAnUnknownGroup() {
        for bad in ["favourite", "pin", "unpin", "FAVOURITES"] {
            guard case .failure(let error) = ToolCatalog.validate("move_tab", arguments: ["tab_id": "si_1", "to": bad]) else {
                return XCTFail("to: \(bad) is not one of the three groups and must be rejected")
            }
            XCTAssertEqual(error, .unknownValue("to", bad))
        }
    }

    // MARK: Accepted calls

    func testGetTabTrimsSurroundingWhitespace() {
        XCTAssertEqual(
            ToolCatalog.validate("get_tab", arguments: ["tab_id": " tb_9\n"]),
            .success(["tab_id": "tb_9"]),
            "a value is normalised before it reaches the lookup, so trailing whitespace must not miss a tab"
        )
    }

    func testListTabsNormalisesAndKeepsAllThreeFilters() {
        XCTAssertEqual(
            ToolCatalog.validate(
                "list_tabs",
                arguments: ["space_id": "  sp_7 ", "pinned": "true", "profile_id": "pf_2"]
            ),
            .success(["space_id": "sp_7", "pinned": "true", "profile_id": "pf_2"])
        )
    }

    func testAbsentOrEmptyOptionalFiltersAreOmittedRatherThanEmptied() {
        XCTAssertEqual(
            ToolCatalog.validate("list_tabs", arguments: [:]),
            .success([:]),
            "no filter means no filter; an empty dictionary must not become an empty-string filter"
        )
        XCTAssertEqual(
            ToolCatalog.validate("list_tabs", arguments: ["space_id": "   "]),
            .success([:]),
            "a whitespace-only filter is the same as an absent one, not a filter for a space named '   '"
        )
    }

    func testPinnedAcceptsOnlyTheLiteralTrueAndFalse() {
        XCTAssertEqual(ToolCatalog.validate("list_tabs", arguments: ["pinned": "true"]), .success(["pinned": "true"]))
        XCTAssertEqual(ToolCatalog.validate("list_tabs", arguments: ["pinned": "false"]), .success(["pinned": "false"]))
        for bad in ["1", "0", "TRUE", "True", "y"] {
            guard case .failure(let error) = ToolCatalog.validate("list_tabs", arguments: ["pinned": bad]) else {
                return XCTFail("pinned: \(bad) must be rejected; a truthy near-miss would silently invert the filter")
            }
            XCTAssertEqual(error, .unknownValue("pinned", bad))
        }
    }

    func testSearchHistoryDefaultsLimitAndKeepsTrimmedQuery() {
        XCTAssertEqual(
            ToolCatalog.validate("search_history", arguments: [:]),
            .success(["limit": "50"]),
            "an absent limit must be defaulted, not left out for the caller to guess"
        )
        XCTAssertEqual(
            ToolCatalog.validate("search_history", arguments: ["query": "  crab  "]),
            .success(["query": "crab", "limit": "50"])
        )
    }

    func testListDownloadsDefaultsLimit() {
        XCTAssertEqual(ToolCatalog.validate("list_downloads", arguments: [:]), .success(["limit": "50"]))
    }

    func testParameterlessToolsAcceptNoArguments() {
        for name in ["list_windows", "get_active_context", "list_profiles", "capabilities"] {
            XCTAssertEqual(ToolCatalog.validate(name, arguments: [:]), .success([:]), "\(name) takes nothing")
        }
    }

    // MARK: Rejected calls

    func testGetTabWithoutTabIDIsMissing() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: [:]) else {
            return XCTFail("a required tab_id that is absent must fail, not default to some tab")
        }
        XCTAssertEqual(error, .missing("tab_id"))
    }

    func testWhitespaceOnlyRequiredArgumentIsMissing() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: ["tab_id": "   "]) else {
            return XCTFail("a required argument satisfied by whitespace would look up a tab named ''")
        }
        XCTAssertEqual(error, .missing("tab_id"))
    }

    func testAnIDWithTheWrongPrefixIsNotAnID() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: ["tab_id": "sp_123"]) else {
            return XCTFail("a space id passed as a tab id must be rejected, not silently look up nothing")
        }
        XCTAssertEqual(error, .notAnID("tab_id", "sp_123"))
    }

    func testABarePrefixIsNotAnID() {
        guard case .failure(let error) = ToolCatalog.validate("get_tab", arguments: ["tab_id": "tb_"]) else {
            return XCTFail("a prefix with nothing after it is not an identifier")
        }
        XCTAssertEqual(error, .notAnID("tab_id", "tb_"))
    }

    func testOptionalFilterIDsAreCheckedForPrefixToo() {
        XCTAssertEqual(
            ToolCatalog.validate("list_tabs", arguments: ["space_id": "tb_1"]),
            .failure(.notAnID("space_id", "tb_1"))
        )
        XCTAssertEqual(
            ToolCatalog.validate("list_tabs", arguments: ["profile_id": "sp_1"]),
            .failure(.notAnID("profile_id", "sp_1"))
        )
        XCTAssertEqual(
            ToolCatalog.validate("list_spaces", arguments: ["window_id": "sp_1"]),
            .failure(.notAnID("window_id", "sp_1"))
        )
    }

    func testLimitBelowTheRangeIsOutOfRange() {
        guard case .failure(let error) = ToolCatalog.validate("list_downloads", arguments: ["limit": "0"]) else {
            return XCTFail("limit 0 must fail; returning an empty list would look like 'no downloads'")
        }
        XCTAssertEqual(error, .outOfRange("limit", 0, 1...200))
    }

    func testLimitAboveTheRangeIsOutOfRange() {
        guard case .failure(let error) = ToolCatalog.validate("search_history", arguments: ["limit": "201"]) else {
            return XCTFail("a limit past the cap must fail rather than quietly clamping to 200")
        }
        XCTAssertEqual(error, .outOfRange("limit", 201, 1...200))
    }

    func testNonNumericLimitIsAnUnknownValueNotOutOfRange() {
        guard case .failure(let error) = ToolCatalog.validate("list_downloads", arguments: ["limit": "many"]) else {
            return XCTFail("a limit that is not a number is not a number, and the error must say so")
        }
        XCTAssertEqual(error, .unknownValue("limit", "many"))
    }

    func testUnknownToolIsRejectedWithATypedError() {
        guard case .failure(let error) = ToolCatalog.validate("delete_everything", arguments: [:]) else {
            return XCTFail("an unknown tool name must not validate")
        }
        XCTAssertEqual(
            error, .unknownValue("tool", "delete_everything"),
            "an unknown tool must produce a decode-able error, never a trap"
        )
    }

    // MARK: The envelope

    func testToolResultRoundTripsThroughJSON() throws {
        let result = ToolResult(
            tool: "get_tab",
            provenance: .pageContent,
            data: #"{"title":"<script>alert(1)</script>"}"#,
            note: "page-authored"
        )
        let decoded = try JSONDecoder().decode(ToolResult.self, from: JSONEncoder().encode(result))
        XCTAssertEqual(decoded, result, "the envelope must survive the wire unchanged")
        XCTAssertEqual(decoded.provenance, .pageContent, "the warning must survive the wire too")
        XCTAssertNil(
            ToolResult(tool: "list_windows", provenance: .appState, data: "{}").note,
            "note is optional and must stay absent for a tool that has nothing extra to say"
        )
    }

    func testProvenanceEncodesAsItsStableWireName() throws {
        let encoded = try JSONEncoder().encode(ToolProvenance.pageContent)
        XCTAssertEqual(
            String(decoding: encoded, as: UTF8.self), "\"pageContent\"",
            "provenance is read by non-Swift clients, so its wire names are part of the contract"
        )
    }

    func testDescriptorRoundTripsThroughJSON() throws {
        let descriptor = try XCTUnwrap(ToolCatalog.readOnly.last)
        let decoded = try JSONDecoder().decode(ToolDescriptor.self, from: JSONEncoder().encode(descriptor))
        XCTAssertEqual(
            decoded, descriptor,
            "a descriptor that does not round-trip would make tools/list differ from the catalogue it was built from"
        )
    }

    /// `select_page_session` is the agent's way into a page's chat. It accepts exactly one of a page
    /// session id, tab id or addressed request id, and refuses ambiguous selectors.
    func testSelectPageSessionAcceptsOnePageIdentifier() throws {
        guard case .success(let page) = ToolCatalog.validate(
            "select_page_session", arguments: ["page_session_id": "ps_abc"]
        ) else { return XCTFail("a page session id must validate") }
        XCTAssertEqual(page["page_session_id"], "ps_abc")

        guard case .success(let tab) = ToolCatalog.validate(
            "select_page_session", arguments: ["tab_id": "si_abc"]
        ) else { return XCTFail("a durable tab id must validate") }
        XCTAssertEqual(tab["tab_id"], "si_abc")

        guard case .success(let handle) = ToolCatalog.validate(
            "select_page_session", arguments: ["tab_id": "tb_abc"]
        ) else { return XCTFail("a live tab handle must validate") }
        XCTAssertEqual(handle["tab_id"], "tb_abc")

        guard case .success(let turn) = ToolCatalog.validate(
            "select_page_session", arguments: ["turn_id": "pt_addressed"]
        ) else { return XCTFail("an addressed request id must validate") }
        XCTAssertEqual(turn["turn_id"], "pt_addressed")
        guard case .failure = ToolCatalog.validate(
            "select_page_session", arguments: ["turn_id": "si_not_a_turn"]
        ) else { return XCTFail("turn_id requires a request id") }
        guard case .failure = ToolCatalog.validate(
            "select_page_session", arguments: ["turn_id": "pt_one", "tab_id": "si_two"]
        ) else { return XCTFail("a request and tab cannot both select a thread") }

        guard case .failure = ToolCatalog.validate(
            "select_page_session", arguments: [:]
        ) else { return XCTFail("selecting nothing must be refused") }

        guard case .failure = ToolCatalog.validate(
            "select_page_session", arguments: ["page_session_id": "si_not_a_page"]
        ) else { return XCTFail("a tab id in the page_session_id field must be refused") }

        guard case .failure = ToolCatalog.validate(
            "select_page_session", arguments: ["page_session_id": "ps_one", "tab_id": "si_two"]
        ) else { return XCTFail("two identifiers must be refused rather than one silently winning") }
    }

    // MARK: upload_file

    func testUploadFileNormalisesItsArguments() {
        XCTAssertEqual(
            ToolCatalog.validate("upload_file", arguments: [
                "tab_id": "si_1", "selector": "#file", "name": "gate.txt",
            ]),
            .success(["tab_id": "si_1", "selector": "#file", "name": "gate.txt"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("upload_file", arguments: [
                "tab_id": "si_1", "selector": "#file", "name": "gate.txt", "frame_id": "f_1",
            ]),
            .success(["tab_id": "si_1", "selector": "#file", "name": "gate.txt", "frame_id": "f_1"])
        )
    }

    /// The name is the boundary: a path is refused at the catalogue, before the host builds a URL.
    func testUploadFileRefusesPathShapedNames() {
        for name in ["../secret", "a/b", "a\\b", "..", ".hidden"] {
            XCTAssertThrowsError(
                try ToolCatalog.validate("upload_file", arguments: [
                    "tab_id": "si_1", "selector": "#file", "name": name,
                ]).get(),
                name
            )
        }
        XCTAssertEqual(
            ToolCatalog.validate("upload_file", arguments: ["tab_id": "si_1", "selector": "#file"])
                .mapError { $0 },
            .failure(.missing("name"))
        )
    }

    func testCyclePaneWidthTakesOnlyATabID() {
        XCTAssertEqual(
            ToolCatalog.validate("cycle_pane_width", arguments: ["tab_id": "si_1"]),
            .success(["tab_id": "si_1"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("cycle_pane_width", arguments: [:]),
            .failure(.missing("tab_id"))
        )
    }

    func testScrollIntoViewTakesATabAndAHandle() {
        XCTAssertEqual(
            ToolCatalog.validate("scroll_into_view", arguments: ["tab_id": "si_1", "handle": "eh_1"]),
            .success(["tab_id": "si_1", "handle": "eh_1"])
        )
        XCTAssertEqual(
            ToolCatalog.validate("scroll_into_view", arguments: ["tab_id": "si_1"]),
            .failure(.missing("handle"))
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "scroll_into_view", arguments: ["tab_id": "si_1", "handle": "not-a-handle"]
            ),
            .failure(.notAnID("handle", "not-a-handle"))
        )
    }

    /// `FIELD-NOTES-16.md` §7: the space bar is a printable character, so trimming it to nothing made
    /// keyboard activation of a checkbox impossible. Both spellings are accepted and normalised to the
    /// one character the controller already handles.
    func testPressKeyAcceptsBothSpaceSpellings() {
        for raw in [" ", "Space", " Space "] {
            XCTAssertEqual(
                ToolCatalog.validate(
                    "press_key", arguments: ["tab_id": "si_1", "handle": "eh_1", "key": raw]
                ),
                .success(["tab_id": "si_1", "handle": "eh_1", "key": " ", "diff": "summary"]),
                "the space bar must survive validation as a character, not read as a missing argument"
            )
        }
        XCTAssertEqual(
            ToolCatalog.validate(
                "press_key", arguments: ["tab_id": "si_1", "handle": "eh_1", "key": "  "]
            ),
            .failure(.missing("key")),
            "whitespace that is not a single space is still an absent key, not the space bar"
        )
    }

    /// `FIELD-NOTES-16.md` §4: `check` takes a boolean, not a string spelling of one. `true`/`false`
    /// are normalised to the same wire form; anything that is not a boolean is refused by name.
    func testCheckTakesABooleanAndNothingElse() {
        XCTAssertEqual(
            ToolCatalog.validate(
                "check", arguments: ["tab_id": "si_1", "selector": "#consent", "checked": "true"]
            ),
            .success(["tab_id": "si_1", "selector": "#consent", "checked": "true"])
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "check", arguments: ["tab_id": "si_1", "selector": "#consent", "checked": "false"]
            ),
            .success(["tab_id": "si_1", "selector": "#consent", "checked": "false"])
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "check", arguments: ["tab_id": "si_1", "selector": "#consent"]
            ),
            .failure(.missing("checked"))
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "check", arguments: ["tab_id": "si_1", "selector": "#consent", "checked": "yes"]
            ),
            .failure(.unknownValue("checked", "yes")),
            "a string form of truth is exactly the guessing this verb exists to remove"
        )
    }

    /// `FIELD-NOTES-16.md` §5: `commit` is a boolean that defaults to false and refuses a string
    /// spelling of truth, the same rule `check` follows.
    func testFieldCommitIsABooleanDefaultingToFalse() {
        XCTAssertEqual(
            ToolCatalog.validate(
                "set_field", arguments: ["tab_id": "si_1", "selector": "#a", "value": "v"]
            ),
            .success([
                "tab_id": "si_1", "selector": "#a", "value": "v",
                "commit": "false", "diff": "summary",
            ])
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "set_field",
                arguments: ["tab_id": "si_1", "selector": "#a", "value": "v", "commit": "true"]
            ),
            .success([
                "tab_id": "si_1", "selector": "#a", "value": "v",
                "commit": "true", "diff": "summary",
            ])
        )
        XCTAssertEqual(
            ToolCatalog.validate(
                "set_field",
                arguments: ["tab_id": "si_1", "selector": "#a", "value": "v", "commit": "yes"]
            ),
            .failure(.unknownValue("commit", "yes"))
        )
    }
}
