import XCTest

@testable import BaseKit

final class SelectionActionTests: XCTestCase {

    // MARK: url(from:)

    func testAnHTTPSSelectionIsAnAddress() {
        XCTAssertEqual(
            SelectionAction.url(from: "https://example.com/a?b=c"),
            URL(string: "https://example.com/a?b=c")
        )
        XCTAssertEqual(SelectionAction.url(from: "  http://example.com  "), URL(string: "http://example.com"))
    }

    /// A sentence, a path, a bare host, or another scheme is not something a person asked to open,
    /// and guessing would act on something they did not choose.
    func testEverythingElseIsNotAnAddress() {
        for text in [
            "",
            "   ",
            "this is a sentence",
            "/etc/hosts",
            "example.com",
            "javascript:alert(1)",
            "file:///etc/hosts",
            "data:text/html,hi",
            "https://",
        ] {
            XCTAssertNil(SelectionAction.url(from: text), "\(text.debugDescription) must not open as an address")
        }
    }

    // MARK: searchURL(for:engine:)

    func testSearchURLCollapsesWhitespaceAndEncodes() throws {
        let url = try XCTUnwrap(
            SelectionAction.searchURL(for: "  crab\n  browser  ", engine: .duckDuckGo)
        )
        XCTAssertEqual(url.absoluteString, "https://duckduckgo.com/?q=crab%20browser")
    }

    func testSearchURLIsNilForAWhitespaceSelection() {
        XCTAssertNil(SelectionAction.searchURL(for: "   \n  ", engine: .google))
    }

    func testSearchURLUsesTheChosenEngine() throws {
        let url = try XCTUnwrap(SelectionAction.searchURL(for: "x", engine: .startpage))
        XCTAssertTrue(url.absoluteString.hasPrefix("https://www.startpage.com/"), url.absoluteString)
    }
}
