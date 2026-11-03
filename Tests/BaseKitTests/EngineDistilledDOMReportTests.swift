import EngineBridge
import XCTest

/// The distilled-DOM wire format: one line of console text whose body is JSON, and the agreement between
/// the script that writes it and the code that reads it.
///
/// In `BaseKitTests` for the same reason as ``EnginePageTextReportTests``: it is a pure value type in the
/// seam — no CEF, no window, no engine — and a mismatch here has no symptom of its own. A report nobody
/// can parse looks exactly like a page that never answered.
///
/// The framing differs from the page-text one in the way that matters, and that is what these pin: the
/// body is **JSON**, so it is read whole or not at all. A malformed body must be rejected rather than
/// half-returned, because a partial structure reads to a caller as a short page.
final class EngineDistilledDOMReportTests: XCTestCase {

    private let sentinel = EngineDistilledDOMReport.sentinel

    /// A report's body, built from a literal so the test controls the exact JSON the script would write.
    private func frame(_ nonce: String, json: String) -> String {
        "\(sentinel)\(nonce):\(json)"
    }

    // MARK: Parsing

    func testParsesAWellFormedReportAndEveryFieldRoundTrips() throws {
        let json = #"{"title":"Crab","lang":"en-GB","url":"https://example.com/","headings":[{"level":1,"text":"Welcome"},{"level":3,"text":"Details"}],"links":[{"text":"Docs","href":"https://example.com/docs"}],"node_count":3,"is_truncated":false}"#
        let report = try XCTUnwrap(EngineDistilledDOMReport.parse(frame("abc-123", json: json)))

        XCTAssertEqual(report.nonce, "abc-123")
        XCTAssertEqual(report.dom.title, "Crab")
        XCTAssertEqual(report.dom.lang, "en-GB")
        XCTAssertEqual(report.dom.url, "https://example.com/")
        XCTAssertEqual(
            report.dom.headings,
            [.init(level: 1, text: "Welcome"), .init(level: 3, text: "Details")]
        )
        XCTAssertEqual(report.dom.links, [.init(text: "Docs", href: "https://example.com/docs")])
        XCTAssertEqual(report.dom.nodeCount, 3)
        XCTAssertFalse(report.dom.isTruncated)
    }

    /// `lang` is optional and a page that declares none must come back as `nil`, not as an empty string —
    /// the two are different facts, and `null` on the wire is the page saying "I have none".
    func testAnAbsentLanguageAndURLDecodeAsNil() throws {
        let json = #"{"title":"","lang":null,"url":null,"headings":[],"links":[],"node_count":0,"is_truncated":true}"#
        let report = try XCTUnwrap(EngineDistilledDOMReport.parse(frame("n", json: json)))

        XCTAssertNil(report.dom.lang)
        XCTAssertNil(report.dom.url)
        XCTAssertTrue(report.dom.isTruncated, "an empty page that hit the bound is still truncated")
    }

    /// The body is free-form: a link's `href` may contain a colon, the sentinel itself, and JSON escapes
    /// such as `\n`. Only the **first** colon separates the nonce from the body, so all of it survives
    /// verbatim — which is why the split is bounded rather than greedy — and the JSON escapes are the
    /// decoder's business, not the framing's.
    func testKeepsTheBodyVerbatimIncludingColonsAndTheSentinelItself() throws {
        let url = "https://example.com/a:b/\(sentinel):end"
        let text = "line\none"
        let json = "{\"title\":\"\",\"lang\":null,\"url\":\"\(url)\",\"headings\":[{\"level\":1,\"text\":\"line\\none\"}],\"links\":[],\"node_count\":1,\"is_truncated\":false}"
        let report = try XCTUnwrap(EngineDistilledDOMReport.parse(frame("n1", json: json)))

        XCTAssertEqual(report.nonce, "n1")
        XCTAssertEqual(report.dom.url, url, "everything after the first colon belongs to the page")
        XCTAssertEqual(report.dom.headings.first?.text, text, "a JSON escape decodes to the character it names")
    }

    // MARK: Rejecting what is not ours

