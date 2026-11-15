import XCTest

@testable import BaseKit

final class SettingsTests: XCTestCase {

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-settings-\(UUID().uuidString)")
            .appendingPathComponent("settings.json")
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    // MARK: Defaults

    func testDefaultsAreSaneWithBlockingOnAndHostListsEmpty() {
        let settings = BrowserSettings.default

        XCTAssertEqual(settings.searchEngine, .duckDuckGo, "a fresh install needs a working engine, not an empty one")
        XCTAssertNil(settings.homepage, "nil means 'engine default', which is not the same as a blank page")
        XCTAssertNil(settings.newTabURL)
        XCTAssertNil(settings.downloadsDirectory)
        XCTAssertTrue(settings.blocksAdsAndTrackers,
                      "blocking that starts off makes a fresh install less protected than the settings screen implies")
        XCTAssertTrue(settings.additionalBlockedHosts.isEmpty,
                      "the bundled list is the baseline; the user's list must start empty")
        XCTAssertTrue(settings.allowedHosts.isEmpty)
        XCTAssertTrue(settings.restoreSessionOnLaunch)
        XCTAssertFalse(settings.persistSessionCookies,
                       "session-only cookies must require an explicit opt-in")
    }

    // MARK: Search engines

    func testEverySearchEngineHasANameSymbolAndHost() {
        for engine in BrowserSettings.SearchEngine.allCases {
            XCTAssertFalse(engine.displayName.isEmpty, "\(engine.rawValue) renders as a nameless row")
            XCTAssertFalse(engine.symbol.isEmpty, "\(engine.rawValue) has no SF Symbol, leaving a blank icon slot")
            XCTAssertFalse(engine.host.isEmpty, "\(engine.rawValue) has nothing to show beside its name")
        }

        let ids = BrowserSettings.SearchEngine.allCases.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate ids make list selection ambiguous")
    }

    func testEverySearchEngineTemplateIsAnHTTPSURLContainingThePlaceholder() {
        for engine in BrowserSettings.SearchEngine.allCases {
            let template = engine.searchTemplate
            XCTAssertTrue(template.contains("%s"),
                          "\(engine.rawValue) has no %s, so the query is dropped and every search lands on the engine's home page")

            let resolved = template.replacingOccurrences(of: "%s", with: "crab%20browser")
            let url = URL(string: resolved)
            XCTAssertEqual(url?.scheme, "https",
                           "\(engine.rawValue) must search over https or the query travels in clear")
            XCTAssertFalse((url?.host() ?? "").isEmpty,
                           "\(engine.rawValue) does not resolve to a host, so the search would go nowhere")
        }
    }

    // MARK: Codable

