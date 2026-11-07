import EngineBridge
import XCTest

@testable import BaseKit

final class HistoryTests: XCTestCase {

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-history-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    private func url(_ string: String) -> URL { URL(string: string)! }

    // MARK: Recording

    func testRecordsAVisit() {
        var history = HistoryStore(fileURL: tempURL())
        XCTAssertTrue(history.record(url("https://example.com"), title: "Example"))

        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries[0].title, "Example")
        XCTAssertEqual(history.entries[0].visitCount, 1)
    }

    /// The rule that stops history filling up with duplicates of the page you are on.
    func testRevisitingUpdatesRatherThanDuplicates() {
        var history = HistoryStore(fileURL: tempURL())
        let page = url("https://example.com")
        history.record(page, title: "Example", at: Date(timeIntervalSince1970: 100))
        history.record(url("https://other.com"), title: "Other", at: Date(timeIntervalSince1970: 200))
        history.record(page, title: "Example", at: Date(timeIntervalSince1970: 300))

        XCTAssertEqual(history.entries.count, 2, "the same URL must not appear twice")
        XCTAssertEqual(history.entries[0].url, page, "a revisit moves the entry to the front")
        XCTAssertEqual(history.entries[0].visitCount, 2)
        XCTAssertEqual(history.entries[1].url, url("https://other.com"))
    }

    func testRevisitUpgradesAPlaceholderTitle() {
        var history = HistoryStore(fileURL: tempURL())
        let page = url("https://example.com")
        history.record(page, title: "")
        history.record(page, title: "Real Title")

        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries[0].title, "Real Title")
    }

    func testRevisitDoesNotOverwriteATitleWithAnEmptyOne() {
        var history = HistoryStore(fileURL: tempURL())
        let page = url("https://example.com")
        history.record(page, title: "Real Title")
        history.record(page, title: "")

        XCTAssertEqual(history.entries[0].title, "Real Title", "a late empty title is not an improvement")
    }

    /// `about:blank` is what every new tab starts as; recording it would make "recent" useless.
    func testIgnoresNonNavigableURLs() {
        var history = HistoryStore(fileURL: tempURL())
        for raw in ["about:blank", "chrome://newtab/", "file:///tmp/x.html", "data:text/plain,hi"] {
            XCTAssertFalse(history.record(url(raw), title: raw), "\(raw) should not be recorded")
        }
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testIgnoresSchemeWithNoHost() {
        var history = HistoryStore(fileURL: tempURL())
        XCTAssertFalse(history.record(url("https://"), title: "nothing"))
        XCTAssertTrue(history.entries.isEmpty)
    }

    // MARK: Bounding

    func testEntriesAreCappedAndOldestAreDropped() {
        var history = HistoryStore(fileURL: tempURL(), limit: 3)
        for index in 1...5 {
            history.record(url("https://site\(index).com"), title: "Site \(index)",
                           at: Date(timeIntervalSince1970: TimeInterval(index)))
        }

        XCTAssertEqual(history.entries.count, 3)
        XCTAssertEqual(history.entries.map(\.title), ["Site 5", "Site 4", "Site 3"],
                       "the cap must drop the oldest, not the newest")
    }

    // MARK: Searching

    func testSearchMatchesTitleAndURL() {
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://example.com/a"), title: "Alpha", at: Date(timeIntervalSince1970: 1))
        history.record(url("https://beta.example/x"), title: "Beta", at: Date(timeIntervalSince1970: 2))

        XCTAssertEqual(history.search("Alpha").map(\.title), ["Alpha"])
        XCTAssertEqual(history.search("beta.example").map(\.title), ["Beta"])
    }

    func testSearchRanksTitleAboveURL() {
        var history = HistoryStore(fileURL: tempURL())
        // `needle` appears in the *title* of one and only in the *URL* of the other.
        history.record(url("https://a.example/x"), title: "needle page", at: Date(timeIntervalSince1970: 1))
        history.record(url("https://needle.example/y"), title: "unrelated", at: Date(timeIntervalSince1970: 2))

        XCTAssertEqual(history.search("needle").map(\.title), ["needle page", "unrelated"])
    }

    func testSearchIsCaseAndDiacriticInsensitive() {
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://example.com"), title: "Café")
        XCTAssertEqual(history.search("cafe").count, 1)
        XCTAssertEqual(history.search("CAFÉ").count, 1)
    }

    func testEmptyQueryReturnsMostRecentFirst() {
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://one.example"), title: "One", at: Date(timeIntervalSince1970: 1))
        history.record(url("https://two.example"), title: "Two", at: Date(timeIntervalSince1970: 2))

        XCTAssertEqual(history.search("").map(\.title), ["Two", "One"])
        XCTAssertEqual(history.recent().map(\.title), ["Two", "One"])
    }

    func testSearchReturnsNothingForNoMatch() {
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://example.com"), title: "Example")
        XCTAssertTrue(history.search("zzzz").isEmpty)
    }

    // MARK: Persistence

    func testRoundTripsThroughDisk() throws {
        let file = tempURL()
        var history = HistoryStore(fileURL: file)
        history.record(url("https://example.com/a"), title: "Alpha", at: Date(timeIntervalSince1970: 10))
        history.record(url("https://example.com/b"), title: "Beta", at: Date(timeIntervalSince1970: 20))
        try history.save()

        let reloaded = HistoryStore.load(from: file)
        XCTAssertEqual(reloaded.entries, history.entries)
        XCTAssertEqual(reloaded.recent().map(\.title), ["Beta", "Alpha"])
    }

    /// A malformed history file must not stop the browser from starting.
    func testCorruptFileLoadsAsEmpty() throws {
        let file = tempURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json at all".utf8).write(to: file)

        let loaded = HistoryStore.load(from: file)
        XCTAssertTrue(loaded.entries.isEmpty)
    }

    func testMissingFileLoadsAsEmpty() {
        XCTAssertTrue(HistoryStore.load(from: tempURL()).entries.isEmpty)
    }

    /// Entries are ordered most-recent-first on load even if the file was written out of order.
    func testLoadSortsByRecency() throws {
        let file = tempURL()
        let snapshot = HistoryStore.Snapshot(entries: [
            HistoryEntry(url: url("https://old.example"), title: "Old", visitedAt: Date(timeIntervalSince1970: 1)),
            HistoryEntry(url: url("https://new.example"), title: "New", visitedAt: Date(timeIntervalSince1970: 9)),
        ])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file)

        XCTAssertEqual(HistoryStore.load(from: file).recent().map(\.title), ["New", "Old"])
    }

    // MARK: Attribution (SR-9)

    /// Two profiles visiting one address are two facts, not one. A shared entry would let the second
    /// visit overwrite the first's attribution, which is how a scoped reader ends up being shown
    /// somebody else's visit under its own name.
    func testTwoProfilesVisitingTheSameAddressAreTwoEntries() {
        let profileA = EngineProfileID(rawValue: "pf_a")
        let profileB = EngineProfileID(rawValue: "pf_b")
        var history = HistoryStore(fileURL: tempURL())

        history.record(url("https://example.com"), title: "A saw it", profileID: profileA)
        history.record(url("https://example.com"), title: "B saw it", profileID: profileB)

        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(history.recent(limit: 10, inProfile: profileA).map(\.title), ["A saw it"])
        XCTAssertEqual(history.recent(limit: 10, inProfile: profileB).map(\.title), ["B saw it"])
    }

    /// The dedupe still applies *within* a profile — the rule it was originally written for.
    func testRevisitingWithinOneProfileStillUpdatesRatherThanDuplicates() {
        let profile = EngineProfileID(rawValue: "pf_a")
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://example.com"), title: "First", profileID: profile)
        history.record(url("https://example.com"), title: "Second", profileID: profile)

        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(history.entries.first?.title, "Second")
    }

    func testAScopedQuerySeesOnlyItsOwnProfile() {
        let mine = EngineProfileID(rawValue: "pf_a")
        let theirs = EngineProfileID(rawValue: "pf_b")
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://needle.example/mine"), title: "needle mine", profileID: mine)
        history.record(url("https://needle.example/theirs"), title: "needle theirs", profileID: theirs)
        history.record(url("https://quiet.example"), title: "quiet", profileID: mine)

        XCTAssertEqual(history.search("needle", limit: 10, inProfile: mine).map(\.title), ["needle mine"])
        XCTAssertEqual(history.search("needle", limit: 10).count, 2, "the unscoped form is the person's view")
    }

    /// A visit recorded before attribution has no owner, and "nobody's" must not resolve to "whoever
    /// is asking" — the safe direction for a scoped reader is to see less, never to guess.
    func testUnattributedEntriesAreInvisibleToAScopedQuery() {
        let profile = EngineProfileID(rawValue: "pf_a")
        var history = HistoryStore(fileURL: tempURL())
        history.record(url("https://legacy.example"), title: "Legacy")  // no profile at all

        XCTAssertTrue(history.recent(limit: 10, inProfile: profile).isEmpty)
        XCTAssertEqual(history.recent(limit: 10).count, 1, "…but the person's own view still has it")
    }

    /// A `history.json` written before this existed has no `profileID` key. It must **decode** rather
    /// than fail, and what it decodes to must be unattributed — so an upgrade cannot silently
    /// attribute the person's old browsing to whoever asks first.
    func testAFileWrittenBeforeAttributionDecodesAsUnattributed() throws {
        let file = tempURL()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = #"{"entries":[{"id":"\#(UUID().uuidString)","url":"https://old.example","title":"Old","visitedAt":0,"visitCount":1}]}"#
        try Data(legacy.utf8).write(to: file)

        let loaded = HistoryStore.load(from: file)
        XCTAssertEqual(loaded.entries.count, 1)
        XCTAssertNil(loaded.entries.first?.profileID)
    }

    /// Profile ids are minted per launch, so a persisted row must be re-pointed at the live id.
    func testRemapsPerLaunchProfileIDs() {
        var history = HistoryStore(fileURL: tempURL())
        let stale = EngineProfileID(rawValue: "pf_older-launch")
        let live = EngineProfileID.mint()
        history.record(url("https://example.com"), title: "Example", profileID: stale)

        XCTAssertEqual(history.remapProfiles([stale: live]), 1)
        XCTAssertEqual(history.recent(limit: 10, inProfile: live).count, 1,
                       "the scoped read the agent makes must see the row after the remap")
        XCTAssertTrue(history.recent(limit: 10, inProfile: stale).isEmpty)
        XCTAssertEqual(history.remapProfiles([stale: live]), 0, "a remap is idempotent")
    }
}
