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
            EnginePageTextReport.parse("\(EnginePageTextReport.sentinel)abc-123:42:7:3:hello world")
        )
        XCTAssertEqual(report.nonce, "abc-123")
        XCTAssertEqual(report.totalBytes, 42)
        XCTAssertEqual(report.offset, 7)
        XCTAssertEqual(report.mutationGen, 3)
        XCTAssertEqual(report.text, "hello world")
    }

    /// The text is free-form. Colons, newlines, quotes and the sentinel itself must survive
    /// **verbatim** — which is why the split is bounded at four separators instead of greedy, and
    /// why a page that happens to print our own sentinel is not mistaken for a report.
    ///
    /// This is the test the header growth turns on: a parser left at two splits would read the
    /// `offset` as page text and return it as a successful read.
    func testKeepsTextVerbatimIncludingColonsNewlinesQuotesAndTheSentinelItself() throws {
        let text = "line one\n12:30:45 — \"\(EnginePageTextReport.sentinel)\" and: more"
        let report = try XCTUnwrap(
            EnginePageTextReport.parse("\(EnginePageTextReport.sentinel)n1:9:4:12:\(text)")
        )

        XCTAssertEqual(report.nonce, "n1")
        XCTAssertEqual(report.totalBytes, 9)
        XCTAssertEqual(report.offset, 4)
        XCTAssertEqual(report.mutationGen, 12)
        XCTAssertEqual(report.text, text, "everything after the fourth colon belongs to the page")
    }

    /// Empty text is *valid*, and must not be confused with a malformed frame: a blank page reports
    /// nothing, and "the page is blank" is a different fact from "we could not read it".
    func testAcceptsAnEmptyReport() throws {
        let report = try XCTUnwrap(
            EnginePageTextReport.parse("\(EnginePageTextReport.sentinel)n:0:0:0:")
        )

        XCTAssertEqual(report.text, "")
        XCTAssertEqual(report.totalBytes, 0)
        XCTAssertEqual(report.offset, 0)
        XCTAssertEqual(report.mutationGen, 0)
    }

    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(EnginePageTextReport.sentinel)",
            "\(EnginePageTextReport.sentinel)nonce-with-no-count",
            "\(EnginePageTextReport.sentinel):42:0:0:text",
            // Three separators: the old frame shape, which must not be guessed at as offset 0.
            "\(EnginePageTextReport.sentinel)n:42:0:text",
            "\(EnginePageTextReport.sentinel)n:not-a-number:0:0:text",
            "\(EnginePageTextReport.sentinel)n:42:not-a-number:0:text",
            "\(EnginePageTextReport.sentinel)n:42:0:not-a-number:text",
            "\(EnginePageTextReport.sentinel)n:42:-1:0:text",
            "\(EnginePageTextReport.sentinel)n:42:0:-1:text",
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

    /// The **generic** frame's contract is unchanged by the extra header fields: everything after the
    /// nonce's colon is its body. Page text is routed to its own parser first, so the generic parser
    /// never sees it in production — but pinning the body here is what proves the new fields did not
    /// quietly become "text" somewhere else.
    func testTheGenericFrameStillSeesEverythingAfterTheNonceAsItsBody() throws {
        let message = "\(EnginePageTextReport.sentinel)n:5:2:9:hello"
        let frame = try XCTUnwrap(EngineConsoleReport.parse(message, sentinel: EnginePageTextReport.sentinel))

        XCTAssertEqual(frame.nonce, "n")
        XCTAssertEqual(
            frame.body, "5:2:9:hello",
            "the generic frame's split is still sentinel|nonce|body; it never treats a header field as text"
        )
    }

    // MARK: Truncation and the cursor

    func testNoTruncationWhenEverythingFits() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 5, offset: 0, mutationGen: 0, text: "hello"
        ).result(maxBytes: 100)

        XCTAssertEqual(result.text, "hello")
        XCTAssertFalse(result.isTruncated)
        XCTAssertEqual(result.nextOffset, 5)
    }

    /// Exactly the budget is **not** truncation, and asserting that is the point: an off-by-one here
    /// would tell every caller its page had more text than it did, on the one read that fits perfectly.
    func testAnExactFitIsNotTruncation() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 5, offset: 0, mutationGen: 0, text: "hello"
        ).result(maxBytes: 5)

        XCTAssertEqual(result.text, "hello")
        XCTAssertFalse(result.isTruncated)
        XCTAssertEqual(result.nextOffset, 5)
    }

    /// The page says it had more, and only a short prefix arrived — which is exactly what a report cut
    /// short in transit looks like. It must read as a prefix, never as a short page.
    func testTruncatesWhenThePageSaysItHadMore() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 5_000, offset: 0, mutationGen: 0, text: "hello"
        ).result(maxBytes: 100)

        XCTAssertTrue(result.isTruncated, "the page's own count is the signal when the text is short")
        XCTAssertEqual(result.text, "hello")
    }

    /// More text arrived than the budget allows. The page's count may be wrong — it is page-authored —
    /// so the arrival is a second, independent signal and either one is enough.
    func testTruncatesWhenMoreArrivedThanTheBudget() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 2, offset: 0, mutationGen: 0, text: "abcdef"
        ).result(maxBytes: 3)

        XCTAssertTrue(result.isTruncated, "arrived bytes are evidence even when the page's count disagrees")
        XCTAssertEqual(result.text, "abc")
        XCTAssertEqual(result.nextOffset, 3, "the cursor moves by the bytes returned, not the budget")
    }

    /// A paged read's cursor is `offset + returned bytes`. Computing it from the requested budget
    /// would be off by exactly the byte `capByBytes` walked back over.
    func testTheCursorIsOffsetPlusTheBytesActuallyReturned() {
        // "ééé" is six bytes; a five-byte budget lands one byte into the third é, which is dropped.
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 6, offset: 0, mutationGen: 0, text: "ééé"
        ).result(maxBytes: 5)

        XCTAssertEqual(result.text, "éé")
        XCTAssertEqual(result.nextOffset, 4, "two two-byte characters, not the five-byte budget")
        XCTAssertTrue(result.isTruncated)
    }

    /// A read at exactly the document's length returns nothing and is **not** truncated: "you are at
    /// the end" is not "there is more".
    func testAnOffsetAtTheEndReturnsEmptyAndIsNotTruncated() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 10, offset: 10, mutationGen: 0, text: ""
        ).result(maxBytes: 8)

        XCTAssertEqual(result.text, "")
        XCTAssertFalse(result.isTruncated)
        XCTAssertEqual(result.nextOffset, 10)
        XCTAssertEqual(result.status, .end)
    }

    // MARK: The three-way status

    func testAnEmptyPageIsNotAnEndAndNotAStaleRefusal() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 0, offset: 0, mutationGen: 0, text: ""
        ).result(maxBytes: 8)

        XCTAssertEqual(result.text, "")
        XCTAssertFalse(result.isTruncated)
        XCTAssertEqual(result.status, .empty, "an empty document is its own outcome")
    }

    func testAPageWithMoreTextReportsMore() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 10, offset: 0, mutationGen: 0, text: "hello"
        ).result(maxBytes: 5)

        XCTAssertEqual(result.status, .more)
    }

    /// The token that no longer matches refuses the read and **names the current generation**, rather
    /// than returning a slice taken from a document the caller did not ask about.
    func testAStaleTokenIsRefusedWithTheCurrentGeneration() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 10, offset: 4, mutationGen: 9, text: "slice of a changed page"
        ).result(maxBytes: 8, expectedMutationGen: 8)

        XCTAssertEqual(result.text, "", "a stale read returns no text at all")
        XCTAssertFalse(result.isTruncated)
        XCTAssertEqual(result.nextOffset, 0, "a moved document cannot be resumed at the old offset")
        XCTAssertEqual(result.mutationGen, 9, "the current generation is named")
        XCTAssertEqual(result.staleMutationGen, 9, "the refusal is distinguishable from empty text")
        XCTAssertEqual(result.status, .stale)
    }

    /// An omitted token is a first read, never a refusal. Treating absent as `0` would refuse every
    /// first read on a page whose generation is nonzero, which is most of them.
    func testAnOmittedTokenIsNeverStale() {
        let result = EnginePageTextReport(
            nonce: "n", totalBytes: 5, offset: 0, mutationGen: 7, text: "hello"
        ).result(maxBytes: 100, expectedMutationGen: nil)

        XCTAssertNil(result.staleMutationGen)
        XCTAssertEqual(result.text, "hello")
        XCTAssertEqual(result.status, .end)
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
