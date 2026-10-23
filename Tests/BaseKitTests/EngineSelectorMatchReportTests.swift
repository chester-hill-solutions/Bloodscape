import EngineBridge
import XCTest

/// The selector-match wire format: one line of console text whose body is JSON, and the agreement between
/// the script that writes it and the code that reads it.
///
/// In `BaseKitTests` for the same reason as the other report tests: it is a pure value type in the seam —
/// no CEF, no window, no engine — and a mismatch here has no symptom of its own. A report nobody can parse
/// looks exactly like a page that never answered, which this tool must keep distinguishable from "the
/// selector matched nothing".
///
/// The three honest answers the type carries — found, matched-but-hidden, and matched-nothing — are the
/// point; a reader that collapsed `matched` and `found` would make a hidden element and an absent one look
/// alike.
final class EngineSelectorMatchReportTests: XCTestCase {

    private let sentinel = EngineSelectorMatchReport.sentinel

    private func frame(_ nonce: String, json: String) -> String {
        "\(sentinel)\(nonce):\(json)"
    }

    // MARK: Parsing

    func testParsesAFoundElementAndEveryFieldRoundTrips() throws {
        let json = #"{"invalid":false,"matched":true,"found":true,"handle":"eh_7","role":"button","box":{"x":1.5,"y":2,"width":3,"height":4}}"#
        let report = try XCTUnwrap(EngineSelectorMatchReport.parse(frame("abc-123", json: json)))

        XCTAssertEqual(report.nonce, "abc-123")
        XCTAssertFalse(report.match.invalid)
        XCTAssertTrue(report.match.matched)
        XCTAssertTrue(report.match.found)
        XCTAssertEqual(report.match.handle, "eh_7")
        XCTAssertEqual(report.match.role, "button")
        XCTAssertEqual(report.match.box, EngineElementHandles.Box(x: 1.5, y: 2, width: 3, height: 4))
    }

    /// The distinction the tool turns on: a matched-but-hidden element and one that matched nothing parse to
    /// different values. A hidden element has no box, so it is not addressable — but it *is* present.
    func testMatchedButHiddenIsDistinctFromMatchedNothing() throws {
        let hidden = try XCTUnwrap(
            EngineSelectorMatchReport.parse(frame("n", json: #"{"invalid":false,"matched":true,"found":false}"#))
        )
        XCTAssertTrue(hidden.match.matched)
        XCTAssertFalse(hidden.match.found)
        XCTAssertNil(hidden.match.handle, "nothing addressable was found, so there is no handle")

        let nothing = try XCTUnwrap(
            EngineSelectorMatchReport.parse(frame("n", json: #"{"invalid":false,"matched":false,"found":false}"#))
        )
        XCTAssertFalse(nothing.match.matched)
        XCTAssertFalse(nothing.match.found)
        XCTAssertNotEqual(hidden.match.matched, nothing.match.matched)
    }

    func testAnInvalidSelectorIsItsOwnAnswer() throws {
        let report = try XCTUnwrap(
            EngineSelectorMatchReport.parse(frame("n", json: #"{"invalid":true,"matched":false,"found":false}"#))
        )
        XCTAssertTrue(report.match.invalid)
        XCTAssertFalse(report.match.matched)
    }

    // MARK: Rejecting what is not ours

    func testRejectsAMalformedBodyRatherThanHalfReturningIt() {
        let rejected = [
            "not json",
            "{",
            "[]",
            "42",
            #"{"matched":true}"#,                       // `invalid`/`found` are required facts
            #"{"invalid":false,"matched":"yes","found":false}"#,
            #"{"invalid":false,"matched":true,"found":true,"box":"not an object"}"#,
        ]
        for json in rejected {
            XCTAssertNil(
                EngineSelectorMatchReport.parse(frame("n", json: json)),
                "must not accept a body of \(json.debugDescription)"
            )
        }
    }

    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(sentinel)",
            "\(sentinel)nonce-with-no-colon",
            "\(sentinel):{\"invalid\":false,\"matched\":false,\"found\":false}",
            // The other four reads must not be mistaken for this one — none of the sentinels is a prefix of
            // another, so each parser takes only its own traffic.
            "\(EnginePageTextReport.sentinel)abc:42:hello",
            "\(EngineDistilledDOMReport.sentinel)n:{\"title\":\"\",\"lang\":null,\"url\":null,\"headings\":[],\"links\":[],\"node_count\":0,\"is_truncated\":false}",
            "\(EngineElementHandlesReport.sentinel)n:{\"elements\":[],\"is_truncated\":false}",
            "\(EngineElementBoxReport.sentinel)n:{\"found\":false}",
        ]
        for message in rejected {
            XCTAssertNil(EngineSelectorMatchReport.parse(message), "must not accept \(message.debugDescription)")
        }
    }

    func testTheOtherParsersDoNotAcceptASelectorReport() {
        XCTAssertNil(
            EngineElementBoxReport.parse(frame("n", json: #"{"invalid":false,"matched":false,"found":false}"#))
        )
    }
}
