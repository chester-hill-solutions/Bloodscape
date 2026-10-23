import XCTest

@testable import BaseKit

/// The seam between *what a person types into the blocklist* and *what the matcher compares
/// against*.
///
/// Two types have to agree here — `BrowserSettings.normaliseHost` decides the stored spelling, and
/// `FilterList` decides what a URL's host looks like — and nothing in either type's own tests would
/// notice if they disagreed. These tests exist because they did: a Unicode entry was accepted and
/// could never match anything, which is the worst failure a blocklist entry can have, because it
/// looks like it worked.
final class BlocklistHostTests: XCTestCase {

    // MARK: The stored spelling must be the matched spelling

    /// The host Foundation will report for a Unicode URL, which is the only spelling a rule can
    /// ever match.
    private func foundationHost(of urlString: String) throws -> String {
        try XCTUnwrap(URL(string: urlString)?.host(), "\(urlString) should parse to a host")
    }

    func testUnicodeHostIsStoredInTheSpellingTheURLWillUse() throws {
        let stored = try XCTUnwrap(BrowserSettings.normaliseHost("bücher.example"))
        XCTAssertEqual(
            stored, try foundationHost(of: "https://bücher.example/"),
            "IDN hosts are encoded by URL parsing, so the Unicode spelling of a rule can never match"
        )
    }

    func testUnicodeHostIsStoredAsThePunycodeForm() throws {
        XCTAssertEqual(
            try XCTUnwrap(BrowserSettings.normaliseHost("bücher.example")),
            "xn--bcher-kva.example"
        )
    }

    /// Punycode is ASCII, so it must survive the encoding branch untouched rather than being
    /// mangled by a second pass.
    func testPunycodeHostIsAcceptedUnchanged() throws {
        XCTAssertEqual(
            try XCTUnwrap(BrowserSettings.normaliseHost("xn--bcher-kva.example")),
            "xn--bcher-kva.example"
        )
    }

    func testMixedCaseAndCredentialsAndPortAreStrippedFromAUnicodeHost() throws {
        let stored = try XCTUnwrap(
            BrowserSettings.normaliseHost("HTTPS://WWW.Bücher.Example:8443/path?q=1#frag")
        )
        XCTAssertEqual(stored, try foundationHost(of: "https://bücher.example/"))
        XCTAssertFalse(stored.contains("www."))
        XCTAssertFalse(stored.contains(":"))
    }

    // MARK: An accepted entry must actually block

    /// The whole point, end to end across the two types: add a Unicode host the way the settings
    /// UI does, build the rule the way `BrowserController.compileFilter` does, and then ask the
    /// matcher about the URL a browser would really be loading.
    func testAnAddedUnicodeHostBlocksTheURLItNames() throws {
        var settings = BrowserSettings.default
        XCTAssertTrue(settings.addBlockedHost("bücher.example"))

        let rules = settings.additionalBlockedHosts
            .compactMap(BrowserSettings.normaliseHost)
            .map { FilterRule(kind: .hostSuffix($0)) }
        let list = FilterList(rules: rules)

        XCTAssertTrue(list.shouldBlock(try XCTUnwrap(URL(string: "https://bücher.example/"))))
        XCTAssertTrue(list.shouldBlock(try XCTUnwrap(URL(string: "https://ads.bücher.example/"))))
        XCTAssertFalse(list.shouldBlock(try XCTUnwrap(URL(string: "https://example.com/"))))
    }

    // MARK: The guard that keeps a bad stored host from blocking a whole TLD

    /// `compileFilter` re-validates every stored host, so a hand-edited `settings.json` containing
    /// `"com"` cannot turn one line into "block the entire `.com` TLD". That guard depends on this
    /// function refusing a bare label — if this ever starts returning `"com"`, the guard silently
    /// stops working.
    func testABareTLDIsRejected() {
        XCTAssertNil(BrowserSettings.normaliseHost("com"))
        XCTAssertNil(BrowserSettings.normaliseHost("localhost-ish"))
        XCTAssertEqual(BrowserSettings.normaliseHost("localhost"), "localhost")
    }

    /// Known and deliberately *not* fixed: a dotted public suffix is accepted, so blocking
    /// `co.uk` blocks every `*.co.uk` site. Rejecting it needs a public-suffix list, which is a
    /// real dependency this version does not have. Pinned here so the behaviour is a decision
    /// rather than a surprise; the allowed-hosts list is the escape hatch.
    func testADottedPublicSuffixIsAcceptedAndOverBlocks() throws {
        let suffix = try XCTUnwrap(BrowserSettings.normaliseHost("co.uk"))
        XCTAssertEqual(suffix, "co.uk")

        let list = FilterList(rules: [FilterRule(kind: .hostSuffix(suffix))])
        XCTAssertTrue(list.shouldBlock(try XCTUnwrap(URL(string: "https://bbc.co.uk/"))))
    }
}
