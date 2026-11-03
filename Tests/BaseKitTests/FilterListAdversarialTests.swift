import XCTest

@testable import BaseKit

/// Adversarial tests for `FilterList`.
///
/// These do not re-prove the happy path — `FilterListTests` owns that. This file attacks the
/// matcher and parser from the angles the author is least likely to have considered: a rule for a
/// bare public suffix, the forms a host can be spelled in, Unicode/IDN, an IP literal with a port,
/// non-web schemes, anchors that carry Adblock option suffixes, and inputs that are empty or
/// nothing but comments.
///
/// Where the observed behaviour is arguably wrong, the test is written to pin what the code
/// *actually* does and a `FLAG:` comment explains why it may be a problem. An implementation being
/// buggy means these tests document the bug; they never assert the bug away.
final class FilterListAdversarialTests: XCTestCase {

    private func url(_ string: String) -> URL { URL(string: string)! }

    private func list(_ kinds: FilterRule.Kind...) -> FilterList {
        FilterList(rules: kinds.map { FilterRule(kind: $0) })
    }

    // MARK: Bare public suffix

    /// `hostSuffix("com")` is a rule for a *public suffix*, not a registrable domain.
    ///
    /// `FilterList.normalisedHost` places no dot requirement on a suffix, so `"com"` normalises to
    /// `"com"` and the matcher's `host.hasSuffix("." + suffix)` turns the rule into "every `.com`
    /// host on the internet". `isNeverBlockable` does not catch it: `com` is neither loopback nor
    /// an IP literal.
    ///
    /// FLAG: this is an over-block of the worst kind — a one-line list entry that takes the entire
    /// TLD down. See `testBarePublicSuffixReachability` for whether the settings UI can create it.
    func testBareTLDSuffixRuleBlocksEveryHostUnderThatTLD() {
        let filter = list(.hostSuffix("com"))

        XCTAssertTrue(filter.shouldBlock(host: "com"), "the suffix itself matches")
        XCTAssertTrue(filter.shouldBlock(host: "example.com"))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/")))
        XCTAssertTrue(filter.shouldBlock(host: "google.com"))
        XCTAssertTrue(filter.shouldBlock(host: "a.b.c.example.com"), "depth is irrelevant")

        // A suffix rule is still boundary-correct: the *text* ending is not enough.
        XCTAssertTrue(filter.shouldBlock(host: "notacom.com"), "still a `.com` host")
        XCTAssertFalse(filter.shouldBlock(host: "example.net"), "a different TLD is untouched")
        XCTAssertFalse(filter.shouldBlock(host: "example.org"))
        XCTAssertFalse(filter.shouldBlock(host: "mycompany"), "no dot means no `.com` boundary")
    }

    /// The Adblock `||com^` spelling produces exactly the same bare-TLD rule.
    func testBareTLDSuffixRuleArrivesThroughTheParser() {
        let filter = FilterList.parse("||com^")
        XCTAssertEqual(filter.rules, [FilterRule(kind: .hostSuffix("com"))])
        XCTAssertTrue(filter.shouldBlock(host: "example.com"))
    }

