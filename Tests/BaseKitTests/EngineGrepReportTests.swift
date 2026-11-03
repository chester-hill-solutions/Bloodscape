import EngineBridge
import XCTest

/// The grep wire format: one line of console text whose body is JSON, and the agreement between the
/// script that writes it and the code that reads it.
///
/// In `BaseKitTests` for the same reason as ``EngineTableReportTests``: it is a pure value type in the
/// seam — no CEF, no window, no engine — and a mismatch here has no symptom of its own. A report nobody
/// can parse looks exactly like a page that never answered, and every symptom points at the page.
///
/// The three facts a caller acts on are the ones pinned hardest: `matches` is what it got, `total` is
/// what the page has, and `truncated` is whether the first is a prefix of the second. A body that let
/// those three disagree would make "2 of 9" indistinguishable from "this page says it twice".
final class EngineGrepReportTests: XCTestCase {

    private let sentinel = EngineGrepReport.sentinel

    private func frame(_ nonce: String, json: String) -> String {
        "\(sentinel)\(nonce):\(json)"
    }

    // MARK: Parsing

    func testParsesAWellFormedReportAndEveryFieldRoundTrips() throws {
        let json = #"{"matches":[{"before":"the quick ","match":"brown","after":" fox"},{"before":"a ","match":"brown","after":" bear"}],"total":2,"truncated":false}"#

        let report = try XCTUnwrap(EngineGrepReport.parse(frame("abc-123", json: json)))
        XCTAssertEqual(report.nonce, "abc-123")

        let grep = report.grep
        XCTAssertEqual(grep.matches.count, 2)
        XCTAssertEqual(grep.matches[0], EngineGrepMatch(before: "the quick ", match: "brown", after: " fox"))
        XCTAssertEqual(grep.matches[1].after, " bear")
        XCTAssertEqual(grep.total, 2)
        XCTAssertFalse(grep.isTruncated)
    }

    /// A page with no occurrence is a normal answer, not a malformed one: the difference between "no
    /// matches" and "the page never answered" is `nil` versus an empty list, and nothing else.
    func testAPageWithNoMatchesIsAValidReport() throws {
        let json = #"{"matches":[],"total":0,"truncated":false}"#
        let report = try XCTUnwrap(EngineGrepReport.parse(frame("n", json: json)))
        XCTAssertEqual(report.grep.matches, [])
        XCTAssertEqual(report.grep.total, 0)
        XCTAssertFalse(report.grep.isTruncated)
    }

    /// The bound cutting the list must leave `total` at the document's count — that is the whole reason
    /// both fields exist.
    func testATruncatedListKeepsTheDocumentsOwnCount() throws {
        let json = #"{"matches":[{"before":"","match":"x","after":""}],"total":9,"truncated":true}"#
        let grep = try XCTUnwrap(EngineGrepReport.parse(frame("n", json: json))).grep
        XCTAssertEqual(grep.matches.count, 1)
        XCTAssertEqual(grep.total, 9, "the count is the page's, not the list's")
        XCTAssertTrue(grep.isTruncated)
    }

    /// Additive or partial bodies decode with the only honest defaults rather than failing whole: an
    /// absent `total` cannot be more than the matches returned, and an absent `truncated` cannot claim
    /// a cut nobody reported.
    func testMissingFieldsDefaultRatherThanFail() throws {
        let json = #"{"matches":[{"before":"a","match":"b","after":"c"}]}"#
        let grep = try XCTUnwrap(EngineGrepReport.parse(frame("n", json: json))).grep
        XCTAssertEqual(grep.matches.count, 1)
        XCTAssertEqual(grep.total, 1, "an absent total is the list's own length")
        XCTAssertFalse(grep.isTruncated)
    }

    /// The body is free-form: a page's own text may contain a colon, braces and the sentinel itself, and
    /// only the **first** colon separates the nonce from the body.
    func testKeepsTheBodyVerbatimIncludingColonsBracesAndTheSentinelItself() throws {
        let text = "a:b {c} \(sentinel) d"
        let json = "{\"matches\":[{\"before\":\"\",\"match\":\"\(text)\",\"after\":\"\"}],\"total\":1,\"truncated\":false}"
        let grep = try XCTUnwrap(EngineGrepReport.parse(frame("n1", json: json))).grep
        XCTAssertEqual(grep.matches[0].match, text)
    }

