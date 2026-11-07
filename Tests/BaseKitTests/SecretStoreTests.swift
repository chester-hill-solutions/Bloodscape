import XCTest
@testable import BaseKit

final class SecretStoreTests: XCTestCase {
    private func makeRef(
        profile: String = "profile-1",
        origin: String = "https://example.com",
        username: String = "person@example.com",
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> SecretRef {
        try XCTUnwrap(
            SecretRef(profileID: profile, origin: origin, username: username),
            "expected a valid secret reference",
            file: file,
            line: line
        )
    }

    func testRoundTrip() throws {
        let store = InMemorySecretStore()
        let ref = try makeRef()

        try store.set("correct horse battery staple", for: ref)

        XCTAssertEqual(try store.secret(for: ref), "correct horse battery staple")
    }

    func testMissingSecretIsNil() throws {
        let store = InMemorySecretStore()
        XCTAssertNil(try store.secret(for: try makeRef()))
    }

    func testProfilesAreIsolated() throws {
        let store = InMemorySecretStore()
        let first = try makeRef(profile: "profile-1")
        let second = try makeRef(profile: "profile-2")

        try store.set("one", for: first)
        try store.set("two", for: second)

        XCTAssertEqual(try store.secret(for: first), "one")
        XCTAssertEqual(try store.secret(for: second), "two")
    }

    func testOriginsAreIsolated() throws {
        let store = InMemorySecretStore()
        let first = try makeRef(origin: "https://example.com")
        let second = try makeRef(origin: "https://example.org")

        try store.set("example.com", for: first)
        try store.set("example.org", for: second)

        XCTAssertEqual(try store.secret(for: first), "example.com")
        XCTAssertEqual(try store.secret(for: second), "example.org")
    }

    func testUsernamesAreIsolated() throws {
        let store = InMemorySecretStore()
        let first = try makeRef(username: "alice")
        let second = try makeRef(username: "bob")

        try store.set("alice-secret", for: first)
        try store.set("bob-secret", for: second)

        XCTAssertEqual(try store.secret(for: first), "alice-secret")
        XCTAssertEqual(try store.secret(for: second), "bob-secret")
    }

    /// A Sendable clock the store's `now` closure can read while the test moves it.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date

        init(_ value: Date) { self.value = value }

        var now: Date {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func set(_ newValue: Date) {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }

    func testOverwriteReplacesTheValueAndUpdatesTheTimestamp() throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_000))
        let store = InMemorySecretStore(now: { clock.now })
        let ref = try makeRef()

        try store.set("old", for: ref)
        clock.set(Date(timeIntervalSince1970: 2_000))
        try store.set("new", for: ref)

