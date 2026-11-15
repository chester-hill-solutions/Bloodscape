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

    /// The read-only socket's grant (FIELD-NOTES-6 N5) is only useful if it is *provably* unable to
    /// change anything. This is the stop-condition from `.plan/read-only-client.md`: every tool whose
    /// capability is in ``SessionGrant/mutating`` must be refused before dispatch.
    func testObserverGrantCannotCallAnyMutatingTool() throws {
        let observer = SessionGrant.observer(profileID: agentProfile, transport: .stdio)
        var checked = 0

        for tool in ToolCatalog.all {
            let capability = try XCTUnwrap(
                PolicyEngine.capability(forTool: tool.name),
                "\(tool.name) declares no capability"
            )
            guard SessionGrant.mutating.contains(capability) else { continue }
            checked += 1
            let decision = engine.evaluate(
                request(tool.name, capability, profile: agentProfile), grant: observer
            )
            if case .allow = decision {
                XCTFail("the read-only observer was allowed to call \(tool.name)")
            }
        }

        XCTAssertGreaterThan(checked, 10, "the catalogue's mutating tools were not exercised")
    }

    func testObserverGrantStillAllowsTheReadsItExistsFor() throws {
        let observer = SessionGrant.observer(profileID: agentProfile, transport: .stdio)
        for name in ["list_tabs", "get_tab", "get_page_text", "list_frames", "get_field"] {
            let capability = try XCTUnwrap(PolicyEngine.capability(forTool: name))
            let decision = engine.evaluate(request(name, capability, profile: agentProfile), grant: observer)
            guard case .allow = decision else {
                XCTFail("the read-only observer was refused \(name)")
                continue
            }
        }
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
        let decision = engine.evaluate(request("open_tab", .actTabsOwn), grant: grant(.readSidebar))
        guard case .deny(let missing, let reason) = decision else {
            return XCTFail("a capability the grant does not hold must be denied, not allowed: \(decision)")
        }
        XCTAssertEqual(missing, .actTabsOwn, "the denial must name the capability that would have allowed the call")
        XCTAssertTrue(reason.contains("act:tabs(own)"), "the reason must name it too, or the caller cannot ask for it: \(reason)")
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
        let decision = engine.evaluate(
            request("navigate", .navigateFile, url: URL(string: "file:///Users/me/notes.html")),
            grant: grant(.navigateFile)
        )
        guard case .requireConfirmation(let reason) = decision else {
            return XCTFail("navigate:file is L3's, and holding it must buy a prompt, not a pass: \(decision)")
        }
        XCTAssertTrue(reason.contains("navigate:file"), "the prompt must say what it is asking about: \(reason)")
    }

    func testNavigateFileIsDeniedWhenNotHeld() {
        let decision = engine.evaluate(
            request("navigate", .navigateFile, url: URL(string: "file:///Users/me/notes.html")),
            grant: grant(.readSidebar)
        )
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

    /// `get_distilled_dom` is page *structure* — a page's own title, headings and page-chosen link
    /// targets — which is the same reach as `get_page_text` and needs the same authority, `read:page`.
    /// Mapping it to a tab capability would let a session that may *act on* its tabs read page contents,
    /// and mapping it to `read:sidebar` would let a model read reach page content. Neither is right.
    func testGetDistilledDOMMapsToReadPage() {
        XCTAssertEqual(
            PolicyEngine.capability(forTool: "get_distilled_dom"), .readPage,
            "a distilled read is page content, so it is gated by read:page exactly as get_page_text is"
        )
        XCTAssertEqual(
            engine.evaluate(request("get_distilled_dom", .readPage), grant: grant(.readPage)),
            .allow,
            "read:page is a normal capability: held means allowed"
        )
        let decision = engine.evaluate(request("get_distilled_dom", .readPage), grant: grant(.readSidebar))
        guard case .deny(let missing, _) = decision else {
            return XCTFail("a distilled read must be refused without read:page: \(decision)")
        }
        XCTAssertEqual(missing, .readPage)
    }

    /// A screenshot is the same reach as the text read: the page's own rendering, handed back instead of
    /// described. Pixels are not a lesser authority — they are the same untrusted surface — so the verb
    /// is `read:page`, and a session that may not read a page may not photograph it either.
    func testScreenshotMapsToReadPage() {
        XCTAssertEqual(
            PolicyEngine.capability(forTool: "screenshot"), .readPage,
            "a screenshot is page content, so it is gated by read:page exactly as the text read is"
        )
        XCTAssertEqual(
            engine.evaluate(request("screenshot", .readPage), grant: grant(.readPage)),
            .allow,
            "read:page is a normal capability: held means allowed"
        )
        let decision = engine.evaluate(request("screenshot", .readPage), grant: grant(.readSidebar))
        guard case .deny(let missing, _) = decision else {
            return XCTFail("a screenshot must be refused without read:page: \(decision)")
        }
        XCTAssertEqual(missing, .readPage)
    }

    /// `get_element_handles` is the page's own *elements* — their text, roles and layout — which is the
    /// same reach as the other two page reads and needs the same authority, `read:page`. Mapping it to a
    /// tab capability would let a session that may *act on* its tabs read page contents; mapping it to
    /// `read:sidebar` would let a model read reach page content. Neither is right. It is the raw material
    /// `click`/`type_text` will use, but *this* verb only reads, so it carries no acting authority.
    func testGetElementHandlesMapsToReadPage() {
        XCTAssertEqual(
            PolicyEngine.capability(forTool: "get_element_handles"), .readPage,
            "an addressable-element read is page content, so it is gated by read:page exactly as the other two reads are"
        )
        XCTAssertEqual(
            engine.evaluate(request("get_element_handles", .readPage), grant: grant(.readPage)),
            .allow,
            "read:page is a normal capability: held means allowed"
        )
        let decision = engine.evaluate(request("get_element_handles", .readPage), grant: grant(.readSidebar))
        guard case .deny(let missing, _) = decision else {
            return XCTFail("an element read must be refused without read:page: \(decision)")
        }
        XCTAssertEqual(missing, .readPage)
    }

    // MARK: The acting verbs — the first verbs that change the browser

    /// The fourteen acting verbs' mappings, kept as a literal so a drift in the engine fails here rather
    /// than passing silently. A tool whose capability is missing is a verb nothing authorizes, which is
    /// a verb that walks around the boundary; a tool mapped to the wrong capability is a verb and its
    /// authority drifted apart. This is the same contract as ``expectedToolCapabilities``, applied to
    /// the verbs that change the browser (and the three that talk to the person) instead of the ones
    /// that read it — and, like that one, closure is asserted against the catalogue itself, not against
    /// this list.
    private let expectedActingToolCapabilities: [String: SessionGrant.Capability] = [
        "open_tab": .actTabsOwn,
        "open_split": .actTabsOwn,
        "close_split": .actTabsOwn,
        "navigate": .actTabsOwn,
        "close_tab": .actTabsOwn,
        "close_tabs": .actTabsOwn,
        "pin_tab": .actTabsOwn,
        "move_tab": .actTabsOwn,
        "reload": .actTabsOwn,
        "stop": .actTabsOwn,
        "go_back": .actTabsOwn,
        "go_forward": .actTabsOwn,
        "set_zoom": .actTabsOwn,
        "set_pane_width": .actTabsOwn,
        "cycle_pane_width": .actTabsOwn,
        "restore_last_closed": .actTabsOwn,
        "get_page_text": .readPage,
        // Console output is the page's own script output, read without touching it.
        "get_console": .readPage,
        // Pixels are the same reach as text: the page's own rendering, handed back instead of
        // described. Not a lesser authority, and not an acting one.
        "screenshot": .readPage,
        "get_distilled_dom": .readPage,
        "get_dom_outline": .readPage,
        "get_element_handles": .readPage,
        // The row-aware table read: the page's own headers, cells and spans, read without touching it.
        // Same reach as the other page reads, so `read:page` and not an acting capability.
        "read_table": .readPage,
        // The literal page search: the snippets are the page's own words, read without touching the
        // page. Its file form writes this session's own scratch copy of what it was already allowed to
        // read, so it is the same reach — not an acting capability.
        "grep_page": .readPage,
        "get_field": .readPage,
        "get_dialog": .readPage,
        "get_surfaces": .readPage,
        "list_frames": .readPage,
        "element_at_point": .readPage,
        "wait_for_selector": .readPage,
        // The postback waits are the same reach as the selector wait: ask the page repeatedly
        // what it is doing, act on nothing. `read:page`, like `wait_for_selector`.
        "wait_for_content_quiet": .readPage,
        "wait_for_rows": .readPage,
        "click": .actPage,
        "type_text": .actPage,
        "set_field": .actPage,
        // The conversation verbs. One capability for all three: asking the person, asking for a
        // capability, and saying what you are doing are one reach — talking to the person — and none
        // of them touches the browser.
        "ask_user": .askUser,
        "request_permission": .askUser,
        "report_activity": .askUser,
        // The run executor. Deliberately the **weakest** capability (DEC-25): `run` itself changes
        // nothing, and every step's own requirement is judged separately before any step
        // dispatches, so a stronger mapping would only deny a bare `run` for powers it does not
        // use — and a weaker one is what makes escalation through a run structurally impossible.
        "run": .readSidebar,
    ]

    func testEveryActingToolMapsToExactlyOneCapability() {
        // **Every advertised verb must be mapped** — that is the direction that matters, and it is the
        // direction in which a mistake is dangerous: an advertised verb with no capability would be
        // authorized by omission. The reverse is deliberately allowed, because a mapping may cover a
        // verb that is not yet advertised (that is where `get_page_text` sits until its read path
        // lands), and asserting equality would make finishing that verb look like a regression.
        XCTAssertTrue(
            Set(ToolCatalog.acting.map(\.name)).isSubset(of: Set(expectedActingToolCapabilities.keys)),
            "an advertised acting verb has no capability mapping, so nothing authorizes it"
        )
        for descriptor in ToolCatalog.acting {
            let mapped = PolicyEngine.capability(forTool: descriptor.name)
            XCTAssertNotNil(
                mapped,
                "\(descriptor.name) has no capability, so nothing authorizes a verb that changes the browser"
            )
            XCTAssertEqual(
                mapped, expectedActingToolCapabilities[descriptor.name],
                "\(descriptor.name) maps to the wrong capability, so the verb and the authority it needs have drifted apart"
            )
        }
    }

    /// The five tab verbs all need `act:tabs(own)`, and `navigate`'s *base* mapping is that too — its
    /// `file:` exception is a property of a call, not of the tool row (see ``requiredCapability``).
    func testTheTabVerbsAllRequireTheOwnTabCapability() {
        for tool in ["open_tab", "navigate", "close_tab", "pin_tab", "move_tab",
                     "reload", "stop", "go_back", "go_forward", "set_zoom",
                     "set_pane_width", "restore_last_closed"] {
            XCTAssertEqual(PolicyEngine.capability(forTool: tool), .actTabsOwn)
        }
    }

    /// The two **page-acting** verbs need `act:page`, a different authority from the tab verbs': changing
    /// which tab exists is not the same reach as driving the page inside one. Mapping either to
    /// `act:tabs(own)` would let a session that may open and close tabs also drive pages, and mapping
    /// either to `read:page` would let a read reach the page's controls — neither is right, and both are
    /// asserted rather than assumed.
    func testThePageActingVerbsRequireThePageCapability() {
        for tool in ["click", "type_text"] {
            XCTAssertEqual(
                PolicyEngine.capability(forTool: tool), .actPage,
                "\(tool) drives the page inside a tab, so it is gated by act:page and not by a tab authority"
            )
            XCTAssertEqual(
                engine.evaluate(request(tool, .actPage), grant: grant(.actPage)),
                .allow,
                "act:page is a normal capability: held means allowed"
            )
            let decision = engine.evaluate(request(tool, .actPage), grant: grant(.actTabsOwn))
            guard case .deny(let missing, _) = decision else {
                return XCTFail("\(tool) must be refused without act:page: \(decision)")
            }
            XCTAssertEqual(missing, .actPage, "the denial names the capability that would allow it")
        }
    }

    // MARK: The navigate scheme rule — the subtle part of the contract

    /// An ordinary web navigation is just `act:tabs(own)`, and a session that may act on its own tabs
    /// must be able to make one.
    func testAnHTTPSNavigateIsAllowedForASessionHoldingTheTabCapability() {
        XCTAssertEqual(
            engine.evaluate(
                request("navigate", .actTabsOwn, url: URL(string: "https://example.com/read")),
                grant: SessionGrant.acting(profileID: agentProfile, transport: .stdio)
            ),
            .allow,
            "an https: navigation is act:tabs(own); gating it behind navigate:file would deny every normal navigation"
        )
    }

    /// A `file:` navigation is L3's `navigate:file`, so a read-only session — which holds neither the
    /// file capability nor any tab capability — is refused outright, not offered a prompt.
    func testAFileNavigateIsDeniedWithoutTheFileCapability() {
        let decision = engine.evaluate(
            request("navigate", .navigateFile, url: URL(string: "file:///Users/me/notes.html")),
            grant: SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)
        )
        guard case .deny(let missing, let reason) = decision else {
            return XCTFail("a file: navigation needs navigate:file; without it the call must be a denial, not \(decision)")
        }
        XCTAssertEqual(missing, .navigateFile)
        XCTAssertTrue(reason.contains("navigate:file"), "the denial must name the capability that would allow it: \(reason)")
    }

    /// The scheme rule is enforced at rule 6, not left to the caller: declaring the tab capability does
    /// **not** buy a file navigation, because the engine resolves the requirement from the URL itself.
    /// If this ever returns `.allow`, an acting session could reach the local filesystem by lying about
    /// which capability the call needs.
    /// The same rule, for the *other* tool that carries a URL.
    ///
    /// This is a regression test for a hole that survived review and every unit test and was found by
    /// calling the tool: the rule named `navigate`, so `open_tab` to `file:///etc/hosts` was **allowed**
    /// while `navigate` to the same kind of URL was denied. The lesson the test encodes is that the
    /// requirement belongs to the *destination*, so adding a URL-taking verb must not add a way past it.
    func testOpenTabToAFileURLIsAlsoDenied() {
        let decision = engine.evaluate(
            request("open_tab", .actTabsOwn, url: URL(string: "file:///etc/hosts")),
            grant: SessionGrant.acting(profileID: agentProfile, transport: .stdio)
        )
        guard case .deny(let missing, _) = decision else {
            return XCTFail("opening a local file is the same reach as navigating to one: \(decision)")
        }
        XCTAssertEqual(missing, .navigateFile)
    }

    /// And an ordinary web `open_tab` is still allowed, so the rule above is not simply refusing.
    func testOpenTabToAnHTTPSURLIsAllowed() {
        XCTAssertEqual(
            engine.evaluate(
                request("open_tab", .actTabsOwn, url: URL(string: "https://example.com")),
                grant: SessionGrant.acting(profileID: agentProfile, transport: .stdio)
            ),
            .allow
        )
    }

    func testDeclaringTheTabCapabilityDoesNotAuthorizeAFileNavigate() {
        let decision = engine.evaluate(
            request("navigate", .actTabsOwn, url: URL(string: "file:///Users/me/notes.html")),
            grant: SessionGrant.acting(profileID: agentProfile, transport: .stdio)
        )
        guard case .deny(let missing, let reason) = decision else {
            return XCTFail("a file: target resolves to navigate:file whatever the caller declared: \(decision)")
        }
        XCTAssertEqual(missing, .navigateFile)
        XCTAssertTrue(reason.contains("navigate:file"), "the denial names the resolved requirement: \(reason)")
    }

    /// With `navigate:file` actually held, the best a grant buys is a prompt — never a pass.
    func testAFileNavigateAsksTheUserWhenTheFileCapabilityIsHeld() {
        let decision = engine.evaluate(
            request("navigate", .navigateFile, url: URL(string: "file:///Users/me/notes.html")),
            grant: grant(.navigateFile)
        )
        guard case .requireConfirmation = decision else {
            return XCTFail("navigate:file is L3's; holding it must never be an allow: \(decision)")
        }
    }

    /// The `file:` rule keys on the scheme, and `URL` does not promise to lowercase it, so `FILE:` must
    /// resolve the same way as `file:` — a case mismatch must not be a way around the stricter check.
    func testTheFileSchemeRuleIsCaseInsensitive() {
        let decision = engine.evaluate(
            request("navigate", .actTabsOwn, url: URL(string: "FILE:///Users/me/notes.html")),
            grant: SessionGrant.acting(profileID: agentProfile, transport: .stdio)
        )
        guard case .deny(let missing, _) = decision else {
            return XCTFail("'FILE:' is the same scheme as 'file:' and must not be an allow for an acting session: \(decision)")
        }
        XCTAssertEqual(missing, .navigateFile)
    }

    /// An end-to-end pass over the acting grant: every one of the fourteen verbs it is minted for is
    /// allowed, with a normal URL for `navigate`. This is the mirror of
    /// ``testTheReadOnlyGrantAllowsEveryShippedTool`` for the verbs that change the browser and the
    /// three that talk to the person.
    func testTheActingGrantAllowsEveryActingVerbItCovers() {
        let acting = SessionGrant.acting(profileID: agentProfile, transport: .stdio)
        let calls: [(tool: String, capability: SessionGrant.Capability, url: URL?)] = [
            ("open_tab", .actTabsOwn, nil),
            ("navigate", .actTabsOwn, URL(string: "https://example.com/read")),
            ("close_tab", .actTabsOwn, nil),
            ("pin_tab", .actTabsOwn, nil),
            ("move_tab", .actTabsOwn, nil),
            ("get_page_text", .readPage, nil),
            ("get_distilled_dom", .readPage, nil),
            ("get_element_handles", .readPage, nil),
            ("click", .actPage, nil),
            ("type_text", .actPage, nil),
            ("ask_user", .askUser, nil),
            ("request_permission", .askUser, nil),
            ("report_activity", .askUser, nil),
            // The executor maps to the weakest capability, so every grant that can read the
            // sidebar can call it — the steps inside carry their own requirements.
            ("run", .readSidebar, nil),
        ]
        for call in calls {
            XCTAssertEqual(
                engine.evaluate(request(call.tool, call.capability, url: call.url), grant: acting),
                .allow,
                "\(call.tool) is one of the fourteen the acting grant is minted for, so it must work without further escalation"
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
        "wait_for_navigation": .readSidebar,
        "wait_for_load_state": .readSidebar,
        "capabilities": .readSidebar,
        "get_journal": .readSidebar,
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
        for unknown in ["launch_missiles", "not_a_tool", ""] {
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
            request("list_downloads", .actPage),
            grant: grant(.actPage, .readSidebar)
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
