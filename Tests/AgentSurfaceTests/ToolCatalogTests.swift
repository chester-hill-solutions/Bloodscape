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
        "list_profiles", "search_history", "list_downloads", "capabilities",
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
        "capabilities": [:],
    ]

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

    func testCatalogueIsExactlyTheNineReadOnlyTools() {
        XCTAssertEqual(
            Set(ToolCatalog.readOnly.map(\.name)), Set(expectedNames),
            "an extra or renamed tool changes what an agent may call; this pass is read-only and fixed at nine"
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
            "get_tab is the one tool with a required argument; dropping it from the schema invites a call that can only fail"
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
            Set(["list_windows", "list_tabs", "get_tab", "get_active_context", "search_history", "list_downloads"]),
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

    // MARK: Parameterless tools

    func testParameterlessToolsAreTheFourThatDeclareNoArguments() throws {
        XCTAssertEqual(
            ToolCatalog.parameterless.map(\.name),
            ["list_windows", "get_active_context", "list_profiles", "capabilities"],
            "parameterless is what capabilities reports and what a test can invoke with [:]"
        )
        for descriptor in ToolCatalog.parameterless {
            XCTAssertTrue(
                try schemaProperties(descriptor).isEmpty,
                "\(descriptor.name) is listed as parameterless but its schema declares arguments"
            )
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
        guard case .failure(let error) = ToolCatalog.validate("open_tab", arguments: [:]) else {
            return XCTFail("a mutating tool name must not validate; M4 is read-only")
        }
        XCTAssertEqual(
            error, .unknownValue("tool", "open_tab"),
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
}
