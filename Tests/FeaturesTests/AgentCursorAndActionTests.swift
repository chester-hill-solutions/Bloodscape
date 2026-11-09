import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// §8's two mechanisms, at the seam: the ordered `agent_action_completed` event, and the **implicit**
/// cursor the acting verbs record.
///
/// Both fire from the controller's own acting verbs, so an agent's call and a menu action that reach the
/// same method cannot disagree about whether something happened — and the event carries the tab's profile,
/// which is what lets the surface scope its delivery (`AGENT-SURFACE.md` §6).
@MainActor
@Suite("Agent actions — the completed event and the cursor")
struct AgentCursorAndActionTests {

    @MainActor
    private final class Recorder: AgentEventReporting {
        var events: [AgentEvent] = []
        func agentEvent(_ event: AgentEvent) { events.append(event) }

        var actions: [AgentActionCompletedEvent] {
            events.compactMap { if case .agentActionCompleted(let e) = $0 { return e } else { return nil } }
        }
    }

    private struct Harness {
        var controller: BrowserController
        var engine: FakeEngine
        var recorder: Recorder
        var agentTab: SidebarItemID
        var agentProfile: EngineProfileID
    }

    private func makeController() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )

        let agentTab = SidebarItem(content: .tab(TabContent(url: nil)))
        // The agent's space is the window's active one and the tab is a pane's selected tab, so acting is
        // permitted — the display precondition the acting verbs require. These tests are about the event and
        // the cursor, not the precondition, which `AgentPageActionTests` owns.
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [agentTab],
            content: [ContentPane(itemID: agentTab.id)]
        )
        workspace.windows[0].spaces.append(space)
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        let recorder = Recorder()
        controller.eventReporter = recorder
        return Harness(
            controller: controller,
            engine: engine,
            recorder: recorder,
            agentTab: agentTab.id,
            agentProfile: agentProfile
        )
    }

    private func giveTheTabABrowser(_ harness: Harness) {
        _ = harness.controller.makeTab(for: harness.agentTab, in: NSView(), bounds: .zero)
    }

    private func linkBox(_ tab: FakeEngineTab) {
        tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: .init(x: 0, y: 0, width: 10, height: 10))
        ]
    }

    // MARK: agent_action_completed

    @Test("a click announces agent_action_completed, with the tool, the tab, the profile and the point")
    func clickAnnouncesCompletion() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        linkBox(harness.engine.createdTabs[0])

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)

        let action = try #require(harness.recorder.actions.first, "a successful click must announce itself")
        #expect(action.tool == "click")
        #expect(action.tabID == harness.agentTab)
        #expect(action.profileID == harness.agentProfile, "the tab's profile is what routes the delivery")
        // The summary carries the point the click was sent to, so a client can say *where*.
        #expect(action.summary.contains("(5, 5)"), "the summary names the clicked point; got \(action.summary)")
    }

    @Test("a typing action announces agent_action_completed too")
    func typingAnnouncesCompletion() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].elementBoxSlots = [.init(found: true, role: "textbox", box: .init(x: 0, y: 0, width: 10, height: 10))]

        _ = try await harness.controller.agentTypeText(itemID: harness.agentTab, handle: "eh_1", text: "abc")

        let action = try #require(harness.recorder.actions.first)
        #expect(action.tool == "type_text")
        #expect(action.profileID == harness.agentProfile)
        #expect(action.summary.contains("3 characters"))
    }

    /// A refused action reports nothing: "completed" must mean it did.
    @Test("a refused click announces nothing")
    func refusedClickIsSilent() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].elementBoxSlots = [EngineElementBoxSlot(found: false)]

        await #expect(throws: AgentPageActionError.noSuchHandle("eh_9")) {
            _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_9", clickCount: 1)
        }
        #expect(harness.recorder.actions.isEmpty, "a failed action must not appear as completed")
    }

    // MARK: The cursor

    @Test("a click records the cursor at the point it clicked, and the ring stays there")
    func cursorIsSetAndPersists() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        linkBox(tab)

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)

        let cursor = try #require(harness.controller.agentCursor, "an acting verb with a point must draw a ring")
        #expect(cursor.itemID == harness.agentTab)
        #expect(cursor.point == EnginePoint(x: 5, y: 5), "the cursor sits where the click was sent")
        #expect(cursor.tool == "click")

        // It does **not** expire. It used to, after 1.1 s, and a person watching six clicks in a row missed
        // all six — so "still there after the pane redraws" is the property that matters, and a settled state
        // change (which redraws the pane) must not clear it.
        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(url: nil, title: "later", isLoading: false)
        )
        #expect(
            harness.controller.agentCursorPoint(for: harness.agentTab) != nil,
            "a settled redraw is not a reason to forget where the agent acted — the mark *is* the point"
        )
    }

    @Test("a navigation clears the ring, because the DOM it marked is gone")
    func aNavigationClearsTheCursor() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        linkBox(tab)

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        #expect(harness.controller.agentCursorPoint(for: harness.agentTab) != nil)

        // The load-*started* edge, not the settle edge: by the time a load settles, a mark on the old DOM has
        // been wrong for a while.
        tab.delegate?.engineTab(
            tab,
            didUpdate: EngineNavigationState(
                url: URL(string: "https://elsewhere.example/"), title: "", isLoading: true
            )
        )
        #expect(
            harness.controller.agentCursorPoint(for: harness.agentTab) == nil,
            "a mark that outlives its DOM points at nothing, which is worse than having none"
        )
        // The sidebar's mark describes the same DOM, so it goes on the same edge — this is the only event
        // that invalidates the *fact* as well as the point.
        #expect(
            harness.controller.agentLastActedItemID == nil,
            "the last-acted mark describes a page that no longer exists, so it must go too"
        )
    }

    @Test("a click on a different tab draws no ring for this pane")
    func cursorIsScopedToTheTab() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        linkBox(harness.engine.createdTabs[0])

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)

        #expect(harness.controller.agentCursorPoint(for: SidebarItemID(rawValue: "si_other")) == nil)
    }

    // MARK: Confinement (D7)

    /// The ring is a mark on a page the person is looking at *in the agent's space*. When they leave for
    /// their own space the ring must not follow them — but the sidebar's "the agent acted here" mark must
    /// survive, or background work becomes invisible the moment somebody looks away.
    @Test("the ring is hidden outside the active agent space, and the last-acted mark survives")
    func theRingIsConfinedToTheActiveAgentSpace() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        linkBox(harness.engine.createdTabs[0])

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        #expect(harness.controller.agentCursorPoint(for: harness.agentTab) != nil)
        #expect(harness.controller.agentLastActedItemID == harness.agentTab)

        // A person creates and switches to their own space — the ordinary way out of the agent space.
        harness.controller.perform(CommandID("cmd.newSpace"))

        let agentSpace = try #require(harness.controller.workspace.spaceContaining(item: harness.agentTab))
        #expect(
            harness.controller.activeSpace?.id != agentSpace.id,
            "the switch has to have happened, or this test proves nothing"
        )
        #expect(
            harness.controller.agentCursorPoint(for: harness.agentTab) == nil,
            "the ring must not draw on a page the person did not summon (D7)"
        )
        #expect(
            harness.controller.agentLastActedItemID == harness.agentTab,
            "the sidebar's mark is the persistent signal; leaving the space must not erase it"
        )
    }

    @Test("a person selecting a row clears the ring and keeps the last-acted mark")
    func selectingARowClearsTheRing() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        linkBox(harness.engine.createdTabs[0])

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        #expect(harness.controller.agentCursor != nil)

        harness.controller.select(item: harness.agentTab)

        #expect(harness.controller.agentCursor == nil, "a person choosing the row dismisses the ring")
        #expect(
            harness.controller.agentLastActedItemID == harness.agentTab,
            "the row's dot is what says the agent worked here; it must not be cleared with the ring"
        )
    }

    @Test("clearAgentCursor clears the ring and nothing else")
    func clearAgentCursorLeavesTheMark() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        linkBox(harness.engine.createdTabs[0])

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        #expect(harness.controller.agentCursor != nil)

        harness.controller.clearAgentCursor()

        #expect(harness.controller.agentCursor == nil)
        #expect(harness.controller.agentCursorPoint(for: harness.agentTab) == nil)
        #expect(harness.controller.agentLastActedItemID == harness.agentTab)
    }

    /// With no reporter attached, an action still records its cursor and announces nothing, and nothing
    /// traps: the surface is removable (`AGENT-SURFACE.md` §9).
    @Test("with no reporter the cursor still works and nothing traps")
    func noReporterIsSilent() async throws {
        let harness = makeController()
        harness.controller.eventReporter = nil
        giveTheTabABrowser(harness)
        linkBox(harness.engine.createdTabs[0])

        _ = try await harness.controller.agentClick(itemID: harness.agentTab, handle: "eh_1", clickCount: 1)
        #expect(harness.controller.agentCursor != nil)
        #expect(harness.recorder.actions.isEmpty)
    }

    /// `FIELD-NOTES-16.md` §1: a box can be hundreds of pixels below the viewport, and the click
    /// used to be dispatched there and reported as delivered. It must refuse instead, and a refused
    /// action announces nothing.
    @Test("a click whose target is outside the viewport is refused, not reported as delivered")
    func clickOutsideViewportIsRefused() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        let tab = harness.engine.createdTabs[0]
        tab.viewportSize = EngineViewport(width: 1024, height: 713)
        tab.elementBoxSlots = [
            .init(found: true, role: "button", box: .init(x: 100, y: 1018, width: 20, height: 20))
        ]

        await #expect(throws: AgentPageActionError.outsideViewport(
            x: 110, y: 1028, width: 1024, height: 713
        )) {
            _ = try await harness.controller.agentClick(
                itemID: harness.agentTab, handle: "eh_1", clickCount: 1
            )
        }
        #expect(harness.recorder.actions.isEmpty, "a refused click must not be announced as completed")
    }

    @Test("click_at refuses a CSS point outside the viewport")
    func clickAtOutsideViewportIsRefused() async throws {
        let harness = makeController()
        giveTheTabABrowser(harness)
        harness.engine.createdTabs[0].cssViewportSize = EngineViewport(width: 713, height: 713)

        await #expect(throws: AgentPageActionError.outsideViewport(
            x: 720, y: 100, width: 713, height: 713
        )) {
            _ = try await harness.controller.agentClickAt(
                itemID: harness.agentTab, point: EnginePoint(x: 720, y: 100), clickCount: 1
            )
        }
    }
}
