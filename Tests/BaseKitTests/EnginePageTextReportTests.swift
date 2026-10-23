import EngineBridge
import XCTest

/// The page-read wire format: one line of console text, and the agreement between the script that
/// writes it and the code that reads it.
///
/// In `BaseKitTests` because this is a pure value type in the seam — no CEF, no window, no engine —
/// and because a mismatch here has no symptom of its own. A report nobody can parse looks exactly like
/// a page that never answered, and every clue would point at the page.
final class EnginePageTextReportTests: XCTestCase {

    // MARK: Parsing

    func testParsesAWellFormedReport() throws {
        let report = try XCTUnwrap(
            EnginePageTextReport.parse("\(EnginePageTextReport.sentinel)abc-123:42:hello world")
        )
        XCTAssertEqual(report.nonce, "abc-123")
        XCTAssertEqual(report.totalBytes, 42)
        XCTAssertEqual(report.text, "hello world")
    }

    /// The text is free-form. Colons, newlines and the sentinel itself must survive **verbatim** — which
    /// is why the split is bounded at two separators instead of greedy, and why a page that happens to
    /// print our own sentinel is not mistaken for a report.
    func testKeepsTextVerbatimIncludingColonsNewlinesAndTheSentinelItself() throws {
        let text = "line one\n12:30:45 — \(EnginePageTextReport.sentinel) and: more"
        let report = try XCTUnwrap(EnginePageTextReport.parse("\(EnginePageTextReport.sentinel)n1:9:\(text)"))

        XCTAssertEqual(report.nonce, "n1")
        XCTAssertEqual(report.totalBytes, 9)
        XCTAssertEqual(report.text, text, "everything after the second colon belongs to the page")
    }

    /// Empty text is *valid*, and must not be confused with a malformed frame: a blank page reports
    /// nothing, and "the page is blank" is a different fact from "we could not read it".
    func testAcceptsAnEmptyReport() throws {
        let report = try XCTUnwrap(EnginePageTextReport.parse("\(EnginePageTextReport.sentinel)n:0:"))

        XCTAssertEqual(report.text, "")
        XCTAssertEqual(report.totalBytes, 0)
    }

    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(EnginePageTextReport.sentinel)",
            "\(EnginePageTextReport.sentinel)nonce-with-no-count",
            "\(EnginePageTextReport.sentinel):42:text",
            "\(EnginePageTextReport.sentinel)n:not-a-number:text",
            "\(EnginePageTextReport.sentinel)n:42",
            // A page echoing the sentinel into its own log line, without a frame: the single check that
            // keeps a page's own traffic from being read as an answer to somebody's read.
            "the page printed \(EnginePageTextReport.sentinel) here",
        ]
        for message in rejected {
            XCTAssertNil(
                EnginePageTextReport.parse(message),
                "must not accept \(message.debugDescription)"
            )
        }
    }

    // MARK: Truncation

    func testNoTruncationWhenEverythingFits() {
        let result = EnginePageTextReport(nonce: "n", totalBytes: 5, text: "hello").result(maxBytes: 100)

        XCTAssertEqual(result.text, "hello")
        XCTAssertFalse(result.isTruncated)
    }

    /// Exactly the budget is **not** truncation, and asserting that is the point: an off-by-one here
    /// would tell every caller its page had more text than it did, on the one read that fits perfectly.
    func testAnExactFitIsNotTruncation() {
        let result = EnginePageTextReport(nonce: "n", totalBytes: 5, text: "hello").result(maxBytes: 5)

        XCTAssertEqual(result.text, "hello")
        XCTAssertFalse(result.isTruncated)
    }

    /// The page says it had more, and only a short prefix arrived — which is exactly what a report cut
    /// short in transit looks like. It must read as a prefix, never as a short page.
    func testTruncatesWhenThePageSaysItHadMore() {
        let result = EnginePageTextReport(nonce: "n", totalBytes: 5_000, text: "hello").result(maxBytes: 100)

        XCTAssertTrue(result.isTruncated, "the page's own count is the signal when the text is short")
        XCTAssertEqual(result.text, "hello")
    }

    /// More text arrived than the budget allows. The page's count may be wrong — it is page-authored —
    /// so the arrival is a second, independent signal and either one is enough.
    func testTruncatesWhenMoreArrivedThanTheBudget() {
        let result = EnginePageTextReport(nonce: "n", totalBytes: 2, text: "abcdef").result(maxBytes: 3)

        XCTAssertTrue(result.isTruncated, "arrived bytes are evidence even when the page's count disagrees")
        XCTAssertEqual(result.text, "abc")
    }

    // MARK: Byte capping

    /// The cap is in **bytes**, so it can land in the middle of a character. A character-index slice
    /// would have to invent a grapheme boundary; decoding a byte prefix instead drops the incomplete
    /// trailing sequence and yields valid text.
    func testCapByBytesDoesNotSplitAScalar() {
        // "é" is two UTF-8 bytes, so five bytes lands one byte into the third one.
        let capped = EnginePageTextReport.capByBytes("ééé", maxBytes: 5)

        XCTAssertEqual(capped, "éé", "the partial third scalar must be dropped, not mangled")
        XCTAssertLessThanOrEqual(capped.utf8.count, 5)
    }

    func testCapByBytesIsExactForASCIIAndEmptyBelowTheFirstCharacter() {
        XCTAssertEqual(EnginePageTextReport.capByBytes("abcdef", maxBytes: 4), "abcd")
        XCTAssertEqual(EnginePageTextReport.capByBytes("abcdef", maxBytes: 0), "")
        XCTAssertEqual(EnginePageTextReport.capByBytes("", maxBytes: 10), "")
    }
}
