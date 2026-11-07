import XCTest

@testable import AgentSurface

/// What a connection is offered is part of its authority.
///
/// A read-only socket that lists 59 verbs has told its client that 31 of them might work. The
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

    /// The saving is real and worth stating: 28 of 59 when this was written. Asserted as "materially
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
}