    /// Can a person actually create the bare-suffix footgun from the settings UI?
    ///
    /// The settings field routes through `BrowserSettings.normaliseHost`, which requires a dot
    /// (except for `localhost`), so a bare `com` is refused. That is the good news.
    ///
    /// FLAG: the bad news is that a *multi-label public suffix* is accepted. `co.uk` contains a dot
    /// and so becomes `hostSuffix("co.uk")`, which blocks every `.co.uk` site — the same class of
    /// over-block, reachable in one keystroke from the field the user is told is for "hosts to
    /// block". `normaliseHost` has no public-suffix awareness at all.
    ///
    /// (An IDN entry is accepted here too; the matcher canonicalises it to punycode, so it fires
    /// like any other entry — see the IDN section below.)
    func testBarePublicSuffixReachability() {
        // A bare TLD is refused by the settings validator…
        XCTAssertNil(BrowserSettings.normaliseHost("com"))
        var settings = BrowserSettings()
        XCTAssertFalse(settings.addBlockedHost("com"), "the settings field cannot add a bare TLD")
        XCTAssertEqual(settings.additionalBlockedHosts, [])

        // …but a dotted public suffix sails straight through.
        XCTAssertEqual(BrowserSettings.normaliseHost("co.uk"), "co.uk")
        XCTAssertTrue(settings.addBlockedHost("co.uk"))
        let compiled = FilterList(rules: settings.additionalBlockedHosts.map {
            FilterRule(kind: .hostSuffix($0))
        })
        XCTAssertTrue(compiled.shouldBlock(host: "bbc.co.uk"), "reachable over-block from the UI")
        XCTAssertTrue(compiled.shouldBlock(host: "example.co.uk"))

        // FLAG: the validator guards only the *add* path. The array is public and is trusted
        // verbatim by the compile step (`BrowserController.compileFilter` maps every entry to a
        // suffix rule without re-validating), so a bare `com` hand-edited into `settings.json`
        // becomes the full-TLD block. Pinned here on the model side.
        var tampered = BrowserSettings()
        tampered.additionalBlockedHosts = ["com"]
        let tamperedFilter = FilterList(rules: tampered.additionalBlockedHosts.map {
            FilterRule(kind: .hostSuffix($0))
        })
        XCTAssertTrue(tamperedFilter.shouldBlock(host: "example.com"), "hand-edited file over-blocks")
        XCTAssertTrue(tamperedFilter.shouldBlock(host: "google.com"))

        // `localhost` is accepted by the validator, but the matcher's never-block list protects it.
        XCTAssertEqual(BrowserSettings.normaliseHost("localhost"), "localhost")
        var local = BrowserSettings()
        XCTAssertTrue(local.addBlockedHost("localhost"))
        let localFilter = FilterList(rules: local.additionalBlockedHosts.map {
            FilterRule(kind: .hostSuffix($0))
        })
        XCTAssertFalse(localFilter.shouldBlock(host: "localhost"), "never blocked by design")
    }

    // MARK: Host spellings

    /// The same host written five ways must compare equal for the *URL* entry point.
    func testURLHostSpellingsAreEquivalent() {
        let filter = list(.hostSuffix("example.com"))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/x")))
        XCTAssertTrue(filter.shouldBlock(url("https://example.com./x")), "trailing DNS root dot")
        XCTAssertTrue(filter.shouldBlock(url("https://EXAMPLE.COM/x")), "case-insensitive")
        XCTAssertTrue(filter.shouldBlock(url("https://example.com:443/x")), "port stripped by URL.host()")
        XCTAssertTrue(filter.shouldBlock(url("https://user:pw@example.com/x")), "userinfo ignored")
    }

    /// `URL.host()` is what strips the port; the host-*string* entry point does not.
    ///
    /// `FilterList.normalisedHost` does not know about ports, so `shouldBlock(host:)` with a port
    /// in the string is a different question from `shouldBlock(url:)`. The controller always calls
    /// the URL form, so this is not a live bug — but it is pinned because it is surprising.
    func testPortInTheHostStringDefeatsAHostRule() {
        let filter = list(.hostSuffix("example.com"))
        XCTAssertFalse(filter.shouldBlock(host: "example.com:443"), "the ':' is kept by FilterList.normalisedHost")
        XCTAssertTrue(filter.shouldBlock(url("https://example.com:443/")), "…but the URL path strips it")
    }

    /// The trailing-dot rule holds on the host entry point as well.
    func testTrailingDotAndCaseOnTheHostEntryPoint() {
        XCTAssertTrue(list(.hostSuffix("example.com")).shouldBlock(host: "EXAMPLE.COM."))
        XCTAssertTrue(list(.hostSuffix("example.com.")).shouldBlock(host: "example.com"))
    }

    // MARK: `.contains` over query and host

    func testContainsMatchesTheQueryStringAndTheHostPortion() {
        // Query string.
        XCTAssertTrue(list(.contains("utm_source="))
            .shouldBlock(url("https://example.com/?utm_source=newsletter")))
        // Host portion of the absolute URL — a `.contains` needle has no host/path awareness.
        XCTAssertTrue(list(.contains("example.com"))
            .shouldBlock(url("https://example.com/clean-path")))
        // …and correspondingly it does not fire when only a host is available.
        XCTAssertFalse(list(.contains("example.com")).shouldBlock(host: "example.com"))
    }

    // MARK: Exceptions

    func testExceptionOnASubdomainOfABlockedSuffix() {
        let filter = FilterList(rules: [
            FilterRule(kind: .hostSuffix("tracker.com")),
            FilterRule(kind: .hostSuffix("safe.tracker.com"), isException: true),
        ])
        XCTAssertFalse(filter.shouldBlock(host: "safe.tracker.com"), "exact exception host")
        XCTAssertFalse(filter.shouldBlock(host: "x.safe.tracker.com"), "subdomain of the exception")
        XCTAssertTrue(filter.shouldBlock(host: "other.tracker.com"), "the block still covers the rest")
        XCTAssertTrue(filter.shouldBlock(host: "tracker.com"))
    }

