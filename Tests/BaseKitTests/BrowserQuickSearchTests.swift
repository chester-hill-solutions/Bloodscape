import BaseKit
import Foundation
import Testing

@Suite("Quick switch ranks profile-provided destinations deterministically")
struct BrowserQuickSearchTests {
    private func entry(_ id: String, title: String, url: String? = nil, detail: String = "",
                       kind: BrowserQuickSearchEntry.Kind = .tab) -> BrowserQuickSearchEntry {
        BrowserQuickSearchEntry(id: id, title: title, url: URL(string: url ?? "https://example.invalid/\(id)")!,
                                detail: detail, kind: kind)
    }

    @Test("exact, prefix and substring destinations precede subsequence matches")
    func literalMatchesRankBeforeFuzzy() {
        let entries = [entry("fuzzy", title: "Cobalt Atlas Team"), entry("substring", title: "A cat story"),
                       entry("prefix", title: "Cat notes"), entry("exact", title: "cat")]
        #expect(BrowserQuickSearch.search("cat", entries: entries).map(\.id) == ["exact", "prefix", "substring", "fuzzy"])
    }

    @Test("case and accents are folded consistently, including percent-encoded URLs")
    func caseDiacriticAndURLMatching() {
        let entries = [entry("dessert", title: "Crème Brûlée"),
                       entry("record", title: "A record", url: "https://example.invalid/caf%C3%A9", kind: .history)]
        #expect(BrowserQuickSearch.search("  CREME   BRULEE \n", entries: entries).map(\.id) == ["dessert"])
        #expect(BrowserQuickSearch.search("cafe", entries: entries).map(\.id) == ["record"])
    }

    @Test("every query word must match, and words can come from title, URL and detail")
    func termsCanSpanFields() {
        let entries = [entry("roadmap", title: "Project Crab", url: "https://example.invalid/roadmap", detail: "Agent work"),
                       entry("other", title: "Project Crab", detail: "Agent work")]
        #expect(BrowserQuickSearch.search("crab roadmap agent", entries: entries).map(\.id) == ["roadmap"])
        #expect(BrowserQuickSearch.search("crab roadmap zzzzzz", entries: entries).isEmpty)
    }

    @Test("an exact phrase outranks distributed words, which outrank fuzzy word matches")
    func phraseAndDistributedLiteralRanking() {
        let entries = [entry("fuzzy", title: "Alphabetic beetroot area"),
                       entry("distributed", title: "Alpha", url: "https://example.invalid/beta"),
                       entry("phrase", title: "Alpha Beta")]
        #expect(BrowserQuickSearch.search("alpha beta", entries: entries).map(\.id) == ["phrase", "distributed", "fuzzy"])
    }

    @Test("equal ranks preserve the caller's recent order and do not mutate destinations")
    func stableTies() {
        let entries = [entry("recent", title: "Shared"), entry("older", title: "Shared", kind: .history),
                       entry("oldest", title: "Shared")]
        #expect(BrowserQuickSearch.search("shared", entries: entries) == entries)
        #expect(BrowserQuickSearch.search("shared", entries: entries) == BrowserQuickSearch.search("SHARED", entries: entries))
    }

    @Test("empty queries keep recent order and all limits stay between zero and thirty")
    func emptyAndBoundedResults() {
        let entries = (0..<60).map { entry("row-\($0)", title: "Entry \($0)") }
        #expect(BrowserQuickSearch.search(" \n ", entries: entries) == Array(entries.prefix(30)))
        #expect(BrowserQuickSearch.search("entry", entries: entries, limit: 100).count == 30)
        #expect(BrowserQuickSearch.search("", entries: entries, limit: 2) == Array(entries.prefix(2)))
        #expect(BrowserQuickSearch.search("entry", entries: entries, limit: -1).isEmpty)
        #expect(BrowserQuickSearch.search("entry", entries: entries, limit: 0).isEmpty)
    }

    @Test("arrow selection wraps in either direction without leaving the result bounds")
    func arrowMovement() {
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: -1, from: 0, resultCount: 3) == 2)
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: 1, from: 2, resultCount: 3) == 0)
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: Int.min, from: 2, resultCount: 3) == 0)
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: 1, from: 29, resultCount: 100) == 0)
    }

    @Test("empty and shrinking results cannot leave a stale selectable row")
    func changingResultBounds() {
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: 1, from: 2, resultCount: 0) == nil)
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: -1, from: nil, resultCount: -5) == nil)
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: 0, from: 20, resultCount: 2) == 1)
        #expect(BrowserQuickSearch.selectedIndex(afterMoving: 0, from: nil, resultCount: 2) == 0)
    }
}
