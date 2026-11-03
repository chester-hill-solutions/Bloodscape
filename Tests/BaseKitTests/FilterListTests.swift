import XCTest

@testable import BaseKit

final class FilterListTests: XCTestCase {

    private func url(_ string: String) -> URL { URL(string: string)! }

    private func list(_ kinds: FilterRule.Kind...) -> FilterList {
        FilterList(rules: kinds.map { FilterRule(kind: $0) })
    }

    // MARK: Host suffixes — the boundary that matters most

    func testHostSuffixMatchesTheHostItself() {
        let filter = list(.hostSuffix("tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "tracker.com"))
        XCTAssertTrue(filter.shouldBlock(url("https://tracker.com/x")))
    }

    func testHostSuffixMatchesASubdomain() {
        let filter = list(.hostSuffix("tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "ads.tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "a.b.c.tracker.com"), "depth must not matter")
        XCTAssertTrue(filter.shouldBlock(url("https://ads.tracker.com/x")))
    }

    /// The single most important property of the matcher. A suffix rule implemented with a bare
    /// `hasSuffix` over-blocks every domain that merely *ends with* the text, which is how an ad
    /// blocker ends up taking down unrelated sites.
    func testHostSuffixDoesNotMatchALongerUnrelatedDomain() {
        let filter = list(.hostSuffix("tracker.com"))
        for host in ["nottracker.com", "xxtracker.com", "evil-tracker.com", "mytracker.com"] {
            XCTAssertFalse(filter.shouldBlock(host: host), "\(host) must not match a tracker.com suffix rule")
        }
    }

    /// A name that *contains* the suffix but is not under it. `hasSuffix` happens to reject this
    /// one, but a naive `contains`-based matcher would not, so it is pinned down explicitly.
    func testHostSuffixDoesNotMatchADomainThatMerelyContainsTheSuffix() {
        let filter = list(.hostSuffix("tracker.com"))
        XCTAssertFalse(filter.shouldBlock(host: "tracker.com.evil.net"))
        XCTAssertFalse(filter.shouldBlock(url("https://tracker.com.evil.net/tracker.com")))
    }

    func testHostSuffixMatchesOnADeeperDotBoundary() {
        let filter = list(.hostSuffix("ads.tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "ads.tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "cdn.ads.tracker.com"))
        XCTAssertFalse(filter.shouldBlock(host: "tracker.com"), "a longer suffix does not cover its parent")
        XCTAssertFalse(filter.shouldBlock(host: "badads.tracker.com"))
    }

    // MARK: Exact hosts

    func testHostMatchesOnlyTheExactHostNotSubdomains() {
        let filter = list(.host("tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "tracker.com"))
        XCTAssertTrue(filter.shouldBlock(url("https://tracker.com/x")))
        XCTAssertFalse(filter.shouldBlock(host: "ads.tracker.com"), "an exact host rule must not cover subdomains")
        XCTAssertFalse(filter.shouldBlock(url("https://ads.tracker.com/x")))
    }

    // MARK: Substring rules

    func testContainsMatchesOnTheFullAbsoluteURL() {
        let filter = list(.contains("/ads/"))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/ads/banner.png")))
        XCTAssertFalse(filter.shouldBlock(url("https://example.com/content/page")))
    }

    func testContainsSeesTheQueryString() {
        let filter = list(.contains("utm_source="))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/?utm_source=newsletter")))
        XCTAssertFalse(filter.shouldBlock(url("https://example.com/?ref=newsletter")))
    }

    /// A `.contains` rule is defined over a URL. Given only a host there is nothing to search, so
    /// the rule cannot fire — a host argument must never be blocked on the strength of a path.
    func testContainsDoesNotFireWhenOnlyAHostIsAvailable() {
        let filter = list(.contains("/ads/"))
        XCTAssertFalse(filter.shouldBlock(host: "example.com"))
    }

    func testContainsIsCaseInsensitive() {
        let filter = list(.contains("/Ads/"))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/ads/x")))
    }

    // MARK: Exceptions

    /// An exception is the list author saying "yes, I know a rule covers this, let it through".
    /// When a broad suffix block, a more specific exact block, and an exception on a subdomain
    /// all match the same host, the exception must win — otherwise the author cannot carve out a
    /// page without deleting rules that cover everything else.
    func testExceptionBeatsABroaderSuffixBlockAndAMoreSpecificExactBlock() {
        let filter = FilterList(rules: [
            FilterRule(kind: .hostSuffix("tracker.com")),
            FilterRule(kind: .host("ads.tracker.com")),
            FilterRule(kind: .hostSuffix("ads.tracker.com"), isException: true),
        ])

        XCTAssertFalse(filter.shouldBlock(host: "ads.tracker.com"), "the exception must win")
        XCTAssertFalse(filter.shouldBlock(url("https://ads.tracker.com/keep-me")))
        XCTAssertTrue(filter.shouldBlock(host: "tracker.com"), "the block rules still cover everything else")
        XCTAssertTrue(filter.shouldBlock(host: "cdn.tracker.com"))
    }

    func testExceptionWinsRegardlessOfRuleOrder() {
        let exception = FilterRule(kind: .host("ads.tracker.com"), isException: true)
        let block = FilterRule(kind: .hostSuffix("tracker.com"))

        XCTAssertFalse(FilterList(rules: [block, exception]).shouldBlock(host: "ads.tracker.com"))
        XCTAssertFalse(FilterList(rules: [exception, block]).shouldBlock(host: "ads.tracker.com"))
    }

    func testExceptionOnAContainsRuleBeatsAContainsBlockRule() {
        let filter = FilterList(rules: [
            FilterRule(kind: .contains("/ads/")),
            FilterRule(kind: .contains("/ads/allowed/"), isException: true),
        ])
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/ads/other")))
        XCTAssertFalse(filter.shouldBlock(url("https://example.com/ads/allowed/thing")))
    }

    // MARK: Case and trailing dots

    func testHostComparisonIsCaseInsensitive() {
        let filter = list(.hostSuffix("Tracker.COM"))
        XCTAssertTrue(filter.shouldBlock(host: "ADS.TRACKER.COM"))
        XCTAssertTrue(filter.shouldBlock(host: "Ads.Tracker.Com"))
        XCTAssertTrue(filter.shouldBlock(url("https://Ads.Tracker.Com/x")))
    }

    /// `tracker.com.` is the same name as `tracker.com` — the trailing dot is the DNS root label.
    /// Treating the strings as different is a silent way for a block rule to stop working.
    func testTrailingDotIsTreatedAsTheSameHost() {
        let filter = list(.hostSuffix("tracker.com"))
        XCTAssertTrue(filter.shouldBlock(host: "tracker.com."))
        XCTAssertTrue(filter.shouldBlock(host: "ads.tracker.com."))
        XCTAssertTrue(filter.shouldBlock(url("https://ads.tracker.com./x")))

        // …and the rule side of the comparison tolerates a trailing dot too.
        XCTAssertTrue(list(.hostSuffix("tracker.com.")).shouldBlock(host: "ads.tracker.com"))
        XCTAssertTrue(list(.host("tracker.com.")).shouldBlock(host: "tracker.com"))
    }

    // MARK: IDN host spellings

    /// `normalisedHost` owns the canonical spelling of a Unicode host rather than inheriting
    /// whatever `URL`'s parser currently emits, because that spelling has already changed once
    /// between toolchains (punycode, then percent-encoding). Every spelling of the same name
    /// must fold to the same punycode form — a published IDNA constant, not a property of this
    /// OS — or a rule and a URL spelled differently never meet.
    func testEverySpellingOfAUnicodeHostFoldsToTheSamePunycodeForm() {
        for spelling in [
            "bücher.example",        // what a person types
            "BÜCHER.EXAMPLE",        // …in any case
            "b%C3%BCcher.example",   // what this toolchain's URL.host() reports
            "b%c3%bccher.example",   // …lowercased, as the settings boundary stores it
            "xn--bcher-kva.example", // what an older toolchain reported and stored on disk
            "XN--BCHER-KVA.EXAMPLE", // …in any case
            "bücher.example.",       // trailing DNS root dot
        ] {
            XCTAssertEqual(FilterList.normalisedHost(spelling), "xn--bcher-kva.example",
                           "\(spelling) must fold to the one canonical form")
        }
    }

    /// The encoder follows RFC 3492 for labels beyond the one the other tests use, including
    /// a label with no basic code points at all (`日本語`), where the output carries no `-`.
    func testPunycodeEncodingFollowsRFC3492ForKnownLabels() {
        XCTAssertEqual(FilterList.normalisedHost("münchen.example"), "xn--mnchen-3ya.example")
        XCTAssertEqual(FilterList.normalisedHost("café.example"), "xn--caf-dma.example")
        XCTAssertEqual(FilterList.normalisedHost("日本語.example"), "xn--wgv71a119e.example")
        // Only the non-ASCII label is encoded; the rest of the name is untouched.
        XCTAssertEqual(FilterList.normalisedHost("ads.bücher.example"), "ads.xn--bcher-kva.example")
    }

    /// Percent-escapes that do not decode to UTF-8 are kept as written rather than guessed at:
    /// the result simply matches nothing, which is the safe direction. And a `%` that is not an
    /// escape at all — an IPv6 zone identifier — passes through untouched.
    func testUndecodableAndNonEscapePercentSignsAreKeptAsWritten() {
        XCTAssertEqual(FilterList.normalisedHost("a%FFb.example"), "a%ffb.example")
        XCTAssertEqual(FilterList.normalisedHost("fe80::1%en0"), "fe80::1%en0")
        // A decoded space is rejected exactly like a literal one: it is not a host.
        XCTAssertNil(FilterList.normalisedHost("a%20b.example"))
    }

    // MARK: Ports and userinfo

    func testPortsAndUserinfoAreIgnored() {
        let target = url("https://user:pass@ads.tracker.com:8443/path?q=1")
        XCTAssertEqual(target.host(), "ads.tracker.com", "the premise of the test: URL extracts just the host")

        let filter = list(.hostSuffix("tracker.com"))
        XCTAssertTrue(filter.shouldBlock(target))
        // The port is not part of the host, so it can neither create nor defeat a match.
        XCTAssertFalse(list(.hostSuffix("tracker.com:8443")).shouldBlock(target))
    }

    // MARK: What is never blocked

    func testNeverBlocksLocalhost() {
        let filter = list(.hostSuffix("localhost"), .contains("localhost"))
        XCTAssertFalse(filter.shouldBlock(host: "localhost"))
        XCTAssertFalse(filter.shouldBlock(host: "localhost."))
        XCTAssertFalse(filter.shouldBlock(url("http://localhost:3000/dev/ads/")))
    }

    func testNeverBlocksLoopbackIPLiteral() {
        let filter = list(.hostSuffix("0.0.1"), .contains("127.0.0.1"))
        XCTAssertFalse(filter.shouldBlock(host: "127.0.0.1"))
        XCTAssertFalse(filter.shouldBlock(url("http://127.0.0.1:8080/ads/x")))
    }

    func testNeverBlocksAnIPv6Literal() {
        let filter = list(.hostSuffix("1"), .contains("::1"))
        XCTAssertFalse(filter.shouldBlock(host: "::1"))
        XCTAssertFalse(filter.shouldBlock(host: "[::1]"))
        XCTAssertFalse(filter.shouldBlock(url("http://[::1]:8080/x")))

        let full = url("http://[2001:db8::1]/x")
        XCTAssertEqual(full.host(), "2001:db8::1")
        XCTAssertFalse(filter.shouldBlock(full))
    }

    func testNeverBlocksABareIPv4Literal() {
        let filter = list(.hostSuffix("113.7"), .host("203.0.113.7"))
        XCTAssertFalse(filter.shouldBlock(host: "203.0.113.7"))
        XCTAssertFalse(filter.shouldBlock(url("http://203.0.113.7/tracker")))
        XCTAssertTrue(FilterList.isIPLiteral("255.255.255.255"))
        XCTAssertTrue(FilterList.isIPLiteral("0.0.0.0"))
        XCTAssertFalse(FilterList.isIPLiteral("256.0.0.1"), "out-of-range octets are not an address")
        XCTAssertFalse(FilterList.isIPLiteral("1.2.3"), "three octets are not an address")
        XCTAssertFalse(FilterList.isIPLiteral("tracker.com"), "a domain is not an address")
    }

    func testNeverBlocksAboutBlank() {
        let filter = list(.contains("about"), .host("blank"))
        XCTAssertFalse(filter.shouldBlock(url("about:blank")))
    }

    func testNeverBlocksNonHTTPSchemesEvenWhenARuleMatches() {
        let filter = list(.hostSuffix("settings.example"), .contains("/tmp/"))
        for raw in ["chrome://settings", "file:///tmp/x.html", "data:text/plain,hello"] {
            XCTAssertFalse(filter.shouldBlock(url(raw)), "\(raw) must never be blocked")
        }
        // The same list does block the http(s) equivalents, so the guard is the scheme and not
        // a rule that simply failed to match.
        XCTAssertTrue(filter.shouldBlock(url("https://settings.example/x")))
    }

    // MARK: Empty list and missing hosts

    func testEmptyListBlocksNothing() {
        let empty = FilterList()
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.ruleCount, 0)
        XCTAssertFalse(empty.shouldBlock(url("https://doubleclick.net/ad")))
        XCTAssertFalse(empty.shouldBlock(host: "doubleclick.net"))
    }

    func testShouldBlockURLWithNoHostReturnsFalse() {
        // A `.contains` rule that matches the text, so the only thing preventing a block is the
        // missing host. This pins the guard itself, not a coincidental rule miss.
        let filter = list(.contains("https"))
        XCTAssertFalse(filter.shouldBlock(url("https://")))
        XCTAssertFalse(filter.shouldBlock(host: ""))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/x")), "control: the rule does match a real URL")
    }

    func testRuleCountAndIsEmpty() {
        let filter = list(.host("a.com"), .hostSuffix("b.com"))
        XCTAssertEqual(filter.ruleCount, 2)
        XCTAssertFalse(filter.isEmpty)
        XCTAssertEqual(filter.rules.count, 2)
    }

    // MARK: Codable

    func testCodableRoundTrip() throws {
        let filter = FilterList(rules: [
            FilterRule(kind: .hostSuffix("tracker.com")),
            FilterRule(kind: .host("ads.example.com"), isException: true),
            FilterRule(kind: .contains("/ads/")),
        ])

        let data = try JSONEncoder().encode(filter)
        let decoded = try JSONDecoder().decode(FilterList.self, from: data)

        XCTAssertEqual(decoded, filter)
        XCTAssertEqual(decoded.ruleCount, 3)
        XCTAssertTrue(decoded.shouldBlock(host: "a.tracker.com"), "matching survives a round trip")
        XCTAssertFalse(decoded.shouldBlock(host: "ads.example.com"))

        // The wire key is the public name, not the private storage property, so renaming the
        // storage cannot silently break files already on disk.
        let json = String(data: data, encoding: .utf8) ?? ""
        XCTAssertTrue(json.contains("\"rules\""), "expected a `rules` key, got: \(json)")
    }

    // MARK: Parsing

    func testParseIgnoresCommentsAndBlankLines() {
        let filter = FilterList.parse("! Title: my list\n# a hash comment\n\n   \n")
        XCTAssertTrue(filter.isEmpty, "comments and blanks must not become rules")
    }

    func testParseReadsAnExceptionRule() {
        let filter = FilterList.parse("@@ads.tracker.com")
        XCTAssertEqual(filter.rules, [FilterRule(kind: .host("ads.tracker.com"), isException: true)])

        // …and the parsed exception really does beat the block rule it was written to override.
        let both = FilterList.parse("||tracker.com^\n@@ads.tracker.com")
        XCTAssertTrue(both.shouldBlock(host: "other.tracker.com"))
        XCTAssertFalse(both.shouldBlock(host: "ads.tracker.com"))
    }

    func testParseReadsADomainSuffixAnchorAsASuffixRule() {
        let filter = FilterList.parse("||tracker.com^")
        XCTAssertEqual(filter.rules, [FilterRule(kind: .hostSuffix("tracker.com"))])
        XCTAssertTrue(filter.shouldBlock(host: "ads.tracker.com"))
        XCTAssertFalse(filter.shouldBlock(host: "nottracker.com"))
    }

    func testParseReadsHostsFileLines() {
        let filter = FilterList.parse("""
        0.0.0.0 tracker.com
        127.0.0.1 metrics.example.com   # inline comment
        0.0.0.0 host
        """)
        XCTAssertEqual(filter.rules, [
            FilterRule(kind: .host("tracker.com")),
            FilterRule(kind: .host("metrics.example.com")),
            FilterRule(kind: .host("host")),
        ])
    }

    func testParseReadsABareHostAsAnExactRule() {
        let filter = FilterList.parse("tracker.com")
        XCTAssertEqual(filter.rules, [FilterRule(kind: .host("tracker.com"))])
        XCTAssertTrue(filter.shouldBlock(host: "tracker.com"))
        XCTAssertFalse(filter.shouldBlock(host: "ads.tracker.com"), "a bare host is exact, not a suffix")
    }

    func testParseReadsAPathRuleAsAContainsRule() {
        let filter = FilterList.parse("example.com/track/pixel")
        XCTAssertEqual(filter.rules, [FilterRule(kind: .contains("example.com/track/pixel"))])
        XCTAssertTrue(filter.shouldBlock(url("https://www.example.com/track/pixel.gif")))
        XCTAssertFalse(filter.shouldBlock(host: "www.example.com"))
    }

    func testParseNormalisesCaseAndTrailingDotsInRuleHosts() {
        let filter = FilterList.parse("Tracker.COM.\n||Ads.Tracker.com^\n0.0.0.0 Metrics.Example.COM.")
        XCTAssertEqual(filter.rules, [
            FilterRule(kind: .host("tracker.com")),
            FilterRule(kind: .hostSuffix("ads.tracker.com")),
            FilterRule(kind: .host("metrics.example.com")),
        ])
        XCTAssertTrue(filter.shouldBlock(host: "ADS.TRACKER.COM"))
    }

    func testParseReadsAWholeListInOnePass() {
        let filter = FilterList.parse("""
        ! header
        # hosts
        @@safe.example.com
        ||tracker.example^
        0.0.0.0 ads.example.com
        plain.example.com
        example.com/path/ad

        """)
        XCTAssertEqual(filter.rules, [
            FilterRule(kind: .host("safe.example.com"), isException: true),
            FilterRule(kind: .hostSuffix("tracker.example")),
            FilterRule(kind: .host("ads.example.com")),
            FilterRule(kind: .host("plain.example.com")),
            FilterRule(kind: .contains("example.com/path/ad")),
        ])
        XCTAssertEqual(filter.ruleCount, 5)
        XCTAssertTrue(filter.shouldBlock(host: "tracker.example"))
        XCTAssertTrue(filter.shouldBlock(host: "ads.tracker.example"), "the `||` rule is a suffix")
        XCTAssertTrue(filter.shouldBlock(host: "ads.example.com"))
        XCTAssertTrue(filter.shouldBlock(host: "plain.example.com"))
        XCTAssertTrue(filter.shouldBlock(url("https://other.example.com/path/ad")))
        XCTAssertFalse(filter.shouldBlock(host: "safe.example.com"))
    }

    // MARK: Bundled list

    func testBundledIsNonEmptyAndSmall() {
        let bundled = FilterList.bundled()
        XCTAssertFalse(bundled.isEmpty)
        XCTAssertGreaterThanOrEqual(bundled.ruleCount, 20, "a few dozen well-known hosts is the v1 target")
        XCTAssertLessThan(bundled.ruleCount, 200, "this is a curated list, not a subscription engine")
    }

    func testBundledContainsNoExceptions() {
        XCTAssertFalse(
            FilterList.bundled().rules.contains { $0.isException },
            "the built-in list must never ship allow rules; a user's allowlist is separate"
        )
    }

    func testBundledHostsArePlausibleHostnames() {
        for rule in FilterList.bundled().rules {
            switch rule.kind {
            case .host(let host), .hostSuffix(let host):
                XCTAssertTrue(FilterList.isPlausibleHostname(host), "\(host) is not a plausible hostname")
                XCTAssertTrue(host.contains("."), "\(host) should be a registrable-looking domain")
                XCTAssertFalse(FilterList.isIPLiteral(host), "\(host) is an address, not a tracker host")
            case .contains(let needle):
                XCTFail("bundled() should contain only host rules, found contains(\(needle))")
            }
        }
    }

    func testBundledBlocksAKnownTrackerAndItsSubdomains() {
        let bundled = FilterList.bundled()
        XCTAssertTrue(bundled.shouldBlock(host: "doubleclick.net"))
        XCTAssertTrue(bundled.shouldBlock(url("https://ad.doubleclick.net/pixel")))
        XCTAssertTrue(bundled.shouldBlock(host: "stats.g.doubleclick.net"))
        XCTAssertFalse(bundled.shouldBlock(url("https://example.com/")), "ordinary browsing must be untouched")
    }
}
