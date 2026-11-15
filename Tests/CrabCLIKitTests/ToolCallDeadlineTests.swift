import XCTest
@testable import CrabCLIKit

final class ToolCallDeadlineTests: XCTestCase {
    func testOrdinaryInputAndReadsHaveABoundedDeadline() {
        for tool in ["press_key", "click", "get_page_text", "set_field"] {
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: [:]), 30)
        }
    }

    func testAdvertisedNavigationBudgetsFitInsideTheTransportDeadline() {
        for tool in ["wait_for_navigation", "wait_for_load_state", "wait_for_selector",
                     "wait_for_rows", "wait_for_content_quiet"] {
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: [:]), 35)
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: ["timeout_ms": "40000"]), 45)
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: ["timeout_ms": "120000"]), 125)
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: ["timeout_ms": "999999999"]), 125)
        }
    }

    /// A run's deadline follows the budget its caller chose for the whole envelope — default 60 s —
    /// not the 30 s an ordinary call gets, or a multi-step run would be cut off mid-envelope by the
    /// transport that was supposed to carry it.
    func testARunGetsItsAdvertisedBudgetPlusTheWaitMargin() {
        XCTAssertEqual(ToolCallDeadline.seconds(tool: "run", arguments: [:]), 65)
        XCTAssertEqual(ToolCallDeadline.seconds(tool: "run", arguments: ["timeout_ms": "60000"]), 65)
        XCTAssertEqual(ToolCallDeadline.seconds(tool: "run", arguments: ["timeout_ms": "120000"]), 125)
        XCTAssertEqual(ToolCallDeadline.seconds(tool: "run", arguments: ["timeout_ms": "999999999"]), 125)
        XCTAssertEqual(ToolCallDeadline.seconds(tool: "run", arguments: ["timeout_ms": "1"]), 5.001)
    }

    func testPeopleStillHaveTheFullApprovalWindow() {
        for tool in ["ask_user", "request_permission"] {
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: [:]), 305)
        }
    }
}
