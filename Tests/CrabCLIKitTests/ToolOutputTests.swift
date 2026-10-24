import XCTest

@testable import CrabCLIKit

final class ToolOutputTests: XCTestCase {

    private let envelope = #"{"tool":"get_tab","provenance":"pageContent","data":"{\"id\":\"si_1\",\"title\":\"A page\"}","note":"Read the whole page."}"#

    func testPayloadIsTheDataFieldPrettyPrinted() {
        let payload = ToolOutput.payload(from: envelope)

        XCTAssertTrue(payload.contains("\"id\""), "the envelope is unwrapped, not printed")
        XCTAssertTrue(payload.contains("si_1"))
        XCTAssertTrue(payload.contains("A page"))
        XCTAssertFalse(payload.contains("\"tool\""), "the envelope itself must not leak into the payload")
    }

    func testNoteAndProvenanceAreReadFromTheEnvelope() {
        XCTAssertEqual(ToolOutput.note(from: envelope), "Read the whole page.")
        XCTAssertEqual(ToolOutput.provenance(from: envelope), "pageContent")
    }

    /// A tool-level error is plain text, not an envelope. The CLI must print it rather than nothing.
    func testNonEnvelopeTextFallsBackToItself() {
        XCTAssertEqual(ToolOutput.payload(from: "Unknown tool: nope"), "Unknown tool: nope")
        XCTAssertNil(ToolOutput.note(from: "Unknown tool: nope"))
        XCTAssertNil(ToolOutput.provenance(from: "Unknown tool: nope"))
    }

    func testMissingNoteIsNilRatherThanEmpty() {
        let text = #"{"tool":"list_spaces","provenance":"appState","data":"{}"}"#
        XCTAssertNil(ToolOutput.note(from: text))
    }
}