    // MARK: Rejecting what is not ours

    /// A body that is not the JSON we expect is a *failure*, never a partial match list.
    func testRejectsAMalformedBodyRatherThanHalfReturningIt() {
        let rejected = [
            "not json",
            "{",
            "[]",
            "42",
            // A match with no text at all is not a match this read can report.
            #"{"matches":[{"before":"a","after":"c"}],"total":1,"truncated":false}"#,
            // The match list is an object rather than a list.
            #"{"matches":{"before":"a"},"total":1,"truncated":false}"#,
        ]
        for json in rejected {
            XCTAssertNil(
                EngineGrepReport.parse(frame("n", json: json)),
                "must not accept a body of \(json.debugDescription)"
            )
        }
    }

    /// Every other read's traffic must be ignored, and the grep sentinel must not be mistaken for any of
    /// them — none of the sentinels is a prefix of another.
    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(sentinel)",
            "\(sentinel)nonce-with-no-colon",
            "\(sentinel):{\"matches\":[]}",
            "\(EnginePageTextReport.sentinel)abc:42:0:0:hello",
            "\(EngineTableReport.sentinel)n:{\"rows\":[],\"row_count\":0,\"next_offset\":0}",
            "\(EngineElementHandlesReport.sentinel)n:{\"elements\":[],\"is_truncated\":false}",
        ]
        for message in rejected {
            XCTAssertNil(EngineGrepReport.parse(message), "must not accept \(message.debugDescription)")
        }
    }

    /// And the converse: the table parser must not swallow a grep report, even though both bodies are
    /// JSON with a `matches`/`rows` list in them.
    func testTheOtherParsersDoNotAcceptAGrepReport() {
        let json = #"{"matches":[{"before":"","match":"x","after":""}],"total":1,"truncated":false}"#
        XCTAssertNil(EngineTableReport.parse(frame("n", json: json)))
        XCTAssertNil(EngineElementHandlesReport.parse(frame("n", json: json)))
        XCTAssertNil(EngineDistilledDOMReport.parse(frame("n", json: json)))
    }

    // MARK: The declared bounds

    /// The numbers a caller can see quoted in the note and in the type's documentation. They are
    /// constants rather than arguments, so pinning them here is what keeps the note and the script's
    /// behaviour from drifting apart silently.
    func testTheDeclaredBoundsAreTheOnesTheScriptUses() {
        XCTAssertEqual(EngineGrep.contextCharacterLimit, 120)
        XCTAssertEqual(EngineGrep.bodyByteLimit, 131_072)
        XCTAssertEqual(
            EngineGrepQuery(query: "x").maxBytes, EngineGrep.bodyByteLimit,
            "an absent budget must be the declared one, not a second number"
        )
        XCTAssertEqual(
            EngineGrepQuery(query: "x").maxMatches, 20,
            "an absent bound must be the tool's default, so the script and the schema agree"
        )
    }

    /// The sentinel is distinct from every other read's, and none is a prefix of another — that is what
    /// lets all the reads share one console channel.
    func testTheSentinelIsDistinctFromEveryOtherRead() {
        let others = [
            EnginePageTextReport.sentinel, EngineDistilledDOMReport.sentinel,
            EngineElementHandlesReport.sentinel, EngineElementBoxReport.sentinel,
            EngineSelectorMatchReport.sentinel, EngineTableReport.sentinel,
            EngineFrameOffsetReport.sentinel, EngineSelectionReport.sentinel,
        ]
        for other in others {
            XCTAssertNotEqual(EngineGrepReport.sentinel, other)
            XCTAssertFalse(other.hasPrefix(EngineGrepReport.sentinel))
            XCTAssertFalse(EngineGrepReport.sentinel.hasPrefix(other))
        }
    }
}
