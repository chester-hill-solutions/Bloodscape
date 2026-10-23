import Foundation
import XCTest

@testable import AgentSurface

/// The parser is the outer edge of a listener that every page on the user's machine can reach.
///
/// The failure these tests guard is not a crash — it is a request that parses *successfully* into
/// something we did not intend, because two parsers disagreed about where it ended. That is how
/// request smuggling and parser desync work, and the whole point of parsing a closed subset (plan
/// §4 S4) is that there is no second interpretation to disagree with. So the tests concentrate on
/// what is refused, and on the boundary between one request and the next.
final class HTTPRequestParserTests: XCTestCase {

    // MARK: Helpers

    private func parse(_ raw: String) -> Result<HTTPRequest, HTTPParseFailure> {
        HTTPRequestParser.parse(Data(raw.utf8))
    }

    private func unwrap(_ raw: String, file: StaticString = #filePath, line: UInt = #line) throws -> HTTPRequest {
        let result = parse(raw)
        guard case .success(let request) = result else {
            XCTFail("expected a request, got \(result)", file: file, line: line)
            throw XCTSkip("parse failed")
        }
        return request
    }

    private func failure(_ raw: String) -> HTTPParseFailure? {
        if case .failure(let failure) = parse(raw) { return failure }
        return nil
    }

    // MARK: A well-formed request

    func testParsesASimplePost() throws {
        let request = try unwrap(
            "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:8765\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}"
        )
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/mcp")
        XCTAssertEqual(request.headers["host"], "127.0.0.1:8765")
        XCTAssertEqual(request.headers["content-type"], "application/json")
        XCTAssertEqual(request.body, Data("{}".utf8))
    }

    func testLowerCasesHeaderNamesAndTrimsValues() throws {
        let request = try unwrap("GET /x HTTP/1.1\r\nHOST: h\r\nX-Foo:   bar\t \r\n\r\n")
        XCTAssertEqual(request.headers["host"], "h")
        XCTAssertEqual(request.headers["x-foo"], "bar", "values are trimmed of surrounding OWS")
    }

    func testNoContentLengthMeansAnEmptyBody() throws {
        let request = try unwrap("DELETE /mcp HTTP/1.1\r\nHost: h\r\n\r\n")
        XCTAssertEqual(request.body.count, 0)
    }

    func testContentLengthZeroMeansAnEmptyBody() throws {
        let request = try unwrap("POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 0\r\n\r\n")
        XCTAssertEqual(request.body.count, 0)
    }

    // MARK: Incomplete — never consume a partial request as whole

    func testEmptyBufferIsIncomplete() {
        XCTAssertEqual(failure(""), .incomplete)
    }

    func testPartialRequestLineIsIncomplete() {
        XCTAssertEqual(failure("GET /healthz HTTP/1."), .incomplete)
    }

    func testHeadersWithoutTerminatorAreIncomplete() {
        XCTAssertEqual(failure("GET /healthz HTTP/1.1\r\nHost: localhost:8765"), .incomplete)
    }

    func testPartialBodyIsIncomplete() {
        XCTAssertEqual(
            failure("POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 5\r\n\r\n{\"a\""),
            .incomplete,
            "four of the five promised body bytes must not be handed on as a whole request"
        )
    }

    func testBodyArrivesInTwoReads() throws {
        let head = "POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 5\r\n\r\n"
        XCTAssertEqual(failure(head + "hell"), .incomplete)
        let request = try unwrap(head + "hello")
        XCTAssertEqual(request.body, Data("hello".utf8))
    }

    // MARK: Closed subset — framing

    func testTransferEncodingIsRefused() {
        XCTAssertEqual(
            failure("POST /mcp HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n"),
            .unsupportedTransferEncoding("chunked")
        )
    }

    func testTransferEncodingIsRefusedEvenWithContentLength() {
        // The dangerous shape: two framing headers. We refuse the presence of Transfer-Encoding
        // rather than pick a winner, because the disagreement is the vulnerability.
        XCTAssertEqual(
            failure("POST /mcp HTTP/1.1\r\nHost: h\r\nTransfer-Encoding: identity\r\nContent-Length: 2\r\n\r\n{}"),
            .unsupportedTransferEncoding("identity")
        )
    }

    func testConflictingContentLengthIsRefused() {
        XCTAssertEqual(
            failure("POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\nabc"),
            .conflictingContentLength
        )
    }

    func testIdenticalContentLengthDuplicatesCollapse() throws {
        let request = try unwrap(
            "POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n{}"
        )
        XCTAssertEqual(request.body, Data("{}".utf8))
    }

    func testNonNumericContentLengthIsRefused() {
        XCTAssertEqual(failure("POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: abc\r\n\r\n"), .malformedLine)
    }

