import EngineBridge
import XCTest

@testable import AgentSurface

/// What a connection is offered is part of its authority.
///
/// A read-only socket that lists 60 verbs has told its client that 32 of them might work. The
/// enforcement refuses those calls anyway, so the cost is not a security hole — it is a caller
/// spending context on verbs that can only fail, and a client concluding the session can do more than
/// it can. The catalogue and the broker have to agree, and the only way to keep two things in
/// agreement is to derive one from the other.
final class AdvertisedCatalogueTests: XCTestCase {

    func testWritableConnectionSeesEverything() {
        XCTAssertEqual(ToolCatalog.advertised(readOnly: false).map(\.name), ToolCatalog.all.map(\.name))
    }

    /// The invariant: nothing advertised to a reader is something the broker would refuse for being
    /// mutating. Written as a property, not a list, so adding a tool cannot quietly break it.
    func testReaderIsNeverOfferedAMutatingTool() {
        let advertised = ToolCatalog.advertised(readOnly: true)
        XCTAssertFalse(advertised.isEmpty, "a reader must still be offered the reads")
        for tool in advertised {
            let capability = PolicyEngine.capability(forTool: tool.name)
            XCTAssertNotNil(capability, "\(tool.name) is advertised without a capability mapping")
            XCTAssertFalse(
                SessionGrant.mutating.contains(capability!),
                "\(tool.name) needs \(capability!) and is still advertised to a read-only connection"
            )
        }
    }

    /// And the other direction: nothing *callable* by a reader is withheld, because that would make
    /// the catalogue a smaller surface than the session it describes.
    func testReaderIsOfferedEveryToolItMayCall() {
        let advertised = Set(ToolCatalog.advertised(readOnly: true).map(\.name))
        let callable = ToolCatalog.all
            .filter { tool in
                guard let capability = PolicyEngine.capability(forTool: tool.name) else { return false }
                return !SessionGrant.mutating.contains(capability)
            }
            .map(\.name)
        XCTAssertEqual(advertised, Set(callable))
    }

    /// The saving is real and worth stating: 28 of 60 when this was written. Asserted as "materially
    /// smaller" rather than as that number, because the catalogue is allowed to grow — what it is not
    /// allowed to do is stop filtering.
    func testReaderCatalogueIsMateriallySmaller() {
        let reader = ToolCatalog.advertised(readOnly: true).count
        let full = ToolCatalog.all.count
        XCTAssertLessThan(reader, full - 10, "a reader is offered \(reader) of \(full); the filter is not biting")
    }

    /// `run` stays: its own capability is a read, and its steps are judged one at a time. Withholding
    /// it would remove the one verb that makes a read-only session efficient.
    func testReaderKeepsTheComposite() {
        XCTAssertTrue(ToolCatalog.advertised(readOnly: true).contains { $0.name == "run" })
    }

    // MARK: A grant, not a role

    /// The HTTP path rebuilds its list per request, so it can use the session's actual grant. What is
    /// hidden is only what the grant does not hold: `use:secret` is bought through
    /// `request_permission`, and until then `fill_secret` can only fail.
    func testGrantFilterHidesAnUnheldCapabilityAndRevealsItWhenGranted() {
        let profile = EngineProfileID(rawValue: "pf_http")
        let acting = SessionGrant.acting(profileID: profile, transport: .http)
        let names = Set(ToolCatalog.advertised(for: acting).map(\.name))
        XCTAssertTrue(names.contains("list_tabs"))
        XCTAssertTrue(names.contains("click"))
        XCTAssertFalse(names.contains("fill_secret"),
                       "an acting grant does not hold use:secret, so the tool cannot be called")

        let approved = SessionGrant(
            capabilities: acting.capabilities.union([.useSecret]),
            profileID: profile, transport: .http
        )
        XCTAssertTrue(ToolCatalog.advertised(for: approved).map(\.name).contains("fill_secret"),
                      "the approval must be visible in the next list")
    }

    /// The two filters must agree for the observer, or one of them is lying about the same session.
    func testGrantFilterMatchesTheReadOnlyFilterForAnObserver() {
        let observer = SessionGrant.observer(
            profileID: EngineProfileID(rawValue: "pf_http"), transport: .http
        )
        XCTAssertEqual(
            ToolCatalog.advertised(for: observer).map(\.name),
            ToolCatalog.advertised(readOnly: true).map(\.name)
        )
    }
}
