import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// `close_tabs` closes a **batch** of the caller's own agent-space tabs, each through the same
/// archived, undoable close path as `close_tab` (`FIELD-NOTES-12.md` §8, WS-U4).
///
/// The contract under test is threefold: the filter really scopes (an agent must not close the
/// world on a vague filter, and at least one filter is required at the catalogue), the authority
/// rules really protect (a kept or person-claimed tab, and another session's tab, are skips — not
/// batch failures, not closes), and the rest of `agentCloseTab`'s rules hold unchanged (the
/// last-pane rule, never moving the person's view).
@MainActor
@Suite("Bulk tab close (close_tabs)")
struct CloseTabsTests {

    private func makeController() -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let controller = BrowserController.make(
            engine: engine,
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
        return (controller, engine)
    }

    private func open(_ controller: BrowserController, _ url: String) throws -> SidebarItemID {
        try controller.agentOpenTab(url: URL(string: url), spaceID: nil)
    }

    @Test("a url_prefix filter closes only the matching tabs; the rest stay open")
    func urlPrefixClosesOnlyMatches() throws {
        let (controller, _) = makeController()
        let quotes = try open(controller, "https://quotes.example/list")
        let csv = try open(controller, "https://quotes.example/export.csv")
        let feed = try open(controller, "https://feed.example/")

        let batch = try controller.agentCloseTabs(
            filter: AgentTabCloseFilter(urlPrefix: "https://quotes.example"), limit: 50
        )

        #expect(Set(batch.closed) == [quotes, csv])
        #expect(batch.skipped.isEmpty)
        #expect(controller.workspace.item(quotes) == nil)
        #expect(controller.workspace.item(csv) == nil)
        #expect(controller.workspace.item(feed) != nil, "the non-matching tab stays open")
    }

    @Test("title_contains matches the live page title, case-insensitively")
    func titleContainsMatchesLiveTitle() throws {
        let (controller, engine) = makeController()
        let report = try open(controller, "https://reports.example/2026")
        _ = try open(controller, "https://other.example/")
        engine.createdTabs[0].state = EngineNavigationState(
            url: URL(string: "https://reports.example/2026"), title: "Annual REPORT"
        )

        let batch = try controller.agentCloseTabs(
            filter: AgentTabCloseFilter(titleContains: "report"), limit: 50
        )

        #expect(batch.closed == [report])
        #expect(controller.workspace.item(report) == nil)
    }

    @Test("a tab the person kept is never bulk-closed; it is reported skipped")
    func keptTabIsSkipped() throws {
        let (controller, _) = makeController()
        let kept = try open(controller, "https://quotes.example/keep")
        let ordinary = try open(controller, "https://quotes.example/drop")
        controller.keepAgentTab(kept)

        // Authorize after the keep, whose takeover bumps the cooperation generation.
        let context = try controller.agentAuthorizeOperation(sessionID: "s", tool: "close_tabs", itemID: nil)
        let batch = try AgentOperationContext.$current.withValue(context) {
            try controller.agentCloseTabs(
                filter: AgentTabCloseFilter(urlPrefix: "https://quotes.example"), limit: 50
            )
        }

        #expect(batch.closed == [ordinary])
        #expect(batch.skipped == [kept])
        #expect(controller.workspace.item(kept) != nil, "the kept tab survives the batch")
        #expect(controller.workspace.item(ordinary) == nil)
    }

    @Test("another session's tab is skipped; the caller's own tab closes")
    func foreignSessionTabIsSkipped() throws {
        let (controller, _) = makeController()
        let mine = try open(controller, "https://mine.example/")
        let theirs = try open(controller, "https://theirs.example/")
        controller.agentAttributeTab(mine, toSession: "me")
        controller.agentAttributeTab(theirs, toSession: "other")

        let context = try controller.agentAuthorizeOperation(sessionID: "me", tool: "close_tabs", itemID: nil)
        let batch = try AgentOperationContext.$current.withValue(context) {
            try controller.agentCloseTabs(
                filter: AgentTabCloseFilter(urlPrefix: "https://"), limit: 50
            )
        }

        #expect(batch.closed == [mine])
        #expect(batch.skipped == [theirs])
        #expect(controller.workspace.item(theirs) != nil, "another session's tab is never this batch's to close")
    }

    @Test("the limit bounds how many tabs the batch considers")
    func limitBoundsTheBatch() throws {
        let (controller, _) = makeController()
        let first = try open(controller, "https://one.example/")
        let second = try open(controller, "https://two.example/")
        let third = try open(controller, "https://three.example/")

        let batch = try controller.agentCloseTabs(
            filter: AgentTabCloseFilter(urlPrefix: "https://"), limit: 2
        )

        #expect(batch.closed.count == 2)
        let left = [first, second, third].filter { controller.workspace.item($0) != nil }
        #expect(left.count == 1, "exactly one tab remains open")
    }

    @Test("a space_id naming the person's space closes nothing of theirs")
    func personSpaceFilterTouchesNothing() throws {
        let (controller, _) = makeController()
        let userTab = try #require(controller.activePane?.itemID)
        let userSpace = try #require(controller.activeSpace?.id)
        let agent = try open(controller, "https://agent.example/")
        #expect(userTab != agent)

        let batch = try controller.agentCloseTabs(
            filter: AgentTabCloseFilter(spaceID: userSpace), limit: 50
        )

        #expect(batch.closed.isEmpty)
        #expect(controller.workspace.item(userTab) != nil, "the person's tab is unreachable by a bulk close")
        #expect(controller.workspace.item(agent) != nil)
    }
}
