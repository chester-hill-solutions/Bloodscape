import EngineBridge
import XCTest

/// The single-element box re-derivation wire format: one line of console text whose body is JSON, and the
/// agreement between the script that writes it and the code that reads it.
///
/// In `BaseKitTests` for the same reason as ``EngineElementHandlesReportTests``: it is a pure value type in
/// the seam — no CEF, no window, no engine — and a mismatch here has no symptom of its own. A report nobody
/// can parse looks exactly like a page that never answered, and every symptom points at the page.
///
/// The distinction this file exists to pin is the one between **"the handle is gone"** and **"the page never
/// answered"**. The first is a `found: false` slot inside a parsed report; the second is a `nil` report from
/// the engine. A reader that collapsed the two would turn the staleness signal — the whole point of the
/// handle model — into an indistinguishable failure.
final class EngineElementBoxReportTests: XCTestCase {

    private let sentinel = EngineElementBoxReport.sentinel

    /// A report's body, built from a literal so the test controls the exact JSON the script would write.
    private func frame(_ nonce: String, json: String) -> String {
        "\(sentinel)\(nonce):\(json)"
    }

    // MARK: Parsing

    func testParsesAFoundElementAndEveryFieldRoundTrips() throws {
        let json = #"{"found":true,"role":"button","box":{"x":1.5,"y":2,"width":3,"height":4}}"#
        let report = try XCTUnwrap(EngineElementBoxReport.parse(frame("abc-123", json: json)))

        XCTAssertEqual(report.nonce, "abc-123")
        XCTAssertTrue(report.slot.found)
        let element = try XCTUnwrap(report.slot.element)
        XCTAssertEqual(element.role, "button")
        XCTAssertEqual(element.box, EngineElementHandles.Box(x: 1.5, y: 2, width: 3, height: 4))
    }

