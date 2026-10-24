import XCTest

@testable import EngineBridge

final class EngineSelectionReportTests: XCTestCase {

    func testParsesASelection() throws {
        let message = #"__crab_selection__{"text":"hello world","box":{"x":1,"y":2,"width":3,"height":4}}"#
        let report = try XCTUnwrap(EngineSelectionReport.parse(message))

        XCTAssertEqual(report.selection?.text, "hello world")
        XCTAssertEqual(report.selection?.box, EngineElementHandles.Box(x: 1, y: 2, width: 3, height: 4))
    }

    /// A cleared selection is a **report**, not silence: without it an action bar would float over
    /// text nobody has selected.
    func testParsesAClearedSelection() throws {
        let report = try XCTUnwrap(EngineSelectionReport.parse("__crab_selection__null"))
        XCTAssertNil(report.selection)
    }

    func testIgnoresOtherConsoleTraffic() {
        for message in [
            "just a log line",
            "__crab_page_text__abc:12:hi",
            "__crab_distilled_dom__abc:{}",
            "__crab_selection__not json",
            "__crab_selection__{\"text\":\"missing box\"}",
        ] {
            XCTAssertNil(EngineSelectionReport.parse(message), "\(message.debugDescription) is not a selection report")
        }
    }
}
