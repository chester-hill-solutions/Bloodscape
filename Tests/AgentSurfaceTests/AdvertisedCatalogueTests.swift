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

    // MARK: The slim profile (#18)

    /// `full` is the default and this surface's behaviour is unchanged. Asserted by name order, not
    /// just by set, so reordering the catalogue cannot slip in with the profile work.
    func testFullIsTheDefaultAndKeepsEveryToolInOrder() {
        XCTAssertEqual(ToolCatalog.advertised(readOnly: false, profile: .full).map(\.name),
                       ToolCatalog.all.map(\.name))
        XCTAssertEqual(ToolCatalog.advertised(readOnly: false).map(\.name),
                       ToolCatalog.all.map(\.name),
                       "the default must remain the full catalogue")
    }

    /// Ten verbs, and the count is a deliberate edit: the profile is a product decision, not a
    /// filter that can quietly grow as tools are added.
    func testSlimKeepsExactlyTheCoreLoop() {
        let slim = ToolCatalog.advertised(readOnly: false, profile: .slim)
        XCTAssertEqual(slim.count, 10)
        XCTAssertEqual(Set(slim.map(\.name)), ToolCatalog.slimNames)
    }

    /// The set is written by hand, so it can go stale. Every name has to be a real descriptor.
    func testEverySlimNameIsARealTool() {
        let all = Set(ToolCatalog.all.map(\.name))
        for name in ToolCatalog.slimNames {
            XCTAssertTrue(all.contains(name), "\(name) has no descriptor; the profile is stale")
        }
    }

    /// The saving is the point: the slim list is a strict subset and materially smaller, not a
    /// relabelling of the same list.
    func testSlimIsAStrictSubsetAndMateriallySmaller() {
        let slim = Set(ToolCatalog.advertised(readOnly: false, profile: .slim).map(\.name))
        let full = Set(ToolCatalog.all.map(\.name))
        XCTAssertTrue(slim.isSubset(of: full))
        XCTAssertLessThan(slim.count * 2, full.count,
                          "\(slim.count) of \(full.count) is not a slim profile")
    }

    /// A profile narrows a grant and never widens it. The intersection is the contract: a verb the
    /// grant would refuse can never appear because the profile asked for it.
    func testProfileOnlyNarrowsAGrantNeverWidensIt() {
        let grant = SessionGrant.acting(profileID: EngineProfileID.mint(), transport: .stdio)
        let full = Set(ToolCatalog.advertised(for: grant).map(\.name))
        let slim = Set(ToolCatalog.advertised(for: grant, profile: .slim).map(\.name))
        XCTAssertEqual(slim, ToolCatalog.slimNames.intersection(full))
    }

    /// The intersection with a reader is the five reads in the slim set. The acts drop out because
    /// the reader grant refuses them, not because the profile lists them differently.
    func testSlimReaderGetsOnlyTheSlimReads() {
        let reader = ToolCatalog.advertised(readOnly: true, profile: .slim)
        XCTAssertEqual(Set(reader.map(\.name)), [
            "list_tabs", "get_page_text", "get_element_handles",
            "wait_for_load_state", "wait_for_navigation",
        ])
        for tool in reader {
            let capability = PolicyEngine.capability(forTool: tool.name)
            XCTAssertNotNil(capability)
            XCTAssertFalse(SessionGrant.mutating.contains(capability!),
                           "\(tool.name) is mutating and was advertised to a reader")
        }
    }

    /// The opt-in is exact. A typo must fail closed to the full catalogue rather than changing what
    /// every agent is offered because of a spelling mistake.
    func testOnlyTheExactValueOptsIn() {
        XCTAssertEqual(ToolCatalog.CatalogueProfile.resolve(environment: "slim"), .slim)
        for value in [nil, "", "SLIM", "Slim", "slim ", "reduced", "full"] {
            XCTAssertEqual(ToolCatalog.CatalogueProfile.resolve(environment: value), .full,
                           "\(String(describing: value)) must not opt in")
        }
    }

    func testTheDefaultConfigurationIsTheFullProfile() {
        let configuration = AgentSurfaceHost.Configuration(
            supportDirectory: URL(fileURLWithPath: "/tmp/crab-slim-test")
        )
        XCTAssertEqual(configuration.catalogueProfile, .full)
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

    // MARK: The upload capability

    /// The tool is visible only to a grant that holds `upload:file`. The acting grant deliberately
    /// does not, so an agent must ask the person; a grant that holds it sees the verb.
    func testUploadIsAdvertisedOnlyWhenTheGrantHoldsIt() {
        let profile = EngineProfileID(rawValue: "pf_upload")
        let acting = SessionGrant.acting(profileID: profile, transport: .stdio)
        XCTAssertFalse(ToolCatalog.advertised(for: acting).contains { $0.name == "upload_file" })

        let withUpload = SessionGrant(
            capabilities: acting.capabilities.union([.uploadFile]),
            profileID: profile, transport: .stdio
        )
        XCTAssertTrue(ToolCatalog.advertised(for: withUpload).contains { $0.name == "upload_file" })
    }

    func testUploadIsMutatingAndRequestable() {
        XCTAssertTrue(SessionGrant.mutating.contains(.uploadFile))
        XCTAssertTrue(SessionGrant.Capability.uploadFile.isRequestable)
        XCTAssertEqual(SessionGrant.Capability.uploadFile.rawValue, "upload:file")
        XCTAssertEqual(PolicyEngine.capability(forTool: "upload_file"), .uploadFile)
        XCTAssertFalse(SessionGrant.acting(profileID: .mint(), transport: .stdio).permits(.uploadFile))
    }
}