    func testBodyOverTheLimitIsRefusedBeforeItArrives() {
        // Refused on the declared length alone: we never allocate or wait for a body we will not
        // accept.
        XCTAssertEqual(
            failure("POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 5000000\r\n\r\n"),
            .bodyTooLarge(limit: HTTPRequestParser.maxBodyBytes)
        )
    }

    func testUnparseableButNumericContentLengthIsTreatedAsTooLarge() {
        XCTAssertEqual(
            failure("POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 99999999999999999999\r\n\r\n"),
            .bodyTooLarge(limit: HTTPRequestParser.maxBodyBytes)
        )
    }

    // MARK: Closed subset — versions and target forms

    /// Decision: `HTTP/1.0` is **refused**, not accepted. It is a second framing model — the body is
    /// delimited by connection close and `Host` is optional — and accepting it would mean
    /// understanding a second way for a request to end, which is exactly the surface S4 closes off.
    /// Nothing here needs it: MCP over HTTP and every command-line client speak 1.1.
    func testHTTP10IsRefused() {
        XCTAssertEqual(failure("GET /healthz HTTP/1.0\r\nHost: h\r\n\r\n"), .unsupportedVersion("HTTP/1.0"))
    }

    func testHTTP20IsRefused() {
        XCTAssertEqual(failure("GET /healthz HTTP/2.0\r\nHost: h\r\n\r\n"), .unsupportedVersion("HTTP/2.0"))
    }

    func testNonHTTPVersionIsMalformed() {
        XCTAssertEqual(failure("GET /healthz FTP/1.1\r\nHost: h\r\n\r\n"), .malformedLine)
    }

    func testAbsoluteFormTargetIsRefused() {
        // An absolute-form target names a host of its own, which can disagree with the Host header
        // the validator checks. Refusing the form removes the disagreement.
        XCTAssertEqual(failure("GET http://evil.com/mcp HTTP/1.1\r\nHost: 127.0.0.1:8765\r\n\r\n"), .malformedLine)
    }

    func testConnectIsRefused() {
        XCTAssertEqual(failure("CONNECT evil.com:443 HTTP/1.1\r\nHost: h\r\n\r\n"), .malformedLine)
    }

    func testAsteriskTargetIsRefused() {
        XCTAssertEqual(failure("OPTIONS * HTTP/1.1\r\nHost: h\r\n\r\n"), .malformedLine)
    }

    func testDoubleSpaceInRequestLineIsRefused() {
        XCTAssertEqual(failure("GET  /healthz HTTP/1.1\r\nHost: h\r\n\r\n"), .malformedLine)
    }

    // MARK: Closed subset — header lines

    func testObsFoldIsRefused() {
        XCTAssertEqual(failure("GET / HTTP/1.1\r\nHost: h\r\nX-Fold: a\r\n\tb\r\n\r\n"), .malformedLine)
    }

    func testSpaceBeforeColonIsRefused() {
        XCTAssertEqual(failure("GET / HTTP/1.1\r\nHost : h\r\n\r\n"), .malformedLine)
    }

    func testHeaderNameWithNonTokenCharacterIsRefused() {
        XCTAssertEqual(failure("GET / HTTP/1.1\r\nX Bad: h\r\n\r\n"), .malformedLine)
    }

    func testLFOnlyLineEndingsAreRefused() {
        XCTAssertEqual(failure("GET /healthz HTTP/1.1\nHost: h\n\n"), .malformedLine)
    }

    func testDuplicateHostHeaderIsRefused() {
        XCTAssertEqual(failure("GET / HTTP/1.1\r\nHost: a\r\nHost: b\r\n\r\n"), .duplicateHostHeader)
    }

    func testOtherDuplicateHeadersCollapseFirstWins() throws {
        let request = try unwrap("GET / HTTP/1.1\r\nHost: h\r\nX-A: 1\r\nX-A: 2\r\n\r\n")
        XCTAssertEqual(request.headers["x-a"], "1")
    }

    func testHeaderBlockOverTheLimitIsRefused() {
        let raw = "GET / HTTP/1.1\r\n" + String(repeating: "X-Pad: a\r\n", count: 2_000) + "\r\n"
        XCTAssertEqual(failure(raw), .headerTooLarge(limit: HTTPRequestParser.maxHeaderBytes))
    }

    func testAnOversizedUnterminatedHeaderStreamIsRefusedRatherThanAccumulated() {
        XCTAssertEqual(
            failure(String(repeating: "A", count: 20_000)),
            .headerTooLarge(limit: HTTPRequestParser.maxHeaderBytes)
        )
    }

