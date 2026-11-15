import BaseKit
import EngineBridge
import XCTest

/// The error page's copy is product text, so it is tested rather than eyeballed.
final class LoadFailureCopyTests: XCTestCase {

    private func failure(code: Int = 0, message: String = "", url: String = "https://example.com/") -> EngineLoadFailure {
        EngineLoadFailure(code: code, message: message, url: url)
    }

    func testHeadlineFallsBackWhenTheEngineSaysNothing() {
        XCTAssertEqual(LoadFailureCopy.headline(for: failure(message: "  ")),
                       "This page could not be loaded")
    }

    func testHeadlineUsesTheEngineMessageWhenThereIsOne() {
        XCTAssertEqual(LoadFailureCopy.headline(for: failure(message: "No internet connection")),
                       "No internet connection")
    }

    func testCodeLabelPrefersTheNumericCode() {
        XCTAssertEqual(LoadFailureCopy.codeLabel(for: failure(code: -106, message: "No internet connection")),
                       "Error -106")
    }

    func testCodeLabelFallsBackToAWordThenANeutralLabel() {
        XCTAssertEqual(LoadFailureCopy.codeLabel(for: failure(message: "ERR_NAME_NOT_RESOLVED")),
                       "ERR") // first token of the engine's message
        XCTAssertEqual(LoadFailureCopy.codeLabel(for: failure(message: "   ")), "Load failed")
    }

    func testConnectionFailureClassification() {
        XCTAssertTrue(LoadFailureCopy.isConnectionFailure(failure(message: "No internet connection")))
        XCTAssertTrue(LoadFailureCopy.isConnectionFailure(failure(message: "Connection timed out")))
        XCTAssertTrue(LoadFailureCopy.isConnectionFailure(failure(message: "Could not resolve host")))
        XCTAssertFalse(LoadFailureCopy.isConnectionFailure(failure(message: "Blocked by the filter list")))
        XCTAssertFalse(LoadFailureCopy.isConnectionFailure(failure(message: "")))
    }
}
