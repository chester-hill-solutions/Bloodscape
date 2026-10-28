import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The AGENT sidebar group is **person-opened** (`INTERACTION-SURFACE-PLAN.md` D1/D2, G6).
///
/// It used to render every agent tab's title as soon as the agent opened one: chrome, and page text,
/// on the person's screen without them asking. The header now carries only the literal "AGENT" and a
/// count; the rows exist only while the person has opened the group. These tests assert that as
/// model behaviour — `agentSectionItems` is empty until `toggleAgentSection()` — because a view
/// condition is not something a unit test can hold, but a model that returns no items is.
@MainActor
@Suite("Agent sidebar group — closed until a person opens it")
struct AgentSidebarSectionTests {

    /// A fresh controller on a bootstrapped workspace with an agent profile and space, and no store,
    /// so nothing is persisted. Mirrors `AgentScopeTests.makeController`.
    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    /// One agent tab, with a title a leak would be visible in: `displayTitle` falls back to the host,
    /// so "secret.example" is what a rendered row would say.
    @discardableResult
    private func openAgentTab(_ controller: BrowserController) throws -> SidebarItemID {
        try controller.agentOpenTab(
            url: URL(string: "https://secret.example/bank-statement"),
            spaceID: nil
        )
    }

    @Test("the group starts closed: the count shows, no row does")
    func defaultsClosed() throws {
        let controller = makeController()
        try openAgentTab(controller)

        #expect(controller.agentItemCount > 0, "the agent's tab exists and is counted")
        #expect(
            controller.agentSectionItems.isEmpty,
            "no agent row may render before the person opens the group"
        )
        #expect(!controller.isAgentSectionExpanded)
    }

    @Test("toggling is the person's opener and flips the rows both ways")
    func togglingRevealsAndHides() throws {
        let controller = makeController()
        try openAgentTab(controller)
        let agentSpaceID = try #require(controller.agentSpaceID)
        let agentItems = try #require(controller.workspace.space(agentSpaceID)).allItems

        controller.toggleAgentSection()

        #expect(controller.isAgentSectionExpanded)
        #expect(!controller.agentSectionItems.isEmpty)
        #expect(
            controller.agentSectionItems.map(\.id) == agentItems.map(\.id),
            "expanding shows exactly the agent's items, in the model's order"
        )

        controller.toggleAgentSection()

        #expect(!controller.isAgentSectionExpanded)
        #expect(controller.agentSectionItems.isEmpty, "collapsing hides every row again")
    }

    @Test("the header label is a count, not a page title")
    func labelIsContentFree() throws {
        let controller = makeController()
        try openAgentTab(controller)
        controller.toggleAgentSection()

        let label = controller.agentSectionLabel
        #expect(label.contains("Agent tabs"))
        #expect(label.contains("\(controller.agentItemCount)"))

        let titles = controller.agentSectionItems.map { controller.displayTitle(for: $0) }
        #expect(titles.allSatisfy { !$0.isEmpty }, "the fixture titles must be real, or the check is vacuous")
        for title in titles {
            #expect(!label.contains(title), "the always-visible header must not carry the title “\(title)”")
        }
        for leaked in ["secret", "bank", "statement"] {
            #expect(!label.contains(leaked), "the header must not carry “\(leaked)”")
        }
    }

    @Test("opening an agent tab is not a person action — it leaves the group closed")
    func openingATabDoesNotExpandTheGroup() throws {
        let controller = makeController()
        #expect(!controller.isAgentSectionExpanded, "a fresh session starts closed")

        try openAgentTab(controller)

        #expect(controller.agentItemCount > 0, "the count is the only thing the agent can raise")
        #expect(!controller.isAgentSectionExpanded, "no agent event may open the group")
        #expect(controller.agentSectionItems.isEmpty)
    }

    /// The disclosure is chrome only: opening it must not move the person's view, which is the same
    /// invariant the agent verbs are held to (G10). A toggle that switched to the agent's space — the
    /// tempting shortcut, since that is what a row click does — would fail here.
    @Test("expanding and collapsing move no space, pane, tab, omnibox or selection")
    func togglingDoesNotMoveTheView() throws {
        let controller = makeController()
        try openAgentTab(controller)

        let space = controller.activeSpace?.id
        let pane = controller.activePane?.id
        let item = controller.activePane?.itemID
        let omnibox = controller.omniboxText
        let panes = controller.panes.map(\.id)

        controller.toggleAgentSection()
        controller.toggleAgentSection()

        #expect(controller.activeSpace?.id == space)
        #expect(controller.activePane?.id == pane)
        #expect(controller.activePane?.itemID == item)
        #expect(controller.omniboxText == omnibox)
        #expect(controller.panes.map(\.id) == panes)
    }
}