    /// An exception that is itself a subdomain of a broader exception: both simply allow.
    func testNestedExceptionsAllAllowAndNeverFlipBackToBlocking() {
        let filter = FilterList(rules: [
            FilterRule(kind: .hostSuffix("tracker.com")),
            FilterRule(kind: .hostSuffix("safe.tracker.com"), isException: true),
            FilterRule(kind: .hostSuffix("deep.safe.tracker.com"), isException: true),
        ])
        XCTAssertFalse(filter.shouldBlock(host: "deep.safe.tracker.com"), "both exceptions match, still allow")
        XCTAssertFalse(filter.shouldBlock(host: "other.deep.safe.tracker.com"))
        XCTAssertFalse(filter.shouldBlock(host: "safe.tracker.com"), "only the broader exception matches")
        XCTAssertTrue(filter.shouldBlock(host: "unrelated.tracker.com"), "the block is unaffected")
    }

    // MARK: Anchors

    func testDoublePipeAnchorStrippingVariants() {
        for source in ["||sub.tracker.com^", "||sub.tracker.com|", "||sub.tracker.com^|"] {
            let filter = FilterList.parse(source)
            XCTAssertEqual(
                filter.rules, [FilterRule(kind: .hostSuffix("sub.tracker.com"))],
                "\(source) should strip its trailing anchors"
            )
            XCTAssertTrue(filter.shouldBlock(host: "a.sub.tracker.com"), "\(source) is a suffix rule")
            XCTAssertFalse(filter.shouldBlock(host: "tracker.com"), "\(source) does not cover the parent")
        }
    }

    /// FLAG: an Adblock option suffix ( `$third-party`, `$script`, …) is not understood, and it is
    /// *not* rejected either — it is swallowed into the host string, producing a suffix rule whose
    /// text can never be a hostname. The rule is therefore silently inert.
    ///
    /// This fails in the safe direction (under-block, not over-block), but it means a user pasting
    /// a rule they found in the wild gets a blocklist entry that does nothing and says nothing.
    func testAdblockOptionSuffixMakesTheRuleInert() {
        let filter = FilterList.parse("||doubleclick.net^$third-party")
        XCTAssertEqual(
            filter.rules, [FilterRule(kind: .hostSuffix("doubleclick.net^$third-party"))],
            "the parser keeps the option suffix as part of the host text"
        )
        XCTAssertFalse(filter.shouldBlock(host: "doubleclick.net"), "the rule can never match a real host")
        XCTAssertFalse(filter.shouldBlock(url("https://ad.doubleclick.net/pixel")))
    }

