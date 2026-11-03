import XCTest

@testable import CrabCLIKit

final class ToolOutputTests: XCTestCase {

    private let envelope = #"{"tool":"get_tab","provenance":"pageContent","data":"{\"id\":\"si_1\",\"title\":\"A page\"}","note":"Read the whole page."}"#

    /// A page-acting call's envelope, FND-2's shape: the three top-level fields DEC-18 put beside
    /// `data`, spelled exactly as the wire spells them. A fixed literal, like the read-tool one
    /// above, so the summary cannot silently drift with the encoder.
    private let actionEnvelope = #"{"tool":"click","provenance":"pageContent","call_id":"1379C0E6-9B27-4C0D-9C1A-67B1BDE3B35B","outcome":{"delivered":true,"changed":true,"verified":"dom","evidence":"the element fingerprint moved (+5 −0); settled in 50 ms."},"change":{"url_changed":false,"title_changed":false,"document_changed":true,"added":[{"role":"menuitem","name":"Export","handle":"eh_menu_1"}],"removed":[],"counts":{"added":5,"removed":0},"truncated":false,"settled_ms":50},"data":"{\"tab_id\":\"si_1\",\"handle\":\"eh_more\"}","note":"Clicked the element."}"#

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

    /// DEC-18's consequence: `payload` prints only `data`, so `call_id`/`outcome`/`change` are
    /// invisible to a person without this one line. The summary is ours only — ids, levels and
    /// counts — which is what makes it safe to print wherever the note goes.
    func testSummarySurfacesTheChangeEnvelopeInOneLine() {
        XCTAssertEqual(
            ToolOutput.summary(from: actionEnvelope),
            "call_id 1379C0E6-9B27-4C0D-9C1A-67B1BDE3B35B · verified dom · 5 added, 0 removed · settled 50 ms"
        )
    }

    /// A read carries no outcome, so it has no summary — `nil` is what keeps `crab exec get_tab`
    /// from printing a vacuous "verified none" line after every read.
    func testSummaryIsNilForAResultWithoutAnOutcome() {
        XCTAssertNil(ToolOutput.summary(from: envelope))
        XCTAssertNil(ToolOutput.summary(from: "not an envelope"))
    }

    /// The two shapes a page-acting result can take besides the full one: a truncated diff says so,
    /// and an outcome with no diff (`diff:"none"`, or a page that would not answer) says *that*
    /// instead of silently printing less.
    func testSummaryReportsTruncationAndTheAbsenceOfADiff() {
        let truncated = #"{"tool":"click","provenance":"pageContent","call_id":"c1","outcome":{"delivered":true,"changed":true,"verified":"dom","evidence":"e"},"change":{"url_changed":false,"title_changed":false,"document_changed":true,"added":[],"removed":[],"counts":{"added":21,"removed":0},"truncated":true,"settled_ms":55},"data":"{}"}"#
        XCTAssertEqual(
            ToolOutput.summary(from: truncated),
            "call_id c1 · verified dom · 21 added, 0 removed · settled 55 ms · truncated"
        )

        let noDiff = #"{"tool":"click","provenance":"pageContent","call_id":"c2","outcome":{"delivered":true,"changed":false,"verified":"none","evidence":"No change evidence was requested (diff \"none\"), so none was taken."},"data":"{}"}"#
        XCTAssertEqual(
            ToolOutput.summary(from: noDiff),
            "call_id c2 · verified none · no change diff"
        )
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
