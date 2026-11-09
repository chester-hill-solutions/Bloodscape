import EngineBridge
import XCTest

@testable import AgentSurface

/// A grant is small, and that is the point: the less there is to it, the less there is to get wrong.
/// What these tests pin is not the arithmetic but the two things a caller relies on — that the wire
/// names are stable (they are shown to a user and written to an audit record) and that the read-only
/// grant is *actually* minimal, because "read-only" is a promise to a person, not a label.
final class SessionGrantTests: XCTestCase {

    private let agentProfile = EngineProfileID(rawValue: "pf_agent")

    // MARK: Wire names

    /// The raw values leave the process: a user approves a list of them, `capabilities` reports them,
    /// and an audit entry names them. A renamed case would silently change what a session was approved
    /// for after the fact, so the spelling is asserted rather than trusted.
    func testCapabilityRawValuesAreTheStableWireNames() {
        let expected: [SessionGrant.Capability: String] = [
            .readSidebar: "read:sidebar",
            .readPage: "read:page",
            .actTabsOwn: "act:tabs(own)",
            .actPage: "act:page",
            .askUser: "ask:user",
            .actProfile: "act:profile",
            .navigateFile: "navigate:file",
            .executeScript: "execute:javascript",
            .useSecret: "use:secret",
            .uploadFile: "upload:file",
        ]
        XCTAssertEqual(
            SessionGrant.Capability.allCases.count, expected.count,
            "a case added without a wire name, or a name listed twice, changes the vocabulary a user approves"
        )
        for (capability, wireName) in expected {
            XCTAssertEqual(capability.rawValue, wireName, "the wire name of \(capability) is part of the contract")
        }
    }

    func testACapabilityEncodesAsItsWireName() throws {
        let encoded = try JSONEncoder().encode(SessionGrant.Capability.executeScript)
        XCTAssertEqual(
            String(decoding: encoded, as: UTF8.self), "\"execute:javascript\"",
            "a capability must reach a non-Swift client as the name it was granted under"
        )
    }

    func testTransportRawValuesAreStable() {
        XCTAssertEqual(SessionGrant.Transport.stdio.rawValue, "stdio")
        XCTAssertEqual(SessionGrant.Transport.http.rawValue, "http")
    }

    // MARK: The least a session can hold

    /// "Read-only" has to mean nothing dangerous is in there, and the failure this guards is a
    /// convenience capability added to the factory one day and never noticed: a read-only grant holding
    /// `act:profile` is a read-only grant that can reach the user's own profile.
    func testReadOnlyHoldsExactlyTheBrowserModelReadAndNothingDangerous() {
        let grant = SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)

        XCTAssertEqual(grant.capabilities, [.readSidebar], "the read-only grant is one capability, not a pile")
        XCTAssertEqual(grant.profileID, agentProfile, "a read-only grant is still bound to the profile it was minted for")
        XCTAssertEqual(grant.transport, .stdio)