    /// An anchor rule that still contains `/` or `*` is demoted to a substring rule, whose text
    /// includes the wildcard verbatim — again inert unless the literal text appears.
    func testDoublePipeWithAWildcardBecomesAInertContainsRule() {
        let filter = FilterList.parse("||example.com/ads/*")
        XCTAssertEqual(filter.rules, [FilterRule(kind: .contains("example.com/ads/*"))])
        XCTAssertFalse(filter.shouldBlock(url("https://example.com/ads/banner.gif")), "`*` is literal, not a wildcard")
        // The literal text does match when it appears verbatim.
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/ads/*")))
    }

    // MARK: IDN / punycode

    /// One blocklist entry must cover one site, however that site's name is spelled.
    ///
    /// This test has pinned two defects in turn. The original: a Unicode entry was stored in
    /// Unicode while the matcher was handed punycode, so the entry never fired; the integrator
    /// fixed that at the settings boundary by round-tripping through `URL`. Then a toolchain
    /// change moved the goalposts: `URL.host()` stopped reporting punycode
    /// (`xn--bcher-kva.example`) and started reporting percent-encoding (`b%C3%BCcher.example`),
    /// while a URL whose host is *typed* in punycode still reports punycode — so rules stored
    /// by older builds, and any rule checked against a differently-spelled URL, silently
    /// stopped matching again. The durable fix was to stop inheriting the parser's spelling
    /// altogether: `FilterList.normalisedHost` now defines the canonical form (punycode) and
    /// folds every spelling of a name into it, on both the rule side and the URL side.
    /// (Rewritten again for that fix; the observations it pinned were real each time.)
    func testAUnicodeEntryBlocksEverySpellingOfTheSameSite() throws {
        let idn = url("https://bücher.example/")
        // What is stable across toolchains is not the spelling but the fact of encoding:
        // whatever the parser reports for a Unicode host is ASCII, never the raw Unicode the
        // person typed. Which ASCII spelling it is, is exactly the thing not worth asserting.
        let reported = try XCTUnwrap(idn.host())
        XCTAssertTrue(reported.allSatisfy(\.isASCII), "premise: the parser encodes IDN hosts")

        var settings = BrowserSettings()
        XCTAssertTrue(settings.addBlockedHost("bücher.example"))
        let filter = FilterList(rules: settings.additionalBlockedHosts
            .compactMap(BrowserSettings.normaliseHost)
            .map { FilterRule(kind: .hostSuffix($0)) })

        XCTAssertTrue(filter.shouldBlock(idn), "the Unicode spelling of the navigation")
        XCTAssertTrue(filter.shouldBlock(url("https://ads.bücher.example/")))
        XCTAssertTrue(filter.shouldBlock(url("https://xn--bcher-kva.example/")),
                      "the punycode spelling of the same DNS name")
        XCTAssertTrue(filter.shouldBlock(url("https://ads.xn--bcher-kva.example/")))

        // The pairings that broke with the toolchain change. A rule stored by an older build
        // in the punycode spelling, against a navigation spelled in Unicode…
        let legacy = FilterList(rules: [FilterRule(kind: .hostSuffix("xn--bcher-kva.example"))])
        XCTAssertTrue(legacy.shouldBlock(idn), "a punycode rule still blocks a Unicode URL")
        XCTAssertTrue(legacy.shouldBlock(url("https://ads.bücher.example/")))
        // …and a raw-Unicode rule — inert in every earlier version, because no URL host ever
        // arrived in that spelling — now fires too.
        let unicode = FilterList(rules: [FilterRule(kind: .hostSuffix("bücher.example"))])
        XCTAssertTrue(unicode.shouldBlock(idn))
        XCTAssertTrue(unicode.shouldBlock(url("https://xn--bcher-kva.example/")))

        XCTAssertFalse(filter.shouldBlock(url("https://example.com/")), "no other site is affected")
    }

    func testPunycodeHostsMatchNormally() {
        let filter = list(.hostSuffix("xn--bcher-kva.example"))
        XCTAssertTrue(filter.shouldBlock(host: "xn--bcher-kva.example"))
        XCTAssertTrue(filter.shouldBlock(host: "ads.xn--bcher-kva.example"))
        XCTAssertFalse(filter.shouldBlock(host: "notxn--bcher-kva.example"), "boundary still held")
    }

    /// The same Unicode/punycode mismatch bites `.contains`, because the absolute URL is punycoded.
    func testUnicodeContainsNeedleNeverMatchesThePunycodedURL() {
        let idn = url("https://bücher.example/")
        XCTAssertFalse(list(.contains("bücher")).shouldBlock(idn))
        XCTAssertTrue(list(.contains("xn--bcher-kva")).shouldBlock(idn))
    }

    // MARK: IPv6

    func testIPv6WithAPortAndABareIPv6AreNeverBlocked() {
        // Even a pathological suffix rule cannot claim an address.
        let filter = list(.hostSuffix("1"), .contains("::1"), .contains("[::1]"))

        XCTAssertEqual(url("http://[::1]:8080/x").host(), "::1", "premise: brackets and port are stripped")
        XCTAssertFalse(filter.shouldBlock(url("http://[::1]:8080/x")))
        XCTAssertFalse(filter.shouldBlock(host: "::1"))
        XCTAssertFalse(filter.shouldBlock(host: "[::1]"))

        let full = url("https://[2001:db8::1]/")
        XCTAssertEqual(full.host(), "2001:db8::1")
        XCTAssertFalse(filter.shouldBlock(full))

        // A `%` in a host is an IPv6 zone identifier, not the start of a percent escape (the
        // parser reports the zone percent-encoded as `%25`). It must survive normalisation —
        // kept as written when the escape is malformed, decoded back to a bare `%` when it is
        // `%25` — and the address must stay unblockable either way.
        XCTAssertEqual(url("http://[fe80::1%25en0]/x").host(), "fe80::1%25en0",
                       "premise: the parser keeps the zone percent-encoded")
        XCTAssertFalse(filter.shouldBlock(url("http://[fe80::1%25en0]/x")))
        XCTAssertFalse(filter.shouldBlock(host: "fe80::1%en0"))
        XCTAssertFalse(filter.shouldBlock(host: "fe80::1%25en0"))
    }

    /// The bracketed-with-port host *string* is not recognised as an IP literal, because the
    /// bracket peel requires the string to end with `]`. Not reachable through `shouldBlock(url:)`
    /// (URL.host() never returns that shape), so it is only pinned, not treated as live.
    func testBracketedHostWithPortIsNotTreatedAsAnIPLiteralInTheHostStringForm() {
        XCTAssertTrue(FilterList.isIPLiteral("[::1]"))
        XCTAssertFalse(FilterList.isIPLiteral("[::1]:8080"))
        XCTAssertFalse(FilterList.isNeverBlockable("[::1]:8080"))
        // A rule could therefore match it in the host-string entry point…
        XCTAssertTrue(list(.hostSuffix("[::1]:8080")).shouldBlock(host: "[::1]:8080"))
        // …but the URL entry point normalises the host first and refuses.
        XCTAssertFalse(list(.contains("")).shouldBlock(url("http://[::1]:8080/x")))
    }

    // MARK: Non-web schemes

    func testFileDataBlobAndAppSchemesAreNeverBlockedEvenWhenRulesMatch() {
        let filter = FilterList(rules: [
            FilterRule(kind: .contains("tmp")),
            FilterRule(kind: .contains("plain")),
            FilterRule(kind: .contains("blob")),
            FilterRule(kind: .contains("cefswift")),
            FilterRule(kind: .hostSuffix("tmp")),
        ])
        for raw in [
            "file:///tmp/x.html",
            "data:text/plain,hello",
            "blob:https://example.com/abc",
            "cefswift://example.com/x",
        ] {
            XCTAssertFalse(filter.shouldBlock(url(raw)), "\(raw) must never be blocked")
        }
        // Control: the same list blocks an http(s) URL that its rules match.
        XCTAssertTrue(filter.shouldBlock(url("https://example.com/tmp/x")))
    }

    /// `blob:` and `data:` have no host at all; the guard is the scheme, not a failed host lookup.
    func testBlobAndDataURLsHaveNoHostToMatch() {
        XCTAssertNil(url("blob:https://example.com/abc").host())
        XCTAssertNil(url("data:text/plain,hello").host())
    }

    // MARK: Empty / comment / whitespace

    func testEmptyCommentOnlyAndWhitespaceOnlyInputs() {
        XCTAssertTrue(FilterList().isEmpty)
        XCTAssertTrue(FilterList.parse("").isEmpty)
        XCTAssertTrue(FilterList.parse("\n\n   \n\t\n").isEmpty, "whitespace-only")
        XCTAssertTrue(FilterList.parse("! a comment\n# another\n").isEmpty, "comment-only")
        XCTAssertTrue(FilterList.parse("! ÜNICODE: 中文 – mixed CASE\n# MixedCase # not a rule\n").isEmpty,
                      "unicode/mixed-case comments must not become rules")
        XCTAssertTrue(FilterList.parse("  ! indented comment\n").isEmpty, "leading whitespace then a comment")
        XCTAssertTrue(FilterList.parse("!\n#\n").isEmpty, "bare comment markers")
    }

    func testEmptyContainsNeedleNeverMatches() {
        let filter = FilterList(rules: [FilterRule(kind: .contains(""))])
        XCTAssertFalse(filter.isEmpty, "the rule exists…")
        XCTAssertEqual(filter.ruleCount, 1)
        XCTAssertFalse(filter.shouldBlock(url("https://example.com/anything")), "…but it matches nothing")
        XCTAssertFalse(filter.shouldBlock(url("https://doubleclick.net/ad")))
        XCTAssertFalse(filter.shouldBlock(host: "example.com"))
    }

    /// A host rule whose text normalises to nil (empty/whitespace) must not become a wildcard.
    func testDegenerateHostRuleNormalisesToNilAndNeverMatches() {
        let filter = FilterList(rules: [FilterRule(kind: .hostSuffix("   "))])
        XCTAssertEqual(filter.ruleCount, 1)
        XCTAssertFalse(filter.shouldBlock(host: "example.com"))
        XCTAssertFalse(filter.shouldBlock(url("https://example.com/")))
    }

    // MARK: Inline comments in the parser

    /// A trailing ` # comment` is stripped from a rule line, but a URL fragment is untouched
    /// because it has no space before its `#`.
    func testInlineCommentStrippingDoesNotEatURLFragments() {
        let anchored = FilterList.parse("||tracker.com^ # trailing note")
        XCTAssertEqual(anchored.rules, [FilterRule(kind: .hostSuffix("tracker.com"))])

        let fragment = FilterList.parse("example.com/page#section")
        XCTAssertEqual(fragment.rules, [FilterRule(kind: .contains("example.com/page#section"))])
        XCTAssertTrue(fragment.shouldBlock(url("https://example.com/page#section")))
    }
}
