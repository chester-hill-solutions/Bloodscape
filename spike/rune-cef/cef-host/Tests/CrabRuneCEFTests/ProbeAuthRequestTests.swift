import XCTest
@testable import CrabRuneCEF

@MainActor
final class ProbeAuthRequestTests: XCTestCase {
    func testResolveClearsBeforeReentrantCall() {
        var calls: [String] = []
        var completion: ProbeSingleUseCompletion<String>!
        completion = ProbeSingleUseCompletion { value in
            calls.append(value)
            XCTAssertFalse(completion.resolve("reentrant"))
        }

        XCTAssertTrue(completion.resolve("first"))
        XCTAssertFalse(completion.resolve("second"))
        XCTAssertEqual(calls, ["first"])
    }

    func testInvalidationResolutionCancelsOnce() {
        var cancellations = 0
        let completion = ProbeSingleUseCompletion<(String?, String?)> { credentials in
            if credentials.0 == nil { cancellations += 1 }
        }

        XCTAssertTrue(completion.resolve((nil, nil)))
        XCTAssertFalse(completion.resolve((nil, nil)))
        XCTAssertEqual(cancellations, 1)
    }

    func testResolvedCredentialsCannotBeReplacedByInvalidation() {
        var delivered: [(String?, String?)] = []
        let completion = ProbeSingleUseCompletion<(String?, String?)> { delivered.append($0) }

        XCTAssertTrue(completion.resolve(("user", "secret")))
        XCTAssertFalse(completion.resolve((nil, nil)))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(delivered.first?.0, "user")
        XCTAssertEqual(delivered.first?.1, "secret")
    }
}
