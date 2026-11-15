import EngineBridge
import XCTest

/// The element-handle wire format: one line of console text whose body is JSON, and the agreement
/// between the script that writes it and the code that reads it.
///
/// In `BaseKitTests` for the same reason as ``EngineDistilledDOMReportTests``: it is a pure value type
/// in the seam — no CEF, no window, no engine — and a mismatch here has no symptom of its own. A report
/// nobody can parse looks exactly like a page that never answered, and every symptom points at the page.
///
/// The framing is **shared** with the distilled read (``EngineConsoleReport``), so these tests also pin
/// the frame itself: the split is bounded at the first colon, a frame with no nonce is not a frame, and
/// routing by sentinel picks the read the message belongs to. The body is JSON, so it is read whole or
/// not at all — a malformed body must be rejected rather than half-returned, because a partial element
/// list reads to a caller as a short page.
final class EngineElementHandlesReportTests: XCTestCase {

    private let sentinel = EngineElementHandlesReport.sentinel

    /// A report's body, built from a literal so the test controls the exact JSON the script would write.
    private func frame(_ nonce: String, json: String) -> String {
        "\(sentinel)\(nonce):\(json)"
    }

    // MARK: Parsing

    func testParsesAWellFormedReportAndEveryFieldRoundTrips() throws {
        let json = #"{"elements":[{"handle":"1","role":"button","text":"Go","box":{"x":1.5,"y":2,"width":3,"height":4}},{"handle":"2","role":"link","text":"Docs","box":{"x":0,"y":0,"width":10,"height":10}}],"is_truncated":false}"#
        let report = try XCTUnwrap(EngineElementHandlesReport.parse(frame("abc-123", json: json)))

        XCTAssertEqual(report.nonce, "abc-123")
        XCTAssertFalse(report.handles.isTruncated)
        XCTAssertEqual(report.handles.elements.count, 2)

        let first = report.handles.elements[0]
        XCTAssertEqual(first.handle, "1")
        XCTAssertEqual(first.role, "button")
        XCTAssertEqual(first.text, "Go")
        XCTAssertEqual(first.box, EngineElementHandles.Box(x: 1.5, y: 2, width: 3, height: 4))

        let second = report.handles.elements[1]
        XCTAssertEqual(second.handle, "2")
        XCTAssertEqual(second.role, "link")
        XCTAssertEqual(second.text, "Docs")
        XCTAssertEqual(second.box, EngineElementHandles.Box(x: 0, y: 0, width: 10, height: 10))
        XCTAssertNil(second.href, "an older report without href decodes as absent, not a failure")
    }

