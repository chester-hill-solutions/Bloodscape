import Foundation
import XCTest

@testable import AgentSurface

/// The validator is where the security actually lives.
///
/// The two named attacks in `AGENT-SURFACE.md` §7 are DNS rebinding and CSRF via simple requests,
/// and each of the five mitigations has a reject test and an accept test here, because a check with
/// no accept test is a check that might be refusing everything for the wrong reason.
final class HTTPRequestValidatorTests: XCTestCase {

    private let validator = HTTPRequestValidator(
        allowedHosts: ["127.0.0.1:8765", "localhost:8765"],
        allowedOrigins: ["https://crab.local"],
        token: "good-token"
    )

    // MARK: Helpers

    private func makeRequest(
        method: String = "POST",
        path: String = "/mcp",
        host: String? = "127.0.0.1:8765",
        origin: String? = nil,
        contentType: String? = "application/json",
        authorization: String? = "Bearer good-token",
        body: Data = Data(#"{"jsonrpc":"2.0"}"#.utf8)
    ) -> HTTPRequest {
        var headers: [String: String] = [:]
        if let host { headers["host"] = host }
        if let origin { headers["origin"] = origin }
        if let contentType { headers["content-type"] = contentType }
        if let authorization { headers["authorization"] = authorization }
        return HTTPRequest(method: method, path: path, query: [:], headers: headers, body: body)
    }

    private func verdict(_ request: HTTPRequest, sessionID: String? = nil) -> HTTPRejection? {
        if case .failure(let rejection) = validator.validate(request, sessionID: sessionID) { return rejection }
        return nil
    }

    private func verdict(
        _ request: HTTPRequest,
        sessionID: String?,
        policy: HTTPSessionPolicy
    ) -> HTTPRejection? {
        if case .failure(let rejection) = validator.validate(request, sessionID: sessionID, policy: policy) {
            return rejection
        }
        return nil
    }

    // MARK: 1. Host — the DNS-rebinding defence

    /// The single most important test in this file.
    ///
    /// A page on `evil.com` re-resolves its own hostname to `127.0.0.1`, so the request arrives at
    /// this listener with `Host: evil.com`. If this assertion ever fails, any web page the user
    /// visits can drive the browser; there is no second line of defence that catches it before the
    /// token, and the whole transport is a hole.
    func testForeignHostIsRefused() {
        XCTAssertEqual(
            verdict(makeRequest(host: "evil.com")),
            .badHost("evil.com"),
            "DNS-REBINDING HOLE: a request with a non-loopback Host was accepted. evil.com can "
                + "re-resolve to 127.0.0.1, so every web page could then drive the user's browser. "
                + "This is browser-exploitable — do not ship."
        )
    }

    func testIPv4LoopbackHostIsAccepted() {
        XCTAssertNil(verdict(makeRequest(host: "127.0.0.1:8765")))
    }

    func testLocalhostHostIsAccepted() {
        XCTAssertNil(verdict(makeRequest(host: "localhost:8765")))
    }

    func testMissingHostIsRefused() {
        XCTAssertEqual(verdict(makeRequest(host: nil)), .badHost(""))
    }

    /// Hostnames are case-insensitive, so a legitimate client may spell it any way; only the port
    /// distinguishes this listener from another local service. Both halves of that decision are
    /// tested here.
    func testHostComparisonIsCaseInsensitive() {
        XCTAssertNil(verdict(makeRequest(host: "LOCALHOST:8765")))
    }

    func testAllowlistEntriesAreNormalised() {
        let upper = HTTPRequestValidator(
            allowedHosts: ["LOCALHOST:8765"], allowedOrigins: [], token: "good-token"
        )
        if case .failure(let rejection) = upper.validate(makeRequest(host: "localhost:8765"), sessionID: nil) {
            XCTFail("an allowlist entry spelled in either case must match: \(rejection)")
        }
    }

    func testADifferentPortIsRefused() {
        XCTAssertEqual(verdict(makeRequest(host: "localhost:9999")), .badHost("localhost:9999"))
    }

    func testAHostWithoutAPortIsRefused() {
        // The listener's port is ephemeral and the allowlist names it, so a bare host cannot match.
        XCTAssertEqual(verdict(makeRequest(host: "localhost")), .badHost("localhost"))
    }

    func testUserinfoInHostIsRefused() {
        XCTAssertEqual(verdict(makeRequest(host: "localhost:8765@evil.com")), .badHost("localhost:8765@evil.com"))
    }

    func testIPv6LoopbackHostIsAccepted() {
        let v6 = HTTPRequestValidator(allowedHosts: ["[::1]:8765"], allowedOrigins: [], token: "good-token")
        if case .failure(let rejection) = v6.validate(makeRequest(host: "[::1]:8765"), sessionID: nil) {
            XCTFail("bracketed IPv6 loopback must be accepted: \(rejection)")
        }
        XCTAssertEqual(verdictFor(v6, makeRequest(host: "[::1]:9999")), .badHost("[::1]:9999"))
    }

    // MARK: 2. Origin

    func testForeignOriginIsRefused() {
        XCTAssertEqual(
            verdict(makeRequest(origin: "https://evil.com")),
            .badOrigin("https://evil.com"),
            "a page announcing a foreign Origin must be refused, or a simple request from it could land"
        )
    }

    /// Absent `Origin` is a CLI client, which sends none at all. Refusing it would break every
    /// legitimate client, so it must be allowed.
    func testAbsentOriginIsAccepted() {
        XCTAssertNil(verdict(makeRequest(origin: nil)))
    }

    func testNullOriginIsAccepted() {
        XCTAssertNil(verdict(makeRequest(origin: "null")))
    }

    func testAllowlistedOriginIsAccepted() {
        XCTAssertNil(verdict(makeRequest(origin: "https://crab.local")))
    }

    func testOriginComparisonIsCaseInsensitive() {
        XCTAssertNil(verdict(makeRequest(origin: "https://CRAB.local")))
    }

    func testAnEmptyOriginIsRefusedRatherThanTreatedAsAbsent() {
        XCTAssertEqual(verdict(makeRequest(origin: "")), .badOrigin(""))
    }

    // MARK: 3. Content-Type — forcing a preflight

    func testFormContentTypeIsRefused() {
        XCTAssertEqual(
            verdict(makeRequest(contentType: "application/x-www-form-urlencoded")),
            .wrongContentType("application/x-www-form-urlencoded"),
            "a simple form POST must be refused so the browser is forced to preflight, which we decline"
        )
    }

    func testTextPlainContentTypeIsRefused() {
        XCTAssertEqual(verdict(makeRequest(contentType: "text/plain")), .wrongContentType("text/plain"))
    }

    func testTextJSONIsRefused() {
        XCTAssertEqual(verdict(makeRequest(contentType: "text/json")), .wrongContentType("text/json"))
    }

    func testJSONContentTypeIsAccepted() {
        XCTAssertNil(verdict(makeRequest(contentType: "application/json")))
    }

    func testJSONContentTypeWithCharsetIsAccepted() {
        XCTAssertNil(verdict(makeRequest(contentType: "application/json; charset=utf-8")))
    }

    func testAMissingContentTypeOnAPostIsRefused() {
        XCTAssertEqual(verdict(makeRequest(contentType: nil)), .wrongContentType(nil))
    }

    // MARK: 4. Bearer token — never a cookie

    func testMissingAuthorizationIsMissingToken() {
        XCTAssertEqual(verdict(makeRequest(authorization: nil)), .missingToken)
    }

    func testWrongTokenIsBadToken() {
        XCTAssertEqual(verdict(makeRequest(authorization: "Bearer wrong")), .badToken)
    }

    func testTokenDifferingOnlyInTheFirstByteIsRefused() {
        XCTAssertEqual(verdict(makeRequest(authorization: "Bearer good-tokeX")), .badToken)
    }

    func testCorrectTokenIsAccepted() {
        XCTAssertNil(verdict(makeRequest(authorization: "Bearer good-token")))
    }

    func testBasicSchemeIsRefused() {
        XCTAssertEqual(verdict(makeRequest(authorization: "Basic good-token")), .badToken)
    }

    func testBareTokenWithoutASchemeIsRefused() {
        XCTAssertEqual(verdict(makeRequest(authorization: "good-token")), .badToken)
    }

    // MARK: healthz

    func testHealthzNeedsNoToken() {
        let request = makeRequest(
            method: "GET", path: HTTPRequestValidator.healthPath,
            contentType: nil, authorization: nil, body: Data()
        )
        XCTAssertNil(verdict(request), "the liveness endpoint answers without a token and leaks nothing")
    }

    func testHealthzStillRequiresAnAllowedHost() {
        let request = makeRequest(
            method: "GET", path: HTTPRequestValidator.healthPath,
            host: "evil.com", contentType: nil, authorization: nil, body: Data()
        )
        XCTAssertEqual(verdict(request), .badHost("evil.com"), "rebinding must not even reach the liveness probe")
    }

    func testHealthzStillChecksOrigin() {
        let request = makeRequest(
            method: "GET", path: HTTPRequestValidator.healthPath,
            origin: "https://evil.com", contentType: nil, authorization: nil, body: Data()
        )
        XCTAssertEqual(verdict(request), .badOrigin("https://evil.com"))
    }

    // MARK: Sessions

    private var policy: HTTPSessionPolicy {
        HTTPSessionPolicy(maxSessions: 4, liveSessionIDs: ["s1", "s2"])
    }

    func testUnknownSessionIsNoSuchSession() {
        XCTAssertEqual(verdict(makeRequest(), sessionID: "s3", policy: policy), .noSuchSession)
    }

    func testKnownSessionIsAccepted() {
        XCTAssertNil(verdict(makeRequest(), sessionID: "s1", policy: policy))
    }

    func testANewSessionIsAllowedUnderTheCap() {
        XCTAssertNil(verdict(makeRequest(), sessionID: nil, policy: policy))
    }

    func testANewSessionAtTheCapIsRefused() {
        let full = HTTPSessionPolicy(maxSessions: 4, liveSessionIDs: ["s1", "s2", "s3", "s4"])
        XCTAssertEqual(verdict(makeRequest(), sessionID: nil, policy: full), .tooManySessions(limit: 4))
    }

    func testARateLimitedClientIsRefused() {
        let limited = HTTPSessionPolicy(maxSessions: 4, liveSessionIDs: ["s1"], isRateLimited: true)
        XCTAssertEqual(verdict(makeRequest(), sessionID: "s1", policy: limited), .rateLimited)
    }

    func testDeleteWithoutASessionIsNoSuchSession() {
        let request = makeRequest(method: "DELETE", contentType: nil, body: Data())
        XCTAssertEqual(verdict(request, sessionID: nil, policy: policy), .noSuchSession)
    }

    func testDeleteWithAKnownSessionIsAccepted() {
        let request = makeRequest(method: "DELETE", contentType: nil, body: Data())
        XCTAssertNil(verdict(request, sessionID: "s1", policy: policy))
    }

    func testTheFrozenEntryPointStillAppliesTheStructuralSessionRule() {
        let request = makeRequest(method: "DELETE", contentType: nil, body: Data())
        XCTAssertEqual(verdict(request, sessionID: nil), .noSuchSession)
    }

    // MARK: Status codes

    func testStatusCodesMatchTheSpecification() {
        XCTAssertEqual(HTTPRejection.badHost("evil.com").status, 421)
        XCTAssertEqual(HTTPRejection.badOrigin("https://evil.com").status, 403)
        XCTAssertEqual(HTTPRejection.wrongContentType(nil).status, 415)
        XCTAssertEqual(HTTPRejection.missingToken.status, 401)
        XCTAssertEqual(HTTPRejection.badToken.status, 401)
        XCTAssertEqual(HTTPRejection.noSuchSession.status, 404)
        XCTAssertEqual(HTTPRejection.tooManySessions(limit: 4).status, 429)
        XCTAssertEqual(HTTPRejection.rateLimited.status, 429)
    }

    // MARK: No CORS headers, ever

    func testNoResponseHelperEverEmitsACORSHeader() {
        let rejections: [HTTPRejection] = [
            .badHost("evil.com"), .badOrigin("https://evil.com"), .wrongContentType(nil),
            .missingToken, .badToken, .noSuchSession, .tooManySessions(limit: 4), .rateLimited,
        ]
        for rejection in rejections {
            for name in rejection.responseHeaders.keys {
                XCTAssertFalse(
                    name.lowercased().hasPrefix("access-control-"),
                    "§7 non-negotiable 5: an Access-Control-Allow-* header is what lets a hostile "
                        + "page READ our replies, which the token and Host checks exist to prevent. "
                        + "Found \(name) on \(rejection)."
                )
            }
        }
    }

    // MARK: Constant-time comparison

    func testConstantTimeComparisonAcceptsEqualTokens() {
        XCTAssertTrue(HTTPRequestValidator.constantTimeEquals("good-token", "good-token"))
        XCTAssertTrue(HTTPRequestValidator.constantTimeEquals("", ""))
    }

    func testConstantTimeComparisonRejectsFirstByteDifference() {
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("bood-token", "good-token"))
    }

    func testConstantTimeComparisonRejectsLastByteDifference() {
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("good-tokem", "good-token"))
    }

    func testConstantTimeComparisonRejectsMiddleDifference() {
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("goodXtoken", "good-token"))
    }

    func testConstantTimeComparisonRejectsLengthDifference() {
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("good-toke", "good-token"))
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("good-tokens", "good-token"))
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("", "good-token"))
    }

    func testConstantTimeComparisonHandlesMultiByteTokens() {
        XCTAssertTrue(HTTPRequestValidator.constantTimeEquals("tök€n", "tök€n"))
        XCTAssertFalse(HTTPRequestValidator.constantTimeEquals("tök€n", "tok€n"))
    }

    // MARK: Helper for a one-off validator

    private func verdictFor(_ validator: HTTPRequestValidator, _ request: HTTPRequest) -> HTTPRejection? {
        if case .failure(let rejection) = validator.validate(request, sessionID: nil) { return rejection }
        return nil
    }
}