    /// The whole reason the body is validated rather than sliced: a body that is not the JSON we expect
    /// must be a *failure*, never a partial structure. A caller cannot tell "the page reported this much"
    /// from "we stopped reading", so half an answer is worse than none.
    func testRejectsAMalformedBodyRatherThanHalfReturningIt() {
        let rejected = [
            // Not JSON at all.
            "not json",
            "{",
            // Valid JSON, but not the object we expect.
            "[]",
            "42",
            #"{"title":"only a title"}"#,
            // The right shape, but a field has the wrong type.
            #"{"title":"x","lang":null,"url":null,"headings":[{"level":"one","text":"x"}],"links":[],"node_count":0,"is_truncated":false}"#,
        ]
        for json in rejected {
            XCTAssertNil(
                EngineDistilledDOMReport.parse(frame("n", json: json)),
                "must not accept a body of \(json.debugDescription)"
            )
        }
    }

    /// Anything that is not a framed report of ours is ignored, including a page echoing the sentinel into
    /// its own log line, the page-text sentinel (a different read entirely), and a frame with no nonce.
    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(sentinel)",
            "\(sentinel)nonce-with-no-colon",
            "\(sentinel):{\"title\":\"\"}",
            // A page-text report must not be mistaken for a distilled one — the sentinels are distinct and
            // neither is a prefix of the other.
            "\(EnginePageTextReport.sentinel)abc:42:hello",
            // A page echoing the sentinel into its own traffic, without a frame.
            "the page printed \(sentinel) here",
        ]
        for message in rejected {
            XCTAssertNil(
                EngineDistilledDOMReport.parse(message),
                "must not accept \(message.debugDescription)"
            )
        }
    }

    /// And the converse: the page-text parser must not swallow a distilled report. Each sentinel parses
    /// only its own read's traffic, which is what lets the two share one console channel.
    func testThePageTextParserDoesNotAcceptADistilledReport() {
        let json = #"{"title":"","lang":null,"url":null,"headings":[],"links":[],"node_count":0,"is_truncated":false}"#
        XCTAssertNil(EnginePageTextReport.parse(frame("n", json: json)))
    }

    // MARK: The outline's viewport flags (WS-R2)

    /// An outline node's `in_viewport` / `is_clipped` are additive, and their defaults are the reading
    /// this read had before the flags existed: every node it reported was implicitly on the page and
    /// unclipped. An older engine's outline must not be turned into "this element is off screen" —
    /// inventing a claim a caller would then act on is worse than the weaker old reading.
    func testOutlineViewportFlagsAreAdditiveAndDefaultToTheOlderReading() throws {
        let older = #"{"title":"","lang":null,"url":null,"headings":[],"links":[],"outline":[{"depth":0,"tag":"body","x":0,"y":0,"width":10,"height":10}],"node_count":1,"is_truncated":false}"#
        let node = try XCTUnwrap(EngineDistilledDOMReport.parse(frame("n", json: older))?.dom.outline?.first)
        XCTAssertTrue(node.inViewport, "a node reported before the flag existed was implicitly on the page")
        XCTAssertFalse(node.isClipped, "and implicitly unclipped")
        XCTAssertNil(
            EngineDistilledDOMReport.parse(frame("n", json: older))?.dom.viewport,
            "an older outline reports no rect, rather than a rect nobody measured"
        )

        let current = #"{"title":"","lang":null,"url":null,"headings":[],"links":[],"outline":[{"depth":0,"tag":"div","x":0,"y":900,"width":10,"height":10,"in_viewport":false,"is_clipped":true}],"viewport":{"width":1440,"height":900},"node_count":1,"is_truncated":false}"#
        let dom = try XCTUnwrap(EngineDistilledDOMReport.parse(frame("n", json: current))?.dom)
        XCTAssertEqual(dom.viewport, EngineViewport(width: 1440, height: 900), "the rect rides once, on the result")
        XCTAssertEqual(dom.outline?.first?.inViewport, false)
        XCTAssertEqual(dom.outline?.first?.isClipped, true)
    }
}