    /// A link row's `href` round-trips; a report without the key (older engine) decodes as absent,
    /// and the rest of the element still parses.
    func testLinkHrefRoundTripsAndAbsentKeyDecodesAsNil() throws {
        let withHref = #"{"elements":[{"handle":"1","role":"link","text":"Docs","box":{"x":0,"y":0,"width":10,"height":10},"tag":"a","href":"https://example.com/docs"}],"is_truncated":false}"#
        let report = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: withHref)))
        XCTAssertEqual(report.handles.elements.first?.href, "https://example.com/docs")

        let withoutHref = #"{"elements":[{"handle":"1","role":"button","text":"Go","box":{"x":0,"y":0,"width":10,"height":10}}],"is_truncated":false}"#
        let older = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: withoutHref)))
        XCTAssertNil(older.handles.elements.first?.href)
        XCTAssertEqual(older.handles.elements.first?.handle, "1")
    }

    /// `box` is optional, and the two spellings of "no box" — the key absent, and the key present but
    /// `null` — both decode as **absent**. The two are different facts from a box of zero size, and a
    /// page that reports neither must not fail the whole body over one element without a rectangle.
    func testAMissingBoxDecodesAsAbsent() throws {
        let absent = #"{"elements":[{"handle":"1","role":"button","text":"Go"}],"is_truncated":false}"#
        let nulled = #"{"elements":[{"handle":"1","role":"button","text":"Go","box":null}],"is_truncated":false}"#

        let withoutKey = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: absent)))
        XCTAssertNil(withoutKey.handles.elements.first?.box, "an omitted box is absent, not a failure")
        XCTAssertEqual(withoutKey.handles.elements.first?.handle, "1", "the rest of the element still decodes")

        let withNull = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: nulled)))
        XCTAssertNil(withNull.handles.elements.first?.box, "a null box is absent too")
    }

    /// An empty element list is a normal page, not a malformed one — and `is_truncated` says whether the
    /// script stopped early, so "no elements" and "we hit the bound on the first element" are distinct.
    func testAnEmptyListIsAValidReport() throws {
        let report = try XCTUnwrap(
            EngineElementHandlesReport.parse(frame("n", json: #"{"elements":[],"is_truncated":true}"#))
        )
        XCTAssertEqual(report.handles.elements, [])
        XCTAssertTrue(report.handles.isTruncated, "an empty page that hit the bound is still truncated")
    }

    /// The body is free-form: a page's own text may contain a colon, braces and the sentinel itself. Only
    /// the **first** colon separates the nonce from the body, so all of it survives verbatim — which is
    /// why the split is bounded rather than greedy — and the JSON escapes are the decoder's business.
    func testKeepsTheBodyVerbatimIncludingColonsBracesAndTheSentinelItself() throws {
        let text = "a:b {c} \(sentinel) d"
        let json = "{\"elements\":[{\"handle\":\"1\",\"role\":\"link\",\"text\":\"\(text)\",\"box\":{\"x\":1,\"y\":2,\"width\":3,\"height\":4}}],\"is_truncated\":false}"
        let report = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n1", json: json)))

        XCTAssertEqual(report.nonce, "n1")
        XCTAssertEqual(
            report.handles.elements.first?.text, text,
            "everything after the first colon belongs to the page, and the sentinel inside the body must not spoil the frame"
        )
    }

    /// Identity is optional and additive: a page with no `id` still reports the element, and a report
    /// from the older script decodes without inventing one.
    func testCarriesDOMIdentityOnlyWhenThePageHasIt() throws {
        let json = #"{"elements":[{"handle":"1","role":"passage","text":"Q3.xlsx","tag":"strong","id":"row-1","name":"q3","box":{"x":1,"y":2,"width":3,"height":4}},{"handle":"2","role":"passage","text":"plain"}],"is_truncated":false}"#
        let report = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: json)))
        let first = report.handles.elements[0]
        XCTAssertEqual(first.tag, "strong")
        XCTAssertEqual(first.id, "row-1")
        XCTAssertEqual(first.name, "q3")
        XCTAssertNil(report.handles.elements[1].tag)
        XCTAssertNil(report.handles.elements[1].id)
        XCTAssertNil(report.handles.elements[1].name)
    }

    /// A selector the page refused is reported as its own fact, not as an empty page. The two call for
    /// different fixes and must not be collapsed into the same answer.
    func testAnInvalidScopedSelectorIsADistinctReport() throws {
        let json = #"{"elements":[],"is_truncated":false,"invalid_selector":true}"#
        let report = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: json)))
        XCTAssertTrue(report.handles.elements.isEmpty)
        XCTAssertEqual(report.handles.invalidSelector, true)
        XCTAssertEqual(
            EngineElementHandlesReport.parse(frame("n", json: #"{"elements":[],"is_truncated":false}"#))?
                .handles.invalidSelector,
            false,
            "an older report says nothing about a scope; that is not a selector failure"
        )
    }

    /// `mutation_gen` is additive (DEC-21): a report from the older script — or from a page that
    /// forbids observation — decodes with a default rather than failing the whole body, exactly as
    /// `invalid_selector` does. `0` is the same answer an unobserving document gives, so an absent
    /// key reads as "never moved" instead of as a malformed report.
    func testMutationGenIsAdditiveAndDefaultsToZero() throws {
        let older = #"{"elements":[{"handle":"1","role":"button","text":"Go"}],"is_truncated":false}"#
        let olderReport = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: older)))
        XCTAssertEqual(olderReport.handles.mutationGen, 0, "an older report decodes, and its document reads as never having moved")

        let current = #"{"elements":[{"handle":"1","role":"button","text":"Go"}],"is_truncated":false,"mutation_gen":7}"#
        let currentReport = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: current)))
        XCTAssertEqual(currentReport.handles.mutationGen, 7)

        // A fresh constructor starts at the same default, so the two spellings of "no generation
        // reported" cannot disagree.
        XCTAssertEqual(EngineElementHandles(elements: [], isTruncated: false).mutationGen, 0)
    }

    /// `in_viewport` / `is_clipped` are additive (`WS-R2`), and their defaults are the reading this read
    /// had **before** the flags existed: every element it reported was implicitly on the page and
    /// unclipped. An older engine's report must not be turned into "this element is off screen" —
    /// that would be inventing a claim, and a caller would act on it. A `false`/`true` default would do
    /// exactly that for every row.
    func testTheViewportFlagsAreAdditiveAndDefaultToTheOlderReading() throws {
        let older = #"{"elements":[{"handle":"1","role":"button","text":"Go"}],"is_truncated":false}"#
        let element = try XCTUnwrap(
            EngineElementHandlesReport.parse(frame("n", json: older))?.handles.elements.first
        )
        XCTAssertTrue(element.inViewport, "a report that says nothing about the viewport assumed the element was on the page")
        XCTAssertFalse(element.isClipped, "and assumed nothing was clipped")

        let current = #"{"elements":[{"handle":"1","role":"button","text":"Go","in_viewport":false,"is_clipped":true}],"is_truncated":false,"viewport":{"width":1440,"height":900}}"#
        let handles = try XCTUnwrap(EngineElementHandlesReport.parse(frame("n", json: current))?.handles)
        XCTAssertFalse(handles.elements[0].inViewport)
        XCTAssertTrue(handles.elements[0].isClipped)
        XCTAssertEqual(handles.viewport, EngineViewport(width: 1440, height: 900), "the rect rides once, on the result")
    }

    /// The viewport is optional and additive in its own right: an older report has none, and the flags
    /// beside it are then the older reading rather than a measurement against a rect nobody reported.
    func testAMissingViewportDecodesAsAbsent() throws {
        let older = #"{"elements":[{"handle":"1","role":"button","text":"Go"}],"is_truncated":false}"#
        XCTAssertNil(EngineElementHandlesReport.parse(frame("n", json: older))?.handles.viewport)
        XCTAssertNil(EngineElementHandles(elements: [], isTruncated: false).viewport)
    }

    // MARK: Rejecting what is not ours

    /// The whole reason the body is validated rather than sliced: a body that is not the JSON we expect
    /// must be a *failure*, never a partial list. A caller cannot tell "the page reported this much" from
    /// "we stopped reading", so half an answer is worse than none.
    func testRejectsAMalformedBodyRatherThanHalfReturningIt() {
        let rejected = [
            // Not JSON at all.
            "not json",
            "{",
            // Valid JSON, but not the object we expect.
            "[]",
            "42",
            #"{"elements":"only a list"}"#,
            #"{"elements":[]}"#,
            // The right shape, but a field has the wrong type — `handle` is a string, not a number.
            #"{"elements":[{"handle":1,"role":"button","text":"Go"}],"is_truncated":false}"#,
            // An element with no role at all.
            #"{"elements":[{"handle":"1","text":"Go"}],"is_truncated":false}"#,
        ]
        for json in rejected {
            XCTAssertNil(
                EngineElementHandlesReport.parse(frame("n", json: json)),
                "must not accept a body of \(json.debugDescription)"
            )
        }
    }

    /// Anything that is not a framed report of ours is ignored — including a page echoing the sentinel,
    /// the page-text sentinel, the distilled-DOM sentinel, and a frame with no nonce.
    func testRejectsAnythingThatIsNotOneOfOurReports() {
        let rejected = [
            "",
            "just a console.log the page wrote",
            "\(sentinel)",
            "\(sentinel)nonce-with-no-colon",
            "\(sentinel):{\"elements\":[]}",
            // The other two reads must not be mistaken for this one — none of the sentinels is a prefix
            // of another, so each parser takes only its own traffic.
            "\(EnginePageTextReport.sentinel)abc:42:hello",
            "\(EngineDistilledDOMReport.sentinel)n:{\"elements\":[]}",
            // A page echoing the sentinel into its own traffic, without a frame.
            "the page printed \(sentinel) here",
        ]
        for message in rejected {
            XCTAssertNil(
                EngineElementHandlesReport.parse(message),
                "must not accept \(message.debugDescription)"
            )
        }
    }

    /// And the converse: the distilled parser must not swallow an element-handles report, exactly as the
    /// page-text parser must not swallow a distilled one. Each sentinel parses only its own read.
    func testTheDistilledParserDoesNotAcceptAnElementReport() {
        let json = #"{"elements":[],"is_truncated":false}"#
        XCTAssertNil(EngineDistilledDOMReport.parse(frame("n", json: json)))
    }

    // MARK: The shared frame

    /// The frame is ``EngineConsoleReport`` and its split is bounded at the **first** colon: the nonce is
    /// everything before it and the body everything after, so a body full of colons is untouched.
    func testTheFrameSplitsOnlyAtTheFirstColon() throws {
        let message = "\(sentinel)nonce:a:b:c"
        let frame = try XCTUnwrap(EngineConsoleReport.parse(message, sentinel: sentinel))

        XCTAssertEqual(frame.sentinel, sentinel)
        XCTAssertEqual(frame.nonce, "nonce")
        XCTAssertEqual(frame.body, "a:b:c", "only the first colon separates the nonce from the body")
    }

    /// A frame with no nonce is not a frame: an empty nonce cannot be matched to a read, so it is dropped
    /// rather than delivered to whichever waiter happens to be last.
    func testAFrameWithNoNonceIsNotAFrame() {
        XCTAssertNil(EngineConsoleReport.parse("\(sentinel):body", sentinel: sentinel))
        XCTAssertNil(EngineConsoleReport.parse("\(sentinel)", sentinel: sentinel))
        XCTAssertNil(EngineConsoleReport.parse("\(sentinel)no-colon", sentinel: sentinel))
        XCTAssertNil(EngineConsoleReport.parse("a different sentinel:body", sentinel: sentinel))
    }

    /// Routing by sentinel: offered a set, the frame carries whichever sentinel matched, so a dispatch
    /// can hand it to the right report without re-checking every prefix itself. An unmatched message is
    /// `nil` — the page's own console noise is dropped by one lookup.
    func testTheFrameCarriesTheSentinelThatMatched() throws {
        let sentinels = [EngineDistilledDOMReport.sentinel, EngineElementHandlesReport.sentinel]

        let distilled = try XCTUnwrap(
            EngineConsoleReport.parse("\(EngineDistilledDOMReport.sentinel)n:{}", sentinels: sentinels)
        )
        XCTAssertEqual(distilled.sentinel, EngineDistilledDOMReport.sentinel)

        let elements = try XCTUnwrap(
            EngineConsoleReport.parse("\(sentinel)n:{}", sentinels: sentinels)
        )
        XCTAssertEqual(elements.sentinel, sentinel)

        XCTAssertNil(EngineConsoleReport.parse("not ours at all", sentinels: sentinels))
    }
}
