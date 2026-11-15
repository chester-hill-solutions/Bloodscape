import XCTest
@testable import Features

final class AppleScriptBridgeTests: XCTestCase {

    func testParseURL() {
        XCTAssertEqual(CrabOpenURLCommand.parseURL("https://example.com"), URL(string: "https://example.com"))
        XCTAssertEqual(CrabOpenURLCommand.parseURL("http://example.com/path"), URL(string: "http://example.com/path"))
        XCTAssertNil(CrabOpenURLCommand.parseURL("ftp://example.com"))
        XCTAssertNil(CrabOpenURLCommand.parseURL("").self)
        XCTAssertEqual(CrabOpenURLCommand.parseURL("example.com"), URL(string: "https://example.com"))
    }
}
