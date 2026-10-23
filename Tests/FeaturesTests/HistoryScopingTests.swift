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

    /// Drives a settled load, which is the only thing that records — a load in progress must not, or a
    /// redirect chain would leave every hop in history.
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
}
