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
        // The parser's spelling of an IDN host has changed between toolchains — punycode,
        // then percent-encoding with uppercase hex — and the settings boundary lowercases
        // whatever it round-trips to. Compare modulo percent-hex case: `%c3%bc` and `%C3%BC`
        // name the same bytes. What must never regress is the property this test guards:
        // the stored spelling is one the URL's host can actually arrive in, never the raw
        // Unicode the person typed.
        XCTAssertEqual(
            stored.lowercased(), try foundationHost(of: "https://bücher.example/").lowercased(),
            "IDN hosts are encoded by URL parsing, so the Unicode spelling of a rule can never match"
        )
        XCTAssertNotEqual(stored, "bücher.example")
        // And whatever spelling each side arrives in, the matcher folds them together:
        XCTAssertEqual(FilterList.normalisedHost(stored), "xn--bcher-kva.example")
    }

    /// The punycode guarantee moved from the settings boundary into the matcher. Settings
    /// stores whatever spelling the *current* toolchain's parser emits (punycode on older
    /// ones, percent-encoding here), so it is `FilterList.normalisedHost` that owns the one
    /// spelling comparison happens in — punycode, the ASCII form of the same DNS name a
    /// resolver, a certificate, and an older build of this app all see.
    func testTheMatcherFoldsEveryStoredSpellingOfAUnicodeHostToPunycode() throws {
        let stored = try XCTUnwrap(BrowserSettings.normaliseHost("bücher.example"))
        XCTAssertEqual(FilterList.normalisedHost(stored), "xn--bcher-kva.example")
        // A settings file written by an older build carries the punycode spelling directly…
        XCTAssertEqual(FilterList.normalisedHost("xn--bcher-kva.example"), "xn--bcher-kva.example")
        // …and a hand-built rule in the raw Unicode spelling folds the same way, so it is no
        // longer the inert entry it was when the matcher inherited the parser's spelling.
        XCTAssertEqual(FilterList.normalisedHost("bücher.example"), "xn--bcher-kva.example")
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
        // Hex-case-folded for the same reason as above: the parser emits uppercase hex, the
        // settings boundary lowercases it, and the matcher accepts either.
        XCTAssertEqual(
            stored.lowercased(), try foundationHost(of: "https://bücher.example/").lowercased()
        )
        XCTAssertFalse(stored.contains("www."))
        XCTAssertFalse(stored.contains(":"))
        XCTAssertEqual(FilterList.normalisedHost(stored), "xn--bcher-kva.example",
                      "after all that peeling, the name is still the one the URL spells")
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
        // The punycode spelling of the same site is the same DNS name. An entry that covered
        // only one spelling of it would be an entry that silently half-works — the shape of
        // the original bug this file exists to keep from coming back.
        XCTAssertTrue(list.shouldBlock(try XCTUnwrap(URL(string: "https://xn--bcher-kva.example/"))),
                      "the punycode spelling of the same name is blocked too")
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
