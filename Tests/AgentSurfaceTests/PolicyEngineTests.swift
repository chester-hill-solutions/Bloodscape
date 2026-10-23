import EngineBridge
import Foundation
import XCTest

@testable import AgentSurface

/// The L0 boundary is the thing `AGENT-SURFACE.md` §12 says is *the* boundary, so these tests are
/// weighted towards the ways a call is refused rather than the ways it is allowed. An engine that
/// allows the right calls and also allows a few wrong ones looks identical to a working one until the
/// day it matters, so each rule below has a deny path asserted beside its allow path — and rule 3, the
/// one that protects the user's logged-in identity, is exercised in all three directions.
final class PolicyEngineTests: XCTestCase {

    private let engine = PolicyEngine()
    private let agentProfile = EngineProfileID(rawValue: "pf_agent")
    private let userProfile = EngineProfileID(rawValue: "pf_user")

    private func grant(_ capabilities: SessionGrant.Capability...) -> SessionGrant {
        SessionGrant(capabilities: Set(capabilities), profileID: agentProfile, transport: .stdio)
    }

    private func request(
        _ tool: String,
        _ capability: SessionGrant.Capability,
        profile: EngineProfileID? = nil,
        url: URL? = nil,
        opensMultipleTabs: Bool = false
    ) -> PolicyRequest {
        PolicyRequest(
            tool: tool,
            capability: capability,
            targetProfileID: profile,
            targetURL: url,
            opensMultipleTabs: opensMultipleTabs
        )
    }

    // MARK: Rule 1 — a held capability is allowed

    func testHeldCapabilityIsAllowed() {
        XCTAssertEqual(
            engine.evaluate(request("list_tabs", .readSidebar), grant: grant(.readSidebar)),
            .allow,
            "a session holding the capability its tool needs must be able to call it"
        )
    }

    // MARK: Rule 2 — an unheld capability is denied, by name

    func testUnheldCapabilityIsDeniedAndNamesWhatIsMissing() {
        let decision = engine.evaluate(request("create_space", .actSpaces), grant: grant(.readSidebar))
        guard case .deny(let missing, let reason) = decision else {
            return XCTFail("a capability the grant does not hold must be denied, not allowed: \(decision)")
        }
        XCTAssertEqual(missing, .actSpaces, "the denial must name the capability that would have allowed the call")
        XCTAssertTrue(reason.contains("act:spaces"), "the reason must name it too, or the caller cannot ask for it: \(reason)")
    }