        for capability in SessionGrant.Capability.allCases where capability != .readSidebar {
            XCTAssertFalse(
                grant.permits(capability),
                "a read-only session must not hold '\(capability.rawValue)'; holding it would be authority the user never approved"
            )
        }
    }

    func testPermitsAnswersOnlyForCapabilitiesActuallyHeld() {
        let grant = SessionGrant(capabilities: [.readSidebar, .readPage], profileID: agentProfile, transport: .http)
        XCTAssertTrue(grant.permits(.readSidebar))
        XCTAssertTrue(grant.permits(.readPage))
        XCTAssertFalse(grant.permits(.actProfile), "a capability that was not granted must not be implied by one that was")
        XCTAssertFalse(grant.permits(.executeScript))
    }

    func testAnEmptyGrantPermitsNothing() {
        let grant = SessionGrant(capabilities: [], profileID: agentProfile, transport: .stdio)
        for capability in SessionGrant.Capability.allCases {
            XCTAssertFalse(grant.permits(capability), "'\(capability.rawValue)' cannot be held by a grant that holds nothing")
        }
    }

    // MARK: The first grant that can change the browser

    /// `acting` is the first grant that is not read-only, and this test's job is to keep it from
    /// quietly becoming a superset of everything. It holds exactly the capabilities the acting verbs
    /// need — the tab verbs, the three page reads, the page-acting verbs, and the conversation verbs —
    /// and every authority that would let a session touch the user's own tabs, the user's profile or
    /// the machine is absent, and each absence is a thing the user never approved.
    func testActingHoldsTheOwnTabAndPageCapabilitiesAndNothingDangerous() {
        let grant = SessionGrant.acting(profileID: agentProfile, transport: .stdio)

        XCTAssertEqual(
            grant.capabilities, [.readSidebar, .readPage, .actTabsOwn, .actPage, .askUser],
            "acting is a superset of read-only that adds only the capabilities the acting and conversation verbs need"
        )
        XCTAssertEqual(grant.profileID, agentProfile, "an acting grant is still bound to the profile it was minted for")
        XCTAssertEqual(grant.transport, .stdio)

        let intended: Set<SessionGrant.Capability> = [.readSidebar, .readPage, .actTabsOwn, .actPage, .askUser]
        for capability in SessionGrant.Capability.allCases where !intended.contains(capability) {
            XCTAssertFalse(
                grant.permits(capability),
                "an acting session must not hold '\(capability.rawValue)'; it is authority the user did not approve by letting the agent act"
            )
        }
    }

    /// The reserved one-shot CLI slot (DEC-28 / WS-U1) adds a *slot*, never a capability: the
    /// confirmed `crab exec` session runs under the same `acting` grant as any other writer, and
    /// `AgentSurfaceHost.sessionGrant` takes no reserved-slot parameter — that absence is the
    /// assertion. This test is the tripwire for E1: widen the grant for the reservation and it
    /// fails, because the factories stop matching the pinned set above.
    func testTheReservedSlotConfersNoCapabilityBeyondActing() {
        let reserved = SessionGrant.acting(profileID: agentProfile, transport: .stdio)
        let ordinary = SessionGrant.acting(profileID: agentProfile, transport: .stdio)
        XCTAssertEqual(
            reserved.capabilities, ordinary.capabilities,
            "a reserved-slot session holds exactly the acting grant"
        )
        XCTAssertEqual(
            Set(reserved.capabilities.map(\.rawValue)),
            ["read:sidebar", "read:page", "act:tabs(own)", "act:page", "ask:user"],
            "the wire names a person approves are unchanged by the reservation"
        )
    }

    /// `isReadOnly` is the truth `capabilities` reports, so it has to mean exactly "holds no capability
    /// that can change anything". The failure it guards is the one that shipped: the field was hardcoded
    /// `true` while the surface could already act.
    func testIsReadOnlyIsTrueOnlyWhenNoMutatingCapabilityIsHeld() {
        XCTAssertTrue(SessionGrant.readOnly(profileID: agentProfile, transport: .stdio).isReadOnly)
        XCTAssertFalse(SessionGrant.acting(profileID: agentProfile, transport: .stdio).isReadOnly)

        // The two page reads on their own are still read-only: `mutating` is their complement.
        let reads = SessionGrant(capabilities: [.readSidebar, .readPage], profileID: agentProfile, transport: .http)
        XCTAssertTrue(reads.isReadOnly)

        // Every mutating capability, held alone, makes the grant non-read-only.
        for capability in SessionGrant.mutating {
            let grant = SessionGrant(capabilities: [capability], profileID: agentProfile, transport: .stdio)
            XCTAssertFalse(grant.isReadOnly, "'\(capability.rawValue)' changes something, so a grant holding it is not read-only")
        }

        // And every capability is classified: an unclassified one would silently default to "read",
        // which is the dangerous direction to be wrong in.
        XCTAssertEqual(
            SessionGrant.mutating.union([.readSidebar, .readPage]), Set(SessionGrant.Capability.allCases),
            "every capability must be a read or be in `mutating`"
        )
    }

    /// `act:page` drives the page inside a tab the session already owns, so its reach is bounded by the
    /// same `(own)` scope `act:tabs(own)` draws: holding it widens *what* a session may do to its own page,
    /// not *whose* pages it can reach. This pins that it is in the default acting grant and that holding it
    /// did not smuggle in any of the capabilities that would reach beyond the session's own space.
    func testActingHoldsThePageCapabilityWithoutWideningTheTabScope() {
        let grant = SessionGrant.acting(profileID: agentProfile, transport: .stdio)

        XCTAssertTrue(grant.permits(.actPage), "click and type_text need act:page, so the default acting grant must hold it")
        XCTAssertNil(
            SessionGrant.Capability(rawValue: "act:tabs(any)"),
            "there is no capability for the user's own tabs: reach is a second layer the grant cannot buy"
        )
        XCTAssertFalse(grant.permits(.actProfile), "driving a page in one's own tab is not a way to reach the user's profile")
        XCTAssertFalse(grant.permits(.executeScript), "act:page is not a licence to run arbitrary script in the page")
        XCTAssertFalse(grant.permits(.navigateFile), "a page action is not a file navigation")
    }

    /// The promise ``readOnly`` makes must survive the arrival of a grant that acts: if the old factory
    /// grew an acting capability, every read-only session that already exists would silently gain the
    /// ability to change the browser.
    func testReadOnlyDidNotGrowAnActingCapability() {
        let readOnly = SessionGrant.readOnly(profileID: agentProfile, transport: .stdio)
        XCTAssertFalse(readOnly.permits(.actTabsOwn), "read-only must not gain the authority to change a tab")
        XCTAssertFalse(readOnly.permits(.readPage), "read-only is the browser model read, not page content")
        XCTAssertFalse(readOnly.permits(.navigateFile), "a file navigation is L3's and is not part of read-only")
    }

    // MARK: Serialization

    func testGrantRoundTripsThroughJSON() throws {
        let grant = SessionGrant(capabilities: [.readSidebar, .actTabsOwn], profileID: agentProfile, transport: .http)
        let decoded = try JSONDecoder().decode(SessionGrant.self, from: JSONEncoder().encode(grant))
        XCTAssertEqual(decoded, grant, "a grant that does not survive the wire cannot be what the decision was made against")
    }

    func testGrantNamesItsCapabilitiesAndProfileOnTheWire() throws {
        let grant = SessionGrant.readOnly(profileID: agentProfile, transport: .http)
        let json = String(decoding: try JSONEncoder().encode(grant), as: UTF8.self)
        XCTAssertTrue(json.contains("\"read:sidebar\""), "the grant must carry its capability by wire name, not by ordinal: \(json)")
        XCTAssertTrue(json.contains("\"pf_agent\""), "the bound profile must be on the wire too: \(json)")
        XCTAssertTrue(json.contains("\"http\""), "the transport decides how exposed a session is, so it travels with the grant: \(json)")
    }

    /// Failing *closed* on an unknown capability is the whole reason this is tested: a grant that
    /// decoded a capability it does not understand as "no capability" would be a silent downgrade, and
    /// one that ignored the unknown entry would be a silent widening. Neither is acceptable, so the
    /// decode must fail instead.
    func testAGrantNamingACapabilityThatDoesNotExistFailsToDecode() {
        let json = #"{"capabilities":["read:sidebar","act:root"],"profileID":{"rawValue":"pf_agent"},"transport":"stdio"}"#
        XCTAssertThrowsError(
            try JSONDecoder().decode(SessionGrant.self, from: Data(json.utf8)),
            "an unrecognised capability must be an error, never quietly dropped"
        )
    }

    // MARK: The vocabulary is only what a call can read

    /// A capability that no call reads is a promise with nothing behind it. The removed reach names
    /// (`act:tabs(any)`, `act:spaces`, `download`, `net:local`) are no longer in the vocabulary at all,
    /// so an approval for one is an unknown value rather than a widening.
    func testReachCapabilitiesWithNoReaderAreNotInTheVocabulary() {
        for removed in ["act:tabs(any)", "act:spaces", "download", "net:local"] {
            XCTAssertNil(
                SessionGrant.Capability(rawValue: removed),
                "'\(removed)' must not be approvable; nothing on this surface reads it"
            )
        }
    }

    /// Every requestable capability must change a decision somewhere: it gates a catalogue tool, or it
    /// gates a call by destination (`navigate:file`). A requestable capability with no reader is the
    /// failure this test exists to stop coming back.
    func testEveryRequestableCapabilityHasAReader() {
        let toolCapabilities = Set(
            ToolCatalog.all.compactMap { PolicyEngine.capability(forTool: $0.name) }
        )
        for capability in SessionGrant.Capability.allCases where capability.isRequestable {
            if capability == .navigateFile { continue } // read by `requiredCapability` for a file: URL
            XCTAssertTrue(
                toolCapabilities.contains(capability),
                "'\(capability.rawValue)' is requestable but no tool or call reads it"
            )
        }
    }

    /// The two refusal labels are the only non-requestable names, and neither is something a tool
    /// requires. `act:profile` explains why a cross-profile call is refused; `execute:javascript`
    /// names the authority this surface does not offer. Holding either changes nothing.
    func testOnlyTheRefusalLabelsAreNotRequestable() {
        let labels = Set(SessionGrant.Capability.allCases.filter { !$0.isRequestable })
        XCTAssertEqual(labels, [.actProfile, .executeScript])
        let toolCapabilities = Set(
            ToolCatalog.all.compactMap { PolicyEngine.capability(forTool: $0.name) }
        )
        for label in labels {
            XCTAssertFalse(
                toolCapabilities.contains(label),
                "'\(label.rawValue)' is a refusal label, so no tool may require it"
            )
        }
    }

    /// `request_permission` must not ask the person to approve theatre. The catalogue refuses a
    /// non-requestable name before the person is ever shown a card.
    func testRequestPermissionRefusesARefusalLabel() {
        for label in ["act:profile", "execute:javascript"] {
            let result = ToolCatalog.validate("request_permission", arguments: ["capability": label])
            guard case .failure(.notOffered("capability", label)) = result else {
                return XCTFail("'\(label)' must be refused as not offered, got \(result)")
            }
        }
        // An unknown name is still a typo, not a refused authority.
        let unknown = ToolCatalog.validate("request_permission", arguments: ["capability": "act:tabs(any)"])
        guard case .failure(.unknownValue("capability", "act:tabs(any)")) = unknown else {
            return XCTFail("a removed capability must read as unknown, got \(unknown)")
        }
    }
}
