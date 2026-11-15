import XCTest

@testable import BaseKit

/// The address bar is the one part of the UI with real edge cases, which is exactly why it
/// lives in `BaseKit` where it can be tested instead of only typed into.
final class OmniboxTests: XCTestCase {

    private func resolved(
        _ input: String,
        searchTemplate: String = Omnibox.defaultSearchTemplate
    ) -> Omnibox.Result? {
        Omnibox.resolve(input, searchTemplate: searchTemplate)
    }

    // MARK: Explicit schemes are honoured

    func testExplicitSchemeIsPreserved() {
        XCTAssertEqual(resolved("https://example.com/a?b=c"), .url(URL(string: "https://example.com/a?b=c")!))
        XCTAssertEqual(resolved("http://example.com"), .url(URL(string: "http://example.com")!))
        XCTAssertEqual(resolved("about:blank"), .url(URL(string: "about:blank")!))
        XCTAssertEqual(resolved("file:///tmp/x.html"), .url(URL(string: "file:///tmp/x.html")!))
    }

    /// A port is not a scheme. `localhost:8080` must not be read as scheme `localhost`.
    func testPortIsNotMistakenForAScheme() {
        guard case .url(let url)? = resolved("localhost:8080") else {
            return XCTFail("expected a URL")
        }
        XCTAssertEqual(url.scheme, "http")
        XCTAssertEqual(url.host(), "localhost")
        XCTAssertEqual(url.port, 8080)
    }

    // MARK: Host guessing

    func testBareDomainGetsHTTPS() {
        guard case .url(let url)? = resolved("example.com") else { return XCTFail("expected a URL") }
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host(), "example.com")
    }

    func testDomainWithPathAndQuery() {
        guard case .url(let url)? = resolved("example.com/a/b?c=d") else { return XCTFail("expected a URL") }
        XCTAssertEqual(url.host(), "example.com")
        XCTAssertEqual(url.path, "/a/b")
    }

    func testSubdomainAndPort() {
        guard case .url(let url)? = resolved("docs.example.co.uk:8443") else { return XCTFail("expected a URL") }
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.port, 8443)
    }

    /// Loopback almost never speaks TLS in development, so it gets plain HTTP.
    func testLoopbackGetsHTTP() {
        for input in ["localhost", "localhost:3000", "127.0.0.1:8080", "mybox.local:1234"] {
            guard case .url(let url)? = resolved(input) else { return XCTFail("expected a URL for \(input)") }
            XCTAssertEqual(url.scheme, "http", "\(input) should be http")
        }
    }

    /// A dotted number is not a host: a TLD is alphabetic.
    func testDottedNumberIsTreatedAsASearch() {
        guard case .search? = resolved("1.2") else {
            return XCTFail("`1.2` should be a search, not a host")
        }
    }

    // MARK: Search

    func testSpacesMeanSearch() {
        guard case .search(let url)? = resolved("how tall is everest") else {
            return XCTFail("expected a search")
        }
        XCTAssertEqual(url.host(), "duckduckgo.com")
        XCTAssertTrue(url.absoluteString.contains("how%20tall%20is%20everest"))
    }

    func testSingleWordMeansSearch() {
        guard case .search? = resolved("swiftui") else { return XCTFail("expected a search") }
    }

    func testSearchQueryIsPercentEncoded() {
        guard case .search(let url)? = resolved("a&b=c") else { return XCTFail("expected a search") }
        // `&` and `=` must not survive into the query as structure.
        XCTAssertFalse(url.absoluteString.contains("a&b"))
        XCTAssertTrue(url.absoluteString.contains("a%26b%3Dc"))
    }

    func testSearchTemplateWithoutPlaceholderStillWorks() {
        guard case .search(let url)? = resolved("hello", searchTemplate: "https://example.com/s?q=") else {
            return XCTFail("expected a search")
        }
        XCTAssertEqual(url.absoluteString, "https://example.com/s?q=hello")
    }

    func testEmptyInputResolvesToNothing() {
        XCTAssertNil(resolved(""))
        XCTAssertNil(resolved("   "))
    }

    func testWhitespaceIsTrimmed() {
        guard case .url(let url)? = resolved("  example.com  ") else { return XCTFail("expected a URL") }
        XCTAssertEqual(url.host(), "example.com")
    }

    // MARK: Display

    func testDisplayStringStripsSchemeAndTrailingSlash() {
        XCTAssertEqual(Omnibox.displayString(for: URL(string: "https://example.com/")), "example.com")
        XCTAssertEqual(Omnibox.displayString(for: URL(string: "http://example.com/a")), "example.com/a")
        XCTAssertEqual(Omnibox.displayString(for: nil), "")
        XCTAssertEqual(Omnibox.displayString(for: URL(string: "about:blank")), "",
                       "the engine's blank page is not an address a person typed; a new tab shows an empty bar")
    }

    /// The value shown in the bar must resolve back to the same place — otherwise editing an
    /// address and pressing return would navigate somewhere subtly different.
    func testDisplayStringRoundTrips() {
        let original = URL(string: "https://example.com/a/b")!
        let shown = Omnibox.displayString(for: original)
        guard case .url(let again)? = resolved(shown) else { return XCTFail("expected a URL") }
        XCTAssertEqual(again, original)
    }

    /// The address bar's trust signal. Only `https` earns the lock: `file:`, `about:` and `data:` are
    /// not "secure" in any sense a person should read as safe, and an unknown scheme gets the neutral
    /// mark rather than a guess — a browser that shows a reassuring icon it has not earned teaches the
    /// person not to look at the icon at all.
    func testOnlyHTTPSIsSecure() {
        XCTAssertTrue(Omnibox.isSecure(URL(string: "https://example.com")))
        XCTAssertTrue(Omnibox.isSecure(URL(string: "HTTPS://EXAMPLE.COM")))

        XCTAssertFalse(Omnibox.isSecure(URL(string: "http://example.com")))
        XCTAssertFalse(Omnibox.isSecure(URL(string: "file:///etc/hosts")))
        XCTAssertFalse(Omnibox.isSecure(URL(string: "about:blank")))
        XCTAssertFalse(Omnibox.isSecure(URL(string: "data:text/html,hi")))
        XCTAssertFalse(Omnibox.isSecure(nil), "no address at all is not a secure one")
    }

    // MARK: Suggestions

    /// The omnibox suggestion list ranks the person's destinations (history + open tabs) with the
    /// same ranking the quick-switch palette uses, so both surfaces agree.
    func testSuggestRanksByRelevance() {
        let entries = [
            BrowserQuickSearchEntry(id: "a", title: "Alpha", url: URL(string: "https://alpha.example.com/")!, detail: "History", kind: .history),
            BrowserQuickSearchEntry(id: "b", title: "Beta Blog", url: URL(string: "https://blog.example.org/beta")!, detail: "History", kind: .history),
        ]
        let results = Omnibox.suggest("beta", entries: entries)
        XCTAssertEqual(results.map(\.id), ["b"])
    }

    func testSuggestReturnsEmptyForEmptyQuery() {
        XCTAssertTrue(Omnibox.suggest("", entries: [BrowserQuickSearchEntry(id: "a", title: "Alpha", url: URL(string: "https://alpha.example.com/")!, detail: "History", kind: .history)]).isEmpty)
    }
}