    /// The reason is the operator-facing half of a denial, and it has to name the capability in its
    /// wire spelling. This sweeps every capability a read-only session does not hold, so a new
    /// capability cannot be added with a denial message that leaves the reader guessing.
    func testEveryUnheldCapabilityDeniesWithAReasonThatNamesIt() {
        let readOnly = SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)
        for capability in SessionGrant.Capability.allCases where !readOnly.permits(capability) {
            // A tool the catalogue does not know, so the decision turns on the capability alone.
            let decision = engine.evaluate(request("future_tool", capability), grant: readOnly)
            guard case .deny(let missing, let reason) = decision else {
                return XCTFail("'\(capability.rawValue)' is not held, so the call must be denied, not \(decision)")
            }
            XCTAssertEqual(missing, capability)
            XCTAssertTrue(reason.contains(capability.rawValue), "the missing capability must be nameable from the reason: \(reason)")

            let denial = PolicyDenial.denied(missing: missing, reason: reason)
            XCTAssertTrue(
                denial.description.contains(capability.rawValue),
                "the thrown error must name '\(capability.rawValue)' too: \(denial.description)"
            )
        }
    }

    func testPolicyDenialDescriptionSaysWhatToDoAboutIt() {
        let denial = PolicyDenial.denied(missing: .executeScript, reason: "execute_javascript on the user's bank tab")
        XCTAssertTrue(denial.description.contains("execute:javascript"), "a denial that cannot be acted on is one that gets worked around")
        XCTAssertTrue(denial.description.contains("§6"), "it should point at where grants come from")
    }

    // MARK: Rule 3 — per-profile scoping, the rule that protects the user's identity

    func testARequestNamingTheSessionsOwnProfileIsAllowed() {
        XCTAssertEqual(
            engine.evaluate(request("list_tabs", .readSidebar, profile: agentProfile), grant: grant(.readSidebar)),
            .allow,
            "naming your own profile explicitly is not a scope violation"
        )
    }

    func testARequestNamingNoProfileInheritsTheSessions() {
        XCTAssertEqual(
            engine.evaluate(request("list_tabs", .readSidebar, profile: nil), grant: grant(.readSidebar)),
            .allow,
            "the absence of a profile target means the session's own, not 'any'"
        )
    }

    /// The one that matters. The grant *holds* `read:sidebar` and `act:profile`, so no capability is
    /// missing — and the call is refused anyway, because profile scope is not something a capability
    /// unlocks. If this ever starts returning `.allow`, one session can read the user's logged-in tabs.
    func testARequestNamingAnotherProfileIsDeniedEvenThoughTheCapabilityIsHeld() {
        let decision = engine.evaluate(
            request("list_tabs", .readSidebar, profile: userProfile),
            grant: grant(.readSidebar, .actProfile)
        )
        guard case .deny(let missing, let reason) = decision else {
            return XCTFail("a cross-profile request must be denied even when the capability is held: \(decision)")
        }
        XCTAssertEqual(missing, .actProfile, "the denial points at the capability that governs profile authority")
        XCTAssertTrue(reason.contains("pf_user"), "the reason must name the profile the call reached for: \(reason)")
        XCTAssertTrue(reason.contains("pf_agent"), "and the one the session is actually bound to: \(reason)")
    }

    func testACrossProfileDangerousVerbIsDeniedRatherThanOfferedForConfirmation() {
        let decision = engine.evaluate(
            request("execute_javascript", .executeScript, profile: userProfile),
            grant: grant(.executeScript)
        )
        guard case .deny = decision else {
            return XCTFail("deny is stricter than 'ask the user', so a scope violation must not fall through to L3: \(decision)")
        }
    }

    // MARK: Rule 4 — L3's verbs are never simply allowed

    func testNavigateFileRequiresConfirmationWhenHeld() {
        let decision = engine.evaluate(request("navigate", .navigateFile), grant: grant(.navigateFile))
        guard case .requireConfirmation(let reason) = decision else {
            return XCTFail("navigate:file is L3's, and holding it must buy a prompt, not a pass: \(decision)")
        }
        XCTAssertTrue(reason.contains("navigate:file"), "the prompt must say what it is asking about: \(reason)")
    }

    func testNavigateFileIsDeniedWhenNotHeld() {
        let decision = engine.evaluate(request("navigate", .navigateFile), grant: grant(.readSidebar))
        guard case .deny(let missing, _) = decision else {
            return XCTFail("an unheld dangerous verb is a denial, not a prompt: \(decision)")
        }
        XCTAssertEqual(missing, .navigateFile)
    }

    func testExecuteJavaScriptRequiresConfirmationWhenHeld() {
        let decision = engine.evaluate(request("execute_javascript", .executeScript), grant: grant(.executeScript))
        guard case .requireConfirmation = decision else {
            return XCTFail("execute:javascript is L3's, and holding it must buy a prompt, not a pass: \(decision)")
        }
    }

    func testExecuteJavaScriptIsDeniedWhenNotHeld() {
        let decision = engine.evaluate(request("execute_javascript", .executeScript), grant: grant(.readSidebar))
        guard case .deny(let missing, _) = decision else {
            return XCTFail("an unheld dangerous verb is a denial, not a prompt: \(decision)")
        }
        XCTAssertEqual(missing, .executeScript)
    }

    /// Exhaustive on purpose: no grant, however generous, may turn either verb into `.allow`. A
    /// regression here is the difference between "the user is asked" and "it just happened", so it is
    /// asserted across the widest grant that can exist rather than the narrowest.
    func testNoGrantOfAnySizeTurnsAnL3VerbIntoL3FreeAllowance() {
        let everyCapability = SessionGrant(capabilities: Set(SessionGrant.Capability.allCases), profileID: agentProfile, transport: .stdio)
        for capability in PolicyEngine.verbsNeedingConfirmation {
            for candidate in [everyCapability, SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)] {
                XCTAssertNotEqual(
                    engine.evaluate(request("dangerous_tool", capability), grant: candidate),
                    .allow,
                    "'\(capability.rawValue)' must never be allowed outright, whatever the grant holds"
                )
            }
        }
    }

    func testVerbsNeedingConfirmationAreExactlyTheTwoSection12Names() {
        XCTAssertEqual(
            PolicyEngine.verbsNeedingConfirmation, [.navigateFile, .executeScript],
            "this set is §12's L3 list; a third verb belongs here only when §12 says so, and a missing one is a verb that runs unasked"
        )
    }

    // MARK: Rule 5 — read:page exists for step 6

    func testReadPageIsAllowedWhenHeldAndDeniedWhenNotHeld() {
        XCTAssertEqual(
            engine.evaluate(request("get_page_text", .readPage), grant: grant(.readPage)),
            .allow,
            "read:page is a normal capability: held means allowed"
        )
        let decision = engine.evaluate(request("get_page_text", .readPage), grant: grant(.readSidebar))
        guard case .deny(let missing, _) = decision else {
            return XCTFail("read:page must be refused when it is not held: \(decision)")
        }
        XCTAssertEqual(missing, .readPage)
    }

    func testNoShippedToolRequiresReadPage() {
        for descriptor in ToolCatalog.readOnly {
            XCTAssertNotEqual(
                PolicyEngine.capability(forTool: descriptor.name), SessionGrant.Capability.readPage,
                "read:page is for step 6's page-content tools; gating a shipped model read behind it would deny the read for no security gain"
            )
        }
    }

    // MARK: Rule 6 — every tool maps to exactly one capability

    /// The table as the tests understand it, kept as a literal so a change to the engine's mapping
    /// fails here rather than passing silently. The whole point of the table is that the mapping is
    /// closed: a tool with no capability is a tool nothing authorizes, which is a tool that bypasses
    /// the boundary — so coverage is asserted against the catalogue itself, not against this list.
    private let expectedToolCapabilities: [String: SessionGrant.Capability] = [
        "list_windows": .readSidebar,
        "list_spaces": .readSidebar,
        "list_tabs": .readSidebar,
        "get_tab": .readSidebar,
        "get_active_context": .readSidebar,
        "list_profiles": .readSidebar,
        "search_history": .readSidebar,
        "list_downloads": .readSidebar,
        "capabilities": .readSidebar,
    ]

    func testEveryCatalogueToolMapsToExactlyOneCapability() {
        XCTAssertEqual(
            Set(expectedToolCapabilities.keys), Set(ToolCatalog.readOnly.map(\.name)),
            "the mapping and the catalogue must name the same tools; a mismatch means one of them grew a tool the other never heard of"
        )
        for descriptor in ToolCatalog.readOnly {
            let mapped = PolicyEngine.capability(forTool: descriptor.name)
            XCTAssertNotNil(
                mapped,
                "\(descriptor.name) has no capability, so nothing authorizes it — a tool with no capability is a tool that bypasses the boundary"
            )
            XCTAssertEqual(
                mapped, expectedToolCapabilities[descriptor.name],
                "\(descriptor.name) maps to the wrong capability, so the tool and the authority it needs have drifted apart"
            )
        }
    }

    /// The mapping's job is also to keep a read-only grant honest. If a read tool were mapped to an act
    /// capability, then reading would require authority to *change* something — and a read-only grant
    /// would have to hold it.
    func testEveryShippedToolMapsToAReadCapabilityNotAnActVerb() {
        for (tool, capability) in expectedToolCapabilities {
            XCTAssertTrue(
                capability == .readSidebar || capability == .readPage,
                "\(tool) is a read, so it must map to a read capability, not '\(capability.rawValue)'"
            )
        }
    }

    func testAnUnknownToolHasNoCapabilitySoNothingCanAuthorizeIt() {
        for unknown in ["open_tab", "execute_javascript", "get_page_text", ""] {
            XCTAssertNil(
                PolicyEngine.capability(forTool: unknown),
                "'\(unknown)' is not in the catalogue, so it must have no mapping — a made-up capability for an unknown tool is a hole"
            )
        }
    }

    /// Rule 6 is enforced at evaluation time, not left to the caller: a request whose stated capability
    /// disagrees with what the catalogue says the tool needs is refused, because a caller that could
    /// pick the capability would pick one it holds.
    func testACapabilityThatDisagreesWithTheToolsMappingIsRefused() {
        let decision = engine.evaluate(
            request("list_downloads", .download),
            grant: grant(.download, .readSidebar)
        )
        guard case .deny(let missing, let reason) = decision else {
            return XCTFail("a request pairing a tool with the wrong authority must be refused, not evaluated: \(decision)")
        }
        XCTAssertEqual(missing, .readSidebar, "the denial names the capability the tool actually needs")
        XCTAssertTrue(reason.contains("read:sidebar"), "and says so in the reason: \(reason)")
    }

    // MARK: The read-only session end to end

    func testTheReadOnlyGrantAllowsEveryShippedTool() {
        let readOnly = SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)
        for descriptor in ToolCatalog.readOnly {
            guard let capability = PolicyEngine.capability(forTool: descriptor.name) else {
                return XCTFail("\(descriptor.name) has no capability, so it cannot be evaluated at all")
            }
            XCTAssertEqual(
                engine.evaluate(request(descriptor.name, capability), grant: readOnly),
                .allow,
                "\(descriptor.name) must work for a read-only session; otherwise the default grant is broken and an agent will ask for more than it needs"
            )
        }
    }

    // MARK: The type has nowhere to put page content (S3)

    /// Structural, and deliberately so. The guarantee of S3 is not "we promise not to pass page text",
    /// it is "there is no field to pass it in", and the only way that stays true is if adding such a
    /// field fails a test. Reflection makes the shape itself the assertion.
    func testPolicyRequestHasNowhereToPutPageContent() {
        let shape = PolicyRequest(tool: "list_tabs", capability: .readSidebar)
        let fields = Set(Mirror(reflecting: shape).children.compactMap { $0.label })
        XCTAssertEqual(
            fields,
            ["tool", "capability", "targetProfileID", "targetURL", "opensMultipleTabs"],
            "the fields of a PolicyRequest are what the decision is allowed to see, so the set is part of the security argument, not an implementation detail"
        )
        for forbidden in ["content", "text", "title", "body", "metadata", "arguments", "payload", "dom", "html", "note", "provenance"] {
            XCTAssertFalse(
                fields.contains(forbidden),
                "a '\(forbidden)' field would let a page influence a decision about it, which is the attack S3 exists to exclude"
            )
        }
    }

    // MARK: Purity

    /// The engine is pure, and this is how a reviewer can tell without reading it: the same two
    /// arguments give the same answer a thousand times, and a brand-new engine agrees with the used
    /// one. Any hidden clock, counter or cache would show up as a disagreement here.
    func testEvaluateIsPureAndNeedsNoSetupForAThousandCalls() {
        let readOnly = SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)
        let allowed = request("list_tabs", .readSidebar)
        let denied = request("list_tabs", .readSidebar, profile: userProfile)

        let firstAllowed = engine.evaluate(allowed, grant: readOnly)
        let firstDenied = engine.evaluate(denied, grant: readOnly)
        for _ in 0..<1_000 {
            XCTAssertEqual(engine.evaluate(allowed, grant: readOnly), firstAllowed)
            XCTAssertEqual(engine.evaluate(denied, grant: readOnly), firstDenied)
        }
        XCTAssertEqual(PolicyEngine().evaluate(allowed, grant: readOnly), firstAllowed, "a fresh engine must agree — decisions cannot depend on history")
    }

    // MARK: Serialization (D2)

    func testAllowDecisionRoundTripsAndKeepsItsShape() throws {
        let data = try JSONEncoder().encode(PolicyDecision.allow)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["decision"] as? String, "allow", "the discriminator is the contract a non-Swift reader sees")
        XCTAssertEqual(object.count, 1, "an allow carries no reason and no missing capability")
        XCTAssertEqual(try JSONDecoder().decode(PolicyDecision.self, from: data), .allow)
    }

    func testDenyDecisionRoundTripsAndKeepsItsShape() throws {
        let decision = PolicyDecision.deny(missing: .executeScript, reason: "irreversible on the user's bank tab")
        let data = try JSONEncoder().encode(decision)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["decision"] as? String, "deny")
        XCTAssertEqual(object["missing"] as? String, "execute:javascript", "the exported decision names the capability by wire name")
        XCTAssertEqual(object["reason"] as? String, "irreversible on the user's bank tab")
        XCTAssertEqual(try JSONDecoder().decode(PolicyDecision.self, from: data), decision)
    }

    /// A confirmation must not be decodable as an allow. The two are the same JSON key with different
    /// values, so a reader that ignored the discriminator would be the failure this guards against.
    func testConfirmationDecisionRoundTripsAndIsNotAnAllow() throws {
        let decision = PolicyDecision.requireConfirmation(reason: "navigate:file is L3's")
        let data = try JSONEncoder().encode(decision)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["decision"] as? String, "requireConfirmation")
        XCTAssertNil(object["missing"], "a confirmation is not a denial, so it names no missing capability")
        XCTAssertEqual(object["reason"] as? String, "navigate:file is L3's")
        let decoded = try JSONDecoder().decode(PolicyDecision.self, from: data)
        XCTAssertEqual(decoded, decision)
        XCTAssertNotEqual(decoded, .allow, "a confirmation must never decode into a permission")
    }

    func testPolicyRequestRoundTripsThroughJSON() throws {
        let shape = PolicyRequest(
            tool: "list_tabs",
            capability: .readSidebar,
            targetProfileID: agentProfile,
            targetURL: URL(string: "file:///Users/me/secret.html"),
            opensMultipleTabs: true
        )
        let decoded = try JSONDecoder().decode(PolicyRequest.self, from: JSONEncoder().encode(shape))
        XCTAssertEqual(decoded, shape, "the decision input has to survive the wire so a decision can be replayed from what was recorded")
    }

    func testPolicyDenialRoundTripsThroughJSON() throws {
        let denial = PolicyDenial.denied(missing: .readPage, reason: "page content is not yours to read")
        let decoded = try JSONDecoder().decode(PolicyDenial.self, from: JSONEncoder().encode(denial))
        XCTAssertEqual(decoded, denial)
        XCTAssertEqual(
            try JSONDecoder().decode(PolicyDenial.self, from: JSONEncoder().encode(PolicyDenial.confirmationRequired(reason: "ask first"))),
            .confirmationRequired(reason: "ask first")
        )
    }
}