    func testALargeButLegalHeaderBlockIsAccepted() throws {
        let raw = "GET / HTTP/1.1\r\nHost: h\r\n" + String(repeating: "X-Pad: a\r\n", count: 700) + "\r\n"
        XCTAssertNotNil(try? unwrap(raw), "a header block under the cap must still be served")
    }

    // MARK: Path and query

    func testPercentDecodesThePath() throws {
        let request = try unwrap("GET /a%20b HTTP/1.1\r\nHost: h\r\n\r\n")
        XCTAssertEqual(request.path, "/a b")
    }

    func testMalformedPercentEscapeIsRefused() {
        XCTAssertEqual(failure("GET /%zz HTTP/1.1\r\nHost: h\r\n\r\n"), .malformedLine)
    }

    func testQueryIsSplitIntoADictionary() throws {
        let request = try unwrap("GET /s?q=hello&limit=10 HTTP/1.1\r\nHost: h\r\n\r\n")
        XCTAssertEqual(request.query, ["q": "hello", "limit": "10"])
    }

    /// Decision on repeated keys: **first wins**. A dictionary holds one value per key, so the
    /// ambiguity has to be resolved one way; resolving it the same way every time — and toward the
    /// value that appeared first — stops a smuggled trailing parameter from quietly overriding one
    /// an earlier check already saw.
    func testRepeatedQueryKeyKeepsTheFirstValue() throws {
        let request = try unwrap("GET /s?a=1&a=2&a=3 HTTP/1.1\r\nHost: h\r\n\r\n")
        XCTAssertEqual(request.query["a"], "1")
    }

    func testQueryValueMayBeEmpty() throws {
        let request = try unwrap("GET /s?flag&other= HTTP/1.1\r\nHost: h\r\n\r\n")
        XCTAssertEqual(request.query, ["flag": "", "other": ""])
    }

    /// A query string is not form data: `+` is a literal plus (RFC 3986 sub-delim), not a space.
    /// Converting it would be an HTML-form rule, and this server speaks no forms — it refuses the
    /// form content type outright.
    func testPlusInAQueryValueIsLiteral() throws {
        let request = try unwrap("GET /s?q=a+b HTTP/1.1\r\nHost: h\r\n\r\n")
        XCTAssertEqual(request.query["q"], "a+b")
    }

    // MARK: Pipelining

    /// Decision on trailing bytes: the body is **exactly** the framed bytes, and a second request in
    /// the same buffer is left unconsumed and counted, never appended to the first body. A caller
    /// that sees `consumedByteCount < buffer.count` is looking at pipelined input and should refuse
    /// it — silently absorbing it is how desync begins.
    func testAPipelinedSecondRequestIsNotAppendedToTheBody() throws {
        let first = "POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 2\r\n\r\n{}"
        let second = "POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 2\r\n\r\n{}"
        let buffer = Data((first + second).utf8)

        let outcome = try XCTUnwrap(
            try? HTTPRequestParser.parseWithConsumedByteCount(buffer).get(),
            "the first request must parse"
        )
        XCTAssertEqual(outcome.request.body, Data("{}".utf8), "the second request must never enter the first body")
        XCTAssertEqual(outcome.consumedByteCount, first.utf8.count)
        XCTAssertLessThan(outcome.consumedByteCount, buffer.count, "the pipelined remainder must be visible to the caller")
    }

    func testFrozenParseAlsoLeavesTrailingBytesOutOfTheBody() throws {
        let raw = "POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 2\r\n\r\n{}GET /healthz HTTP/1.1\r\n\r\n"
        let request = try unwrap(raw)
        XCTAssertEqual(request.body, Data("{}".utf8))
    }

    func testConsumedCountMatchesTheWholeBufferForASingleRequest() throws {
        let raw = "POST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 2\r\n\r\n{}"
        let outcome = try XCTUnwrap(try? HTTPRequestParser.parseWithConsumedByteCount(Data(raw.utf8)).get())
        XCTAssertEqual(outcome.consumedByteCount, raw.utf8.count)
    }

    func testTrailingBytesAfterABodylessRequestAreLeftUnconsumed() throws {
        let raw = "GET /healthz HTTP/1.1\r\nHost: h\r\n\r\nPOST /mcp HTTP/1.1\r\nHost: h\r\nContent-Length: 2\r\n\r\n{}"
        let outcome = try XCTUnwrap(try? HTTPRequestParser.parseWithConsumedByteCount(Data(raw.utf8)).get())
        XCTAssertEqual(outcome.request.method, "GET")
        XCTAssertEqual(outcome.request.body.count, 0)
        XCTAssertLessThan(outcome.consumedByteCount, raw.utf8.count)
    }
}