        XCTAssertEqual(try store.secret(for: ref), "new")
        XCTAssertEqual(try store.list(profileID: "profile-1").first?.updatedAt,
                       Date(timeIntervalSince1970: 2_000))
    }

    func testDeleteIsIdempotent() throws {
        let store = InMemorySecretStore()
        let ref = try makeRef()
        try store.set("value", for: ref)

        try store.delete(ref)
        try store.delete(ref)

        XCTAssertNil(try store.secret(for: ref))
    }

    func testListReturnsMetadataAndNeverAValue() throws {
        let store = InMemorySecretStore()
        try store.set("secret-b", for: try makeRef(origin: "https://b.example", username: "b"))
        try store.set("secret-a", for: try makeRef(origin: "https://a.example", username: "a"))

        let listed = try store.list(profileID: "profile-1")

        XCTAssertEqual(listed.map(\.ref.origin), ["https://a.example", "https://b.example"])
        XCTAssertTrue(listed.allSatisfy { $0.ref.profileID == "profile-1" })
    }

    func testRefusesNonWebOrigins() {
        for origin in [
            "file:///etc/passwd",
            "javascript:alert(1)",
            "ftp://example.com",
            "data:text/html,hi",
            "chrome://settings",
            "",
        ] {
            XCTAssertNil(
                SecretRef(profileID: "profile-1", origin: origin, username: "person"),
                "\(origin) must not be a credential origin"
            )
        }
    }

    func testRefusesOriginsWithAPathOrQuery() {
        for origin in [
            "https://example.com/login",
            "https://example.com/?next=/",
            "https://example.com/#fragment",
            "https://user:pass@example.com",
        ] {
            XCTAssertNil(SecretRef(profileID: "profile-1", origin: origin, username: "person"))
        }
    }

    func testCanonicalisesTheOrigin() throws {
        XCTAssertEqual(
            try makeRef(origin: "HTTPS://Example.COM:443/").origin,
            "https://example.com"
        )
        XCTAssertEqual(
            try makeRef(origin: "http://Example.com:80").origin,
            "http://example.com"
        )
        XCTAssertEqual(
            try makeRef(origin: "http://example.com:8080/").origin,
            "http://example.com:8080"
        )
        XCTAssertEqual(
            try makeRef(origin: "https://[::1]:8443/").origin,
            "https://[::1]:8443"
        )
    }

    func testRefusesEmptyOrControlCharactersInIdentity() {
        XCTAssertNil(SecretRef(profileID: "", origin: "https://example.com", username: "person"))
        XCTAssertNil(SecretRef(profileID: "profile-1", origin: "https://example.com", username: ""))
        XCTAssertNil(SecretRef(profileID: "profile-1", origin: "https://example.com", username: "a\nb"))
        XCTAssertNil(SecretRef(profileID: "profile-1", origin: "https://example.com", username: "a\u{1F}b"))
    }

    func testDescriptionCarriesNoSecret() throws {
        let ref = try makeRef(origin: "https://example.com", username: "alice")
        XCTAssertEqual(ref.description, "https://example.com/alice")
    }

    func testOriginOfAPageURLKeepsOnlyTheOrigin() throws {
        XCTAssertEqual(
            SecretRef.origin(of: try XCTUnwrap(URL(string: "HTTPS://Example.COM:443/login?next=/"))),
            "https://example.com"
        )
        XCTAssertEqual(
            SecretRef.origin(of: try XCTUnwrap(URL(string: "http://example.com:8080/a/b"))),
            "http://example.com:8080"
        )
        XCTAssertNil(SecretRef.origin(of: try XCTUnwrap(URL(string: "file:///etc/passwd"))))
        XCTAssertNil(SecretRef.origin(of: try XCTUnwrap(URL(string: "javascript:alert(1)"))))
    }

    func testMatchFindsTheOnlyCredentialForAnOrigin() throws {
        let store = InMemorySecretStore()
        let ref = try makeRef(origin: "https://example.com", username: "alice")
        try store.set("value", for: ref)

        XCTAssertEqual(
            try store.match(profileID: "profile-1", origin: "https://example.com"),
            ref
        )
    }

    func testMatchRefusesAnAmbiguousOriginWithoutAUsername() throws {
        let store = InMemorySecretStore()
        try store.set("a", for: try makeRef(username: "alice"))
        try store.set("b", for: try makeRef(username: "bob"))

        XCTAssertThrowsError(
            try store.match(profileID: "profile-1", origin: "https://example.com")
        ) { error in
            XCTAssertEqual(error as? SecretLookupError, .ambiguous)
        }
        XCTAssertEqual(
            try store.match(profileID: "profile-1", origin: "https://example.com", username: "bob").username,
            "bob"
        )
    }

    func testMatchRefusesAnOriginWithNoCredential() throws {
        let store = InMemorySecretStore()

        XCTAssertThrowsError(
            try store.match(profileID: "profile-1", origin: "https://example.com")
        ) { error in
            XCTAssertEqual(error as? SecretLookupError, .noMatch)
        }
    }

    // Keychain access can prompt (and needs a signed, entitled process), so it is
    // opt-in rather than part of the default suite.
    func testKeychainRoundTripWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["CRAB_KEYCHAIN_TESTS"] == "1" else {
            throw XCTSkip("Set CRAB_KEYCHAIN_TESTS=1 to run Keychain integration tests")
        }

        let store = KeychainSecretStore(requireUserPresence: false)
        let profile = "test-\(UUID().uuidString)"
        let ref = try makeRef(profile: profile, origin: "https://example.com", username: "tester")
        defer { try? store.delete(ref) }

        try store.set("s3cret", for: ref)
        XCTAssertEqual(try store.secret(for: ref), "s3cret")
        XCTAssertEqual(try store.list(profileID: profile).map(\.ref), [ref])

        try store.delete(ref)
        XCTAssertNil(try store.secret(for: ref))
    }
}