    func testCodableRoundTripPreservesEveryFieldIncludingTheOptionalURLs() throws {
        let original = BrowserSettings(
            homepage: url("https://home.example/"),
            newTabURL: url("https://newtab.example/"),
            searchEngine: .brave,
            downloadsDirectory: url("file:///tmp/crab-downloads/"),
            blocksAdsAndTrackers: false,
            additionalBlockedHosts: ["ads.example"],
            allowedHosts: ["shop.example"],
            restoreSessionOnLaunch: false,
            persistSessionCookies: false
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(BrowserSettings.self, from: data)

        XCTAssertEqual(decoded, original, "a field lost in the round trip is a setting that silently resets on relaunch")
        XCTAssertEqual(decoded.homepage, url("https://home.example/"))
        XCTAssertEqual(decoded.newTabURL, url("https://newtab.example/"))
        XCTAssertEqual(decoded.downloadsDirectory, url("file:///tmp/crab-downloads/"))
        XCTAssertFalse(decoded.persistSessionCookies, "the opt-out must survive the round trip")
    }

    /// A file written by an older build is missing keys a newer build added. That is an older
    /// file, not corruption, and it must not take the whole document down with it.
    func testDecodingTreatsMissingKeysAsDefaults() throws {
        let snapshot = try JSONDecoder().decode(SettingsStore.Snapshot.self, from: Data(#"{"settings":{}}"#.utf8))

        XCTAssertEqual(snapshot.settings, .default,
                       "an empty settings object must decode to defaults, not throw and reset the browser")
        XCTAssertFalse(snapshot.settings.persistSessionCookies,
                       "a file written before the key existed uses the privacy-preserving off default")
    }

    func testExplicitSessionCookieOptInSurvivesRoundTrip() throws {
        let original = BrowserSettings(persistSessionCookies: true)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(BrowserSettings.self, from: data)

        XCTAssertTrue(decoded.persistSessionCookies,
                      "an explicitly saved opt-in must remain enabled across relaunch")
    }

    // MARK: Store

    func testLoadFromAMissingPathYieldsDefaultsRatherThanFailing() {
        let store = SettingsStore.load(from: tempURL())

        XCTAssertEqual(store.settings, .default, "a first launch has no settings file and must not fail to start")
    }

    func testLoadFromACorruptFileYieldsDefaultsRatherThanThrowing() throws {
        let file = tempURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json at all".utf8).write(to: file)

        let store = SettingsStore.load(from: file)

        XCTAssertEqual(store.settings, .default, "a malformed settings file must not stop the browser from starting")
    }

    func testSavingAnEditedSettingSurvivesAReload() throws {
        let file = tempURL()
        var store = SettingsStore(fileURL: file)
        var edited = store.settings
        edited.searchEngine = .startpage
        edited.blocksAdsAndTrackers = false
        edited.additionalBlockedHosts = ["ads.example.com"]
        try store.update(edited)

        let reloaded = SettingsStore.load(from: file)

        XCTAssertEqual(reloaded.settings, edited, "a setting that does not survive a relaunch is the feature missing")
        XCTAssertEqual(reloaded.settings.searchEngine, .startpage)
        XCTAssertEqual(reloaded.settings.blocksAdsAndTrackers, false)
    }

    // MARK: Host normalisation

    func testNormaliseHostStripsEverythingButTheHost() {
        XCTAssertEqual(BrowserSettings.normaliseHost("https://ads.tracker.com/x?y=1#z"), "ads.tracker.com",
                       "a pasted URL must reduce to its host")
        XCTAssertEqual(BrowserSettings.normaliseHost("http://tracker.com"), "tracker.com")
        XCTAssertEqual(BrowserSettings.normaliseHost("tracker.com/path/to/thing"), "tracker.com")
        XCTAssertEqual(BrowserSettings.normaliseHost("tracker.com:8443"), "tracker.com",
                       "a port is not part of a host, and keeping it makes the entry never match")
        XCTAssertEqual(BrowserSettings.normaliseHost("https://user:pass@tracker.com:8443/x"), "tracker.com",
                       "credentials are not part of the site's identity and must not survive into the list")
        XCTAssertEqual(BrowserSettings.normaliseHost("https://www.tracker.com"), "tracker.com",
                       "www. is a convention, not a different site")
    }

    func testNormaliseHostLowercasesAndTrims() {
        XCTAssertEqual(BrowserSettings.normaliseHost("  HTTPS://WWW.Example.COM/Path  "), "example.com",
                       "case and surrounding whitespace must not create a second copy of the same host")
    }

    func testNormaliseHostAcceptsLocalhost() {
        XCTAssertEqual(BrowserSettings.normaliseHost("localhost"), "localhost",
                       "localhost is a real host even without a dot")
        XCTAssertEqual(BrowserSettings.normaliseHost("http://LOCALHOST:3000"), "localhost")
    }

    func testNormaliseHostRejectsImplausibleInputRatherThanGuessing() {
        for raw in ["", "   ", "example", "not a host", "ad s.example.com", "http://", "https:///path", "."] {
            XCTAssertNil(BrowserSettings.normaliseHost(raw),
                         "\(raw.debugDescription) is not a plausible host; normalising it would put an entry on the navigation path that can never match")
        }
    }

    // MARK: Blocklist bookkeeping

    func testAddBlockedHostNormalisesDedupesAndReportsWhetherItAdded() {
        var settings = BrowserSettings.default

        XCTAssertTrue(settings.addBlockedHost("https://WWW.Ads.example.com/path"),
                      "a first add must report true or the UI cannot tell the person it worked")
        XCTAssertEqual(settings.additionalBlockedHosts, ["ads.example.com"],
                       "the stored form must be the normalised host, not what was typed")

        XCTAssertFalse(settings.addBlockedHost("ads.example.com"),
                       "adding the same host twice must report false and not duplicate it")
        XCTAssertFalse(settings.addBlockedHost("http://user@ADS.example.com:8080/x"),
                       "the same host in another spelling is still the same host")
        XCTAssertEqual(settings.additionalBlockedHosts.count, 1)

        XCTAssertFalse(settings.addBlockedHost("not a host"),
                       "input that cannot be normalised must not be appended")
        XCTAssertEqual(settings.additionalBlockedHosts, ["ads.example.com"])
    }

    func testRemoveBlockedHostIsIdempotent() {
        var settings = BrowserSettings.default
        settings.addBlockedHost("ads.example.com")

        XCTAssertTrue(settings.removeBlockedHost("https://WWW.ads.example.com/x"),
                      "removing must accept the same spellings as adding")
        XCTAssertTrue(settings.additionalBlockedHosts.isEmpty)

        XCTAssertFalse(settings.removeBlockedHost("ads.example.com"),
                       "a second removal must report false rather than trap or corrupt the list")
    }

    func testAllowedHostListNormalisesDedupesAndRemovesTheSameWay() {
        var settings = BrowserSettings.default

        XCTAssertTrue(settings.addAllowedHost("Shop.Example.com"))
        XCTAssertEqual(settings.allowedHosts, ["shop.example.com"])
        XCTAssertFalse(settings.addAllowedHost("shop.example.com"))
        XCTAssertTrue(settings.removeAllowedHost("https://shop.example.com/x"))
        XCTAssertFalse(settings.removeAllowedHost("shop.example.com"))
    }
}