    /// The staleness signal: the page answered, and the answer was "no element carries this handle". It is a
    /// **successful** read of a fact, not a failure — which is why it is a `found: false` slot and not a
    /// `nil` report.
    func testAFoundFalseSlotIsAnAnswerWithNoElement() throws {
        let report = try XCTUnwrap(EngineElementBoxReport.parse(frame("n", json: #"{"found":false}"#)))

        XCTAssertFalse(report.slot.found)
        XCTAssertNil(report.slot.element, "nothing was found, so there is no addressable element")
    }

    func testActionabilityFlagsSurviveTheWireAndPreventTypingIntoAReadOnlyField() throws {
        let json = #"{"found":true,"role":"textbox","box":{"x":1,"y":2,"width":100,"height":20},"isVisible":true,"isEnabled":true,"isEditable":false,"receivesEvents":true,"isStable":true}"#
        let report = try XCTUnwrap(EngineElementBoxReport.parse(frame("n", json: json)))
        let element = try XCTUnwrap(report.slot.element)
        XCTAssertTrue(element.isActionable)
        XCTAssertFalse(element.canType)
    }

    func testAnObscuredMovingOrDisabledTargetIsNotActionable() {
        let box = EngineElementHandles.Box(x: 1, y: 2, width: 100, height: 20)
        XCTAssertFalse(EngineElementBox(role: "button", box: box, isVisible: false).isActionable)
        XCTAssertFalse(EngineElementBox(role: "button", box: box, isEnabled: false).isActionable)
        XCTAssertFalse(EngineElementBox(role: "button", box: box, receivesEvents: false).isActionable)
        XCTAssertFalse(EngineElementBox(role: "button", box: box, isStable: false).isActionable)
        XCTAssertFalse(EngineElementBox(role: "button", box: .init(x: .nan, y: 0, width: 10, height: 10)).isActionable)
        XCTAssertFalse(EngineElementBox(role: "button", box: .init(x: 0, y: 0, width: 0, height: 10)).isActionable)
    }

    func testLegacyReportsDecodeButMalformedActionabilityIsRefused() throws {
        let legacy = #"{"found":true,"role":"textbox","box":{"x":1,"y":2,"width":100,"height":20}}"#
        let element = try XCTUnwrap(EngineElementBoxReport.parse(frame("n", json: legacy))?.slot.element)
        XCTAssertTrue(element.canType)
        let malformed = #"{"found":true,"role":"textbox","isEditable":"yes"}"#
        XCTAssertNil(EngineElementBoxReport.parse(frame("n", json: malformed)))
    }

    /// A handle that resolves to an element with no box is an absence too — the same rule the element-list
    /// script applies when it excludes zero-area elements, because a click needs a point.
    func testAFoundElementWithNoBoxIsAnAbsence() throws {
        let withNull = try XCTUnwrap(
            EngineElementBoxReport.parse(frame("n", json: #"{"found":true,"role":"button","box":null}"#))
        )
        XCTAssertNil(withNull.slot.element, "found but unmeasurable is not addressable")

        let withoutKey = try XCTUnwrap(
            EngineElementBoxReport.parse(frame("n", json: #"{"found":true,"role":"button"}"#))
        )
        XCTAssertNil(withoutKey.slot.element, "a missing box is the same absence as a null one")
    }

    // MARK: Rejecting what is not ours

    func testRejectsAMalformedBodyRatherThanHalfReturningIt() {
        let rejected = [
            "not json",
            "{",
            "[]",
            "42",
            #"{"role":"button"}"#,
            #"{"found":"yes"}"#,
            #"{"found":true,"box":"not an object"}"#,
        ]
        for json in rejected {
            XCTAssertNil(
                EngineElementBoxReport.parse(frame("n", json: json)),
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
            "\(sentinel):{\"found\":false}",
            // The other three reads must not be mistaken for this one — none of the sentinels is a prefix
            // of another, so each parser takes only its own traffic.
            "\(EnginePageTextReport.sentinel)abc:42:hello",
            "\(EngineDistilledDOMReport.sentinel)n:{\"found\":false}",
            "\(EngineElementHandlesReport.sentinel)n:{\"elements\":[],\"is_truncated\":false}",
        ]
        for message in rejected {
            XCTAssertNil(EngineElementBoxReport.parse(message), "must not accept \(message.debugDescription)")
        }
    }

    /// And the converse: the element-list parser must not swallow a box report, exactly as each of the other
    /// parsers takes only its own sentinel.
    func testTheElementHandlesParserDoesNotAcceptABoxReport() {
        XCTAssertNil(EngineElementHandlesReport.parse(frame("n", json: #"{"found":false}"#)))
    }

    // MARK: The shared frame

    func testTheFrameSplitsOnlyAtTheFirstColon() throws {
        let message = "\(sentinel)nonce:a:b:c"
        let frame = try XCTUnwrap(EngineConsoleReport.parse(message, sentinel: sentinel))

        XCTAssertEqual(frame.sentinel, sentinel)
        XCTAssertEqual(frame.nonce, "nonce")
        XCTAssertEqual(frame.body, "a:b:c", "only the first colon separates the nonce from the body")
    }

    func testAFrameWithNoNonceIsNotAFrame() {
        XCTAssertNil(EngineConsoleReport.parse("\(sentinel):body", sentinel: sentinel))
        XCTAssertNil(EngineConsoleReport.parse("\(sentinel)", sentinel: sentinel))
        XCTAssertNil(EngineConsoleReport.parse("\(sentinel)no-colon", sentinel: sentinel))
    }

    /// Routing by sentinel: offered the whole family, the frame carries whichever sentinel matched, so the
    /// dispatch hands it to the right report without re-checking every prefix itself.
    func testTheFrameCarriesTheSentinelThatMatchedWithinTheFamily() throws {
        let sentinels = [
            EngineDistilledDOMReport.sentinel,
            EngineElementHandlesReport.sentinel,
            EngineElementBoxReport.sentinel,
        ]

        let box = try XCTUnwrap(EngineConsoleReport.parse("\(sentinel)n:{}", sentinels: sentinels))
        XCTAssertEqual(box.sentinel, sentinel, "the box sentinel is the one that matched")

        let handles = try XCTUnwrap(
            EngineConsoleReport.parse("\(EngineElementHandlesReport.sentinel)n:{}", sentinels: sentinels)
        )
        XCTAssertEqual(handles.sentinel, EngineElementHandlesReport.sentinel)

        XCTAssertNil(EngineConsoleReport.parse("not ours at all", sentinels: sentinels))
    }
}
