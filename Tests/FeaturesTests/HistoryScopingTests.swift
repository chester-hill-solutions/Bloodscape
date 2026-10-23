import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// SR-9, tested from the side the register cannot reach: the **rule** lives in the controller, not in the
/// store. `HistoryStore` will faithfully record whatever it is handed, and the snapshot will faithfully
/// scope whatever it is told to — so what has to be tested is *what the controller records at all*.
///
/// Two rules, and they run in opposite directions:
///
///   * an **incognito** profile writes nothing, which is the ordinary browser rule and here is also what
///     keeps "an agent's browsing leaves nothing behind" true; and
///   * a recorded visit carries the profile that made it, so a scoped read has something to scope by.
///
/// Neither is provable at the store, which is the point.
@MainActor
@Suite("History attribution — what the controller is allowed to record")
struct HistoryScopingTests {

    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    /// Drives a settled load, which is the only thing that records — a load in progress must not.
    ///
    /// (This comment used to add *"or a redirect chain would leave every hop in history"*, which was never
    /// what the code did: recording fires on every settled **tick**, deduped per tab by URL, so a hop that
    /// reports its own settled state with a *distinct* URL does leave a row. See `HANDOVER.md` §4.F and
    /// `recordVisit`'s own comment.)
    private func settle(_ controller: BrowserController, itemID: SidebarItemID, url: String, title: String) throws {
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))
        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(url: URL(string: url), title: title, isLoading: false)
        )
    }

    @Test("an agent's browsing is never written to history — an incognito profile leaves no trace")
    func agentBrowsingIsNotRecorded() throws {
        let controller = makeController()
        let agentItem = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)

        try settle(controller, itemID: agentItem, url: "https://agent.example/", title: "Agent page")

        #expect(
            controller.history.entries.isEmpty,
            "the agent's profile is incognito, so a visit in it must not reach disk — SR-9's other half"
        )
    }

    @Test("the person's browsing is recorded, and attributed to the profile that made it")
    func userBrowsingIsRecordedAndAttributed() throws {
        let controller = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        try settle(controller, itemID: itemID, url: "https://user.example/", title: "User page")

        let entry = try #require(controller.history.entries.first)
        #expect(entry.title == "User page")
        let profileID = try #require(controller.workspace.spaceContaining(item: itemID)?.profileID)
        #expect(
            entry.profileID == profileID,
            "an unattributed entry is one no scoped read can ever return — the field is what makes the boundary enforceable at all"
        )
    }

    /// The asymmetry, stated as one assertion: after both browsings, the log holds the person's visit and
    /// not the agent's — so the person sees what happened on their machine, and the agent sees neither.
    @Test("the log keeps the person's visit and drops the agent's")
    func theTwoDirectionsAreAsymmetric() throws {
        let controller = makeController()
        let userItem = try #require(controller.activePane?.itemID)
        let agentItem = try controller.agentOpenTab(url: URL(string: "https://agent.example/"), spaceID: nil)
        let agentProfile = try #require(controller.workspace.agentProfileID)
        let userProfile = try #require(controller.workspace.defaultProfileID)

        try settle(controller, itemID: agentItem, url: "https://agent.example/", title: "Agent page")
        try settle(controller, itemID: userItem, url: "https://user.example/", title: "User page")

        #expect(controller.history.recent(limit: 50).map(\.title) == ["User page"])
        #expect(controller.history.recent(limit: 50, inProfile: agentProfile).isEmpty)
        #expect(controller.history.recent(limit: 50, inProfile: userProfile).map(\.title) == ["User page"])
    }

    // MARK: D1 — the redirect double-row, and the dedupe that was one size for all tabs

    /// The guard inside `recordVisit` is per **tab**, and the distinction is the fix rather than a nicety. A
    /// settled tab reports further state changes while it sits on one address — title, favicon, progress — and
    /// none of those is a visit. But the same address reached in a *different* tab is a real second visit, and
    /// one app-wide "last URL" silently swallowed it: the worse error, because it loses data rather than
    /// inflating a number.
    @Test("a settled tab reporting the same address again is one visit, not one per tick")
    func repeatedSettlesOnOneAddressAreOneVisit() throws {
        let controller = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))
        let state = EngineNavigationState(
            url: URL(string: "https://once.example/"), title: "Once", isLoading: false
        )

        tab.delegate?.engineTab(tab, didUpdate: state)
        tab.delegate?.engineTab(tab, didUpdate: state)

        let entry = try #require(controller.history.entries.first)
        #expect(
            entry.visitCount == 1,
            "two ticks on one address is one visit: the store dedupes per (url, profile) by *counting*, so an unguarded tick inflates the count rather than adding a row"
        )
    }

    @Test("the same address reached in a second tab is a second visit")
    func theSameAddressInAnotherTabIsAVisit() throws {
        let controller = makeController()
        let userSpace = try #require(controller.workspace.windows.first?.spaces.first)
        let first = try #require(controller.activePane?.itemID)

        try settle(controller, itemID: first, url: "https://same.example/", title: "Same")

        controller.openTab(url: URL(string: "https://same.example/"), spaceID: userSpace.id)
        let second = try #require(controller.activePane?.itemID)
        #expect(second != first, "the new tab must be a distinct item, or this test proves nothing")
        try settle(controller, itemID: second, url: "https://same.example/", title: "Same")

        let entry = try #require(controller.history.entries.first)
        #expect(
            entry.visitCount == 2,
            "two tabs reaching one address is two visits — exactly the case a single app-wide last-URL guard swallowed"
        )
        #expect(
            controller.history.entries.count == 1,
            "and the store still keeps one row per (url, profile), which is what makes the count the right evidence"
        )
    }

    /// The behaviour D1 **documents** rather than fixes: a redirect whose intermediate hop reports its own
    /// settled state with a distinct URL leaves two rows. Pinned so the accepted behaviour is a decision on
    /// the record, instead of the over-claim the comment used to carry.
    @Test("a redirect hop that reports its own settled state earns its own row")
    func aRedirectHopWithItsOwnSettledStateIsItsOwnRow() throws {
        let controller = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        try settle(controller, itemID: itemID, url: "https://redirect.example/?hop", title: "Hop")
        try settle(controller, itemID: itemID, url: "https://redirect.example/", title: "Landed")

        #expect(
            controller.history.entries.map(\.url.absoluteString).sorted()
                == ["https://redirect.example/", "https://redirect.example/?hop"],
            "two distinct addresses are two rows; the engine does not report that a redirect is in progress, so this is recorded rather than hidden"
        )
    }
}
