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
            .actTabsAny: "act:tabs(any)",
            .actSpaces: "act:spaces",
            .actProfile: "act:profile",
            .navigateFile: "navigate:file",
            .executeScript: "execute:javascript",
            .download: "download",
            .netLocal: "net:local",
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
}
