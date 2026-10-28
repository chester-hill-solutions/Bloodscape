import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// G8: **one omnibox write path.**
///
/// The address bar belongs to the person. Before this suite there were six automatic writers, and two of
/// them could reach the bar while the person was using it: an agent navigating the visible agent tab, and
/// the engine tick that navigation causes. Both are now refused by `syncOmnibox(itemID:origin:)`, and a
/// field that differs from the last value the controller wrote is never overwritten at all.
///
/// The tests drive the real controller against `FakeEngine`, so they exercise the same delegate and verb
/// paths the app does — a fake tick is the only way to produce the engine's own write without CEF.
@MainActor
@Suite("Omnibox — one write path")
struct OmniboxSyncTests {

    private struct Harness {
        var controller: BrowserController
        var agentSpaceID: SpaceID
        var personTab: SidebarItemID
        var secondPersonTab: SidebarItemID
        var agentTab: SidebarItemID
    }

    /// A workspace with a person space holding two tabs and an agent space holding one, the person's space
    /// active — the ordinary shape. `FakeEngine` and no store, so nothing is persisted.
    private func makeHarness() throws -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let personTab = workspace.windows[0].spaces[0].unpinned[0].id

        // A second person tab in the same space, so `select(item:)` has somewhere to go.
        let secondPersonTab = SidebarItem(
            content: .tab(TabContent(url: URL(string: "https://person.example/two")))
        )
        workspace.windows[0].spaces[0].append(secondPersonTab, to: .unpinned)
        workspace.windows[0].spaces[0].addPane(showing: secondPersonTab.id)

        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let agentTab = SidebarItem(
            content: .tab(TabContent(url: URL(string: "https://agent.example/start")))
        )
        let agentSpace = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [agentTab],
            content: [ContentPane(itemID: agentTab.id)]
        )
        workspace.windows[0].spaces.append(agentSpace)

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        // The bootstrap tab is the one the window starts on; give it an address so "person navigation"
        // has a visible before/after rather than an empty string either way.
        controller.navigate(itemID: personTab, to: try #require(URL(string: "https://person.example/one")))
        // The second tab's pane was added active, so put the first tab back on screen. Through
        // `select(item:)` — the person's own path — so the bar starts clean at that tab's address.
        controller.select(item: personTab)

        return Harness(
            controller: controller,
            agentSpaceID: agentSpace.id,
            personTab: personTab,
            secondPersonTab: secondPersonTab.id,
            agentTab: agentTab.id
        )
    }

    /// Drives the engine's own tick for an item — the delegate call CEF makes, reproduced by the fake.
    private func tick(_ harness: Harness, itemID: SidebarItemID, url: String) throws {
        let tab = try #require(
            harness.controller.makeTab(for: itemID, in: NSView(), bounds: .zero),
            "the engine cannot tick a tab that has no browser"
        )
        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(url: URL(string: url), title: "", isLoading: false)
        )
    }

    // MARK: Agent origin is refused

    @Test("an agent navigation on the visible agent tab leaves the person's address bar alone")
    func agentNavigationDoesNotRewriteTheBar() throws {
        let harness = try makeHarness()
        // The person opens the agent's space, so the agent tab is genuinely the active pane — the case
        // where the old code rewrote the bar.
        harness.controller.select(space: harness.agentSpaceID)
        #expect(harness.controller.activePane?.itemID == harness.agentTab)
        let before = harness.controller.omniboxText

        try harness.controller.agentNavigate(
            itemID: harness.agentTab,
            to: try #require(URL(string: "https://agent.example/work"))
        )

        #expect(harness.controller.omniboxText == before, "an agent must never write the person's bar")
        #expect(
            harness.controller.item(harness.agentTab)?.url?.absoluteString == "https://agent.example/work",
            "the navigation itself still happened — only the bar write is gated"
        )
    }

    @Test("an engine tick for an agent-owned item is refused, because the agent caused it")
    func engineTickForAnAgentItemIsRefused() throws {
        let harness = try makeHarness()
        harness.controller.select(space: harness.agentSpaceID)
        let before = harness.controller.omniboxText

        try tick(harness, itemID: harness.agentTab, url: "https://agent.example/tick")

        #expect(
            harness.controller.omniboxText == before,
            "refusing the verb and not its tick would let the same rewrite in one frame later"
        )
    }

    // MARK: Person and engine origins still write

    @Test("person navigation on the active tab updates the address bar")
    func personNavigationUpdatesTheBar() throws {
        let harness = try makeHarness()

        harness.controller.navigate(
            itemID: harness.personTab,
            to: try #require(URL(string: "https://person.example/three"))
        )

        #expect(harness.controller.omniboxText == "person.example/three")
        #expect(harness.controller.lastProgrammaticOmniboxWrite == "person.example/three")
    }

    @Test("an engine tick for a person-owned item updates the address bar")
    func engineTickForAPersonItemUpdates() throws {
        let harness = try makeHarness()

        try tick(harness, itemID: harness.personTab, url: "https://person.example/settled")

        #expect(harness.controller.omniboxText == "person.example/settled")
    }

    // MARK: The dirty guard

    @Test("closing the selected pane shows the remaining page address")
    func closingActivePaneRefreshesAddress() throws {
        let h = try makeHarness()
        h.controller.select(item: h.secondPersonTab)
        h.controller.perform(CommandID("cmd.archiveTab"), target: h.secondPersonTab)
        #expect(h.controller.activeItem?.id == h.personTab)
        #expect(h.controller.omniboxText == "person.example/one")
        #expect(h.controller.lastProgrammaticOmniboxWrite == "person.example/one")
    }

    @Test("closing a pane retains an intentionally unfinished address")
    func closingPanePreservesAddressDraft() throws {
        let h = try makeHarness()
        h.controller.select(item: h.secondPersonTab)
        h.controller.omniboxText = "a new unfinished address"
        h.controller.perform(CommandID("cmd.archiveTab"), target: h.secondPersonTab)
        #expect(h.controller.activeItem?.id == h.personTab)
        #expect(h.controller.omniboxText == "a new unfinished address")
    }

    @Test("a half-typed address survives a row click")
    func dirtyFieldSurvivesSelectItem() throws {
        let harness = try makeHarness()
        harness.controller.omniboxText = "half-typed nonsense"

        harness.controller.select(item: harness.secondPersonTab)

        #expect(harness.controller.omniboxText == "half-typed nonsense")
        #expect(
            harness.controller.activePane?.itemID == harness.secondPersonTab,
            "the selection still moved — the person's typing is what is protected, not the model"
        )
    }

    @Test("a half-typed address survives a space switch")
    func dirtyFieldSurvivesSelectSpace() throws {
        let harness = try makeHarness()
        harness.controller.omniboxText = "half-typed nonsense"

        harness.controller.select(space: harness.agentSpaceID)

        #expect(harness.controller.omniboxText == "half-typed nonsense")
    }

    @Test("a half-typed address survives an engine tick")
    func dirtyFieldSurvivesAnEngineTick() throws {
        let harness = try makeHarness()
        harness.controller.omniboxText = "half-typed nonsense"

        try tick(harness, itemID: harness.personTab, url: "https://person.example/settled")

        #expect(harness.controller.omniboxText == "half-typed nonsense")
    }

    @Test("submitting the typed address commits it, so the bar canonicalises and follows again")
    func submittingClearsTheDirtyState() throws {
        let harness = try makeHarness()
        harness.controller.omniboxText = "person.example/four"

        harness.controller.submitOmnibox()

        #expect(harness.controller.omniboxText == "person.example/four", "the bar shows the canonical form")
        #expect(
            harness.controller.lastProgrammaticOmniboxWrite == "person.example/four",
            "Enter is a commit, not more typing — the field is clean again"
        )

        // The proof that "clean" has an effect: a later automatic write is allowed through, which is what
        // keeps the bar honest across tab switches after someone has typed an address.
        try tick(harness, itemID: harness.personTab, url: "https://person.example/five")
        #expect(harness.controller.omniboxText == "person.example/five")
    }

    // MARK: The person's explicit revert

    @Test("reverting forces the tab's real address and re-arms automatic writes")
    func revertBypassesTheDirtyGuard() throws {
        let harness = try makeHarness()
        harness.controller.omniboxText = "half-typed nonsense"

        harness.controller.revertOmnibox()

        #expect(harness.controller.omniboxText == "person.example/one")
        #expect(
            harness.controller.lastProgrammaticOmniboxWrite == "person.example/one",
            "the revert is the controller's write, so the field is clean again"
        )

        // The proof that "clean" means something: the next automatic write is allowed through.
        try tick(harness, itemID: harness.personTab, url: "https://person.example/after")
        #expect(harness.controller.omniboxText == "person.example/after")
    }
}
