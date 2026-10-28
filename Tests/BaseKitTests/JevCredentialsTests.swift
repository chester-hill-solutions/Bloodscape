import Foundation
import XCTest

@testable import BaseKit

/// Credential resolution. The rules matter because the three carriers differ in endpoint, key **and**
/// model: pairing OpenCode's key with TypeSafe's model id (or the reverse) fails at the server, and the
/// failure would look like "Jev is broken" rather than "two fields were mixed up".
final class JevCredentialsTests: XCTestCase {
    private var authURL: URL!

    override func setUpWithError() throws {
        authURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("jev-auth-\(UUID().uuidString).json")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: authURL)
    }

    private func writeAuth(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: authURL)
    }

    private func resolve(_ environment: [String: String]) -> JevCredentials? {
        JevCredentials.resolve(environment: environment, openCodeAuthURL: authURL)
    }

    func testExplicitOpenCodeKeyWins() throws {
        try writeAuth(["opencode": ["type": "api", "key": "stored-key"]])
        let credentials = resolve([
            "OPENCODE_API_KEY": "env-key",
            "TYPESAFE_API_KEY": "typesafe-key",
        ])

        XCTAssertEqual(credentials?.carrier, .openCode)
        XCTAssertEqual(credentials?.apiKey, "env-key")
        XCTAssertEqual(credentials?.endpoint, JevCredentials.openCodeEndpoint)
        XCTAssertEqual(credentials?.model, "jev-1.13")
    }

    func testStoredOpenCodeKeyIsUsed() throws {
        try writeAuth(["opencode": ["type": "api", "key": "stored-key"]])

        let credentials = resolve([:])

        XCTAssertEqual(credentials?.carrier, .openCode)
        XCTAssertEqual(credentials?.apiKey, "stored-key")
    }

    func testSecondOpenCodeAccountSlotIsAFallback() throws {
        try writeAuth([
            "opencode": ["type": "api", "key": ""],
            "opencode-go": ["type": "api", "key": "second-slot"],
        ])

        XCTAssertEqual(resolve([:])?.apiKey, "second-slot")
    }

    func testTypeSafeIsTheFallbackWithItsOwnModel() {
        let credentials = resolve(["TYPESAFE_API_KEY": "typesafe-key"])

        XCTAssertEqual(credentials?.carrier, .typeSafe)
        XCTAssertEqual(credentials?.apiKey, "typesafe-key")
        XCTAssertEqual(credentials?.endpoint, JevCredentials.typeSafeEndpoint)
        XCTAssertEqual(credentials?.model, "jev-latest",
                       "TypeSafe takes its own alias; OpenCode's pinned id would be rejected")
    }

    func testOpenCodeWinsOverTypeSafeWhenBothExist() {
        let credentials = resolve([
            "OPENCODE_API_KEY": "env-key",
            "TYPESAFE_API_KEY": "typesafe-key",
        ])

        XCTAssertEqual(credentials?.carrier, .openCode)
    }

    /// The failure this ordering exists for: an expired key in `auth.json` shadowing a working key the
    /// person just exported. Environment wins, so the run does not fail on a stale file.
    func testExportedKeyBeatsStoredOpenCode() throws {
        try writeAuth(["opencode": ["type": "api", "key": "stale-stored-key"]])

        let credentials = resolve(["OPENROUTER_API_KEY": "sk-or-v1-working"])

        XCTAssertEqual(credentials?.carrier, .openRouter)
        XCTAssertEqual(credentials?.apiKey, "sk-or-v1-working")
    }

    func testOpenRouterCarriesItsOwnEndpointAndAlias() {
        let credentials = resolve(["OPENROUTER_API_KEY": "sk-or-v1-working"])

        XCTAssertEqual(credentials?.carrier, .openRouter)
        XCTAssertEqual(credentials?.endpoint, JevCredentials.openRouterEndpoint)
        XCTAssertEqual(credentials?.model, "~typesafe/jev-latest",
                       "OpenRouter maps jev-latest to its own moving alias")
    }

    func testOpenRouterWinsOverTypeSafe() {
        let credentials = resolve([
            "OPENROUTER_API_KEY": "sk-or-v1-working",
            "TYPESAFE_API_KEY": "typesafe-key",
        ])

        XCTAssertEqual(credentials?.carrier, .openRouter)
    }

    func testOpenRouterTransportCarriesAttributionHeaders() {
        let credentials = resolve(["OPENROUTER_API_KEY": "sk-or-v1-working"])!
        let transport = JevHTTPTransport(credentials: credentials)

        XCTAssertEqual(transport.extraHeaders["X-Title"], "CrabScape")
        XCTAssertEqual(transport.extraHeaders["HTTP-Referer"], "https://github.com/jkudish/jev-browser")
        XCTAssertTrue(JevHTTPTransport(credentials: JevCredentials(
            carrier: .typeSafe, apiKey: "k",
            endpoint: JevCredentials.typeSafeEndpoint, model: JevCredentials.typeSafeModel
        )).extraHeaders.isEmpty)
    }

    func testNothingConfiguredIsNil() {
        XCTAssertNil(resolve([:]))
    }

    func testBlankKeysAreIgnored() throws {
        try writeAuth(["opencode": ["type": "api", "key": "   "]])

        XCTAssertNil(resolve(["OPENCODE_API_KEY": "  ", "TYPESAFE_API_KEY": ""]))
    }

    func testUnreadableAuthFileDoesNotPreventTheFallback() throws {
        try Data("not json".utf8).write(to: authURL)

        XCTAssertEqual(resolve(["TYPESAFE_API_KEY": "typesafe-key"])?.carrier, .typeSafe)
    }

    func testTransportKeepsTheCarrierEndpoint() {
        let credentials = JevCredentials(
            carrier: .openCode, apiKey: "k",
            endpoint: JevCredentials.openCodeEndpoint, model: JevCredentials.openCodeModel
        )

        let transport = JevHTTPTransport(credentials: credentials)

        XCTAssertEqual(transport.endpoint, JevCredentials.openCodeEndpoint)
        XCTAssertEqual(transport.apiKey, "k")
    }
}
