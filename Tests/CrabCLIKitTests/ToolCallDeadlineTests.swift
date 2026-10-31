import XCTest
@testable import CrabCLIKit

final class ToolCallDeadlineTests: XCTestCase {
    func testOrdinaryInputAndReadsHaveABoundedDeadline() {
        for tool in ["press_key", "click", "get_page_text", "set_field"] {
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: [:]), 30)
        }
    }

    func testAdvertisedNavigationBudgetsFitInsideTheTransportDeadline() {
        for tool in ["wait_for_navigation", "wait_for_load_state", "wait_for_selector"] {
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: [:]), 35)
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: ["timeout_ms": "120000"]), 125)
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: ["timeout_ms": "999999999"]), 125)
        }
    }

    func testPeopleStillHaveTheFullApprovalWindow() {
        for tool in ["ask_user", "request_permission"] {
            XCTAssertEqual(ToolCallDeadline.seconds(tool: tool, arguments: [:]), 305)
        }
    }
}
