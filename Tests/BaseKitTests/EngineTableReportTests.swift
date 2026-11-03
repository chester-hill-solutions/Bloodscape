import EngineBridge
import XCTest

/// The table wire format: one line of console text whose body is JSON, and the agreement between the
/// script that writes it and the code that reads it.
///
/// In `BaseKitTests` for the same reason as ``EngineElementHandlesReportTests``: it is a pure value type
/// in the seam — no CEF, no window, no engine — and a mismatch here has no symptom of its own. A report
/// nobody can parse looks exactly like a page that never answered, and every symptom points at the page.
///
/// The framing is **shared** with the other JSON reads (``EngineConsoleReport``), so these tests also pin
/// that the table's sentinel parses only the table's traffic. The body is read whole or not at all: a
/// malformed body must be rejected rather than half-returned, because a partial table reads to a caller
/// as a table with fewer rows.
final class EngineTableReportTests: XCTestCase {

    private let sentinel = EngineTableReport.sentinel

    private func frame(_ nonce: String, json: String) -> String {
        "\(sentinel)\(nonce):\(json)"
    }

    // MARK: Parsing

    func testParsesAWellFormedReportAndEveryFieldRoundTrips() throws {
        let json = #"{"status":"ok","headers":["Name","Qty"],"rows":[[{"text":"Apples","rowspan":1,"colspan":1},{"text":"3","rowspan":1,"colspan":1}],[{"text":"Pears","rowspan":2,"colspan":1},{"text":"4","rowspan":1,"colspan":1}]],"row_count":2,"next_offset":2,"mutation_gen":4,"truncated":false,"row_handles":[{"handle":"eh_7","frame_id":"f-1"},{"handle":"eh_8"}]}"#

        let report = try XCTUnwrap(EngineTableReport.parse(frame("abc-123", json: json)))
        XCTAssertEqual(report.nonce, "abc-123")

        let table = report.table
        XCTAssertEqual(table.status, .ok)
        XCTAssertEqual(table.headers, ["Name", "Qty"])
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.nextOffset, 2)
        XCTAssertEqual(table.mutationGen, 4)
        XCTAssertFalse(table.isTruncated)
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[0][0], EngineTable.Cell(text: "Apples", rowspan: 1, colspan: 1))
        XCTAssertEqual(table.rows[1][0].rowspan, 2, "a span is the page's integer, not a grid this read expanded")
        XCTAssertEqual(table.rowHandles.map(\.handle), ["eh_7", "eh_8"])
        XCTAssertEqual(table.rowHandles[0].frameID, "f-1")
        XCTAssertNil(table.rowHandles[1].frameID, "a top-document handle carries no frame")
    }

    /// An empty table is a normal page, not a malformed one — and `truncated` still says whether more
    /// rows exist, so "no rows" and "we stopped at the first row" stay distinct.
    func testAnEmptyTableIsAValidReport() throws {
        let json = #"{"status":"ok","headers":[],"rows":[],"row_count":0,"next_offset":0,"mutation_gen":0,"truncated":false}"#
        let report = try XCTUnwrap(EngineTableReport.parse(frame("n", json: json)))
        XCTAssertEqual(report.table.rows, [])
        XCTAssertEqual(report.table.headers, [])
        XCTAssertFalse(report.table.isTruncated)
    }

    /// The three refusals are distinct statuses, because they have three different repairs. Reporting
    /// any of them as an empty table would send a caller looking for rows that were never searched for.
    func testEachRefusalIsItsOwnStatus() throws {
        let cases: [(String, EngineTable.Status)] = [
            ("no_such_table", .noSuchTable),
            ("not_a_table", .notATable),
            ("invalid_selector", .invalidSelector),
        ]
        for (raw, expected) in cases {
            let json = #"{"status":"\#(raw)","headers":[],"rows":[],"row_count":0,"next_offset":0,"mutation_gen":3,"truncated":false}"#
            let report = try XCTUnwrap(EngineTableReport.parse(frame("n", json: json)), "\(raw) must parse")
            XCTAssertEqual(report.table.status, expected)
            XCTAssertEqual(report.table.mutationGen, 3, "a refusal is still a poll, so the generation rides it")
        }
    }

    /// Additive keys: a body from an older script — or one that omits a span — decodes with the defaults
    /// rather than failing whole. `1` is the HTML default for both spans, and `ok` is the only status
    /// that means "these are the rows".
    func testAdditiveFieldsDefaultRatherThanFail() throws {
        let json = #"{"rows":[[{"text":"only text"}]],"row_count":1,"next_offset":1}"#
        let report = try XCTUnwrap(EngineTableReport.parse(frame("n", json: json)))
        XCTAssertEqual(report.table.status, .ok)
        XCTAssertEqual(report.table.headers, [])
        XCTAssertEqual(report.table.mutationGen, 0)
        XCTAssertFalse(report.table.isTruncated)
        XCTAssertEqual(report.table.rowHandles, [])
        XCTAssertEqual(report.table.rows[0][0], EngineTable.Cell(text: "only text", rowspan: 1, colspan: 1))
    }

    /// The body is free-form: a page's own text may contain a colon, braces and the sentinel itself, and
    /// only the **first** colon separates the nonce from the body.
    func testKeepsTheBodyVerbatimIncludingColonsBracesAndTheSentinelItself() throws {
        let text = "a:b {c} \(sentinel) d"
        let json = "{\"rows\":[[{\"text\":\"\(text)\",\"rowspan\":1,\"colspan\":1}]],\"row_count\":1,\"next_offset\":1}"
        let report = try XCTUnwrap(EngineTableReport.parse(frame("n1", json: json)))
        XCTAssertEqual(report.table.rows[0][0].text, text)
    }

    // MARK: Rejecting what is not ours

    /// A body that is not the JSON we expect is a *failure*, never a partial table. A caller cannot tell
    /// "the page reported this many rows" from "we stopped reading", so half an answer is worse than none.
    func testRejectsAMalformedBodyRatherThanHalfReturningIt() {
        let rejected = [
            "not json",
            "{",
            "[]",
            "42",
            // The rows are missing entirely: there is no table in this body.
            #"{"row_count":0,"next_offset":0}"#,
            // A cell with no text at all is not a cell this read can report.
            #"{"rows":[[{"rowspan":1}]],"row_count":1,"next_offset":1}"#,
            // A row that is an object rather than a list of cells.
            #"{"rows":[{"text":"x"}],"row_count":1,"next_offset":1}"#,
            // A status outside the vocabulary.
            #"{"status":"maybe","rows":[],"row_count":0,"next_offset":0}"#,
        ]
        for json in rejected {
            XCTAssertNil(
                EngineTableReport.parse(frame("n", json: json)),
                "must not accept a body of \(json.debugDescription)"
            )
        }
    }

    /// Every other read's traffic must be ignored, and the table's sentinel must not be mistaken for any
    /// of them — none of the sentinels is a prefix of another.
    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(sentinel)",
            "\(sentinel)nonce-with-no-colon",
            "\(sentinel):{\"rows\":[]}",
            "\(EnginePageTextReport.sentinel)abc:42:hello",
            "\(EngineElementHandlesReport.sentinel)n:{\"elements\":[],\"is_truncated\":false}",
            "\(EngineDistilledDOMReport.sentinel)n:{}",
        ]
        for message in rejected {
            XCTAssertNil(EngineTableReport.parse(message), "must not accept \(message.debugDescription)")
        }
    }

    /// And the converse: the element parser must not swallow a table report.
    func testTheElementParserDoesNotAcceptATableReport() {
        let json = #"{"rows":[],"row_count":0,"next_offset":0}"#
        XCTAssertNil(EngineElementHandlesReport.parse(frame("n", json: json)))
        XCTAssertNil(EngineDistilledDOMReport.parse(frame("n", json: json)))
    }

    // MARK: The declared caps

    /// The two numbers a caller can see quoted in the note and in the type's documentation. They are
    /// constants rather than arguments, so pinning them here is what keeps the note and the script's
    /// behaviour from drifting apart silently.
    func testTheDeclaredCapsAreTheOnesTheScriptUses() {
        XCTAssertEqual(EngineTable.bodyByteLimit, 262_144)
        XCTAssertEqual(EngineTable.cellCharacterLimit, 8_192)
        XCTAssertEqual(EngineTableQuery().maxBytes, EngineTable.bodyByteLimit,
                       "an absent budget must be the declared one, not a second number")
    }
}
