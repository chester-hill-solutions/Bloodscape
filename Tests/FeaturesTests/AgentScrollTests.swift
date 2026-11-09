import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The scroll seam: a wheel event that reports where the document ended up, and a scroll addressed at
/// the element rather than a delta (`FIELD-NOTES-16.md` §3).
@MainActor
@Suite("Agent scrolling")
struct AgentScrollTests {

    private struct Harness {
        var controller: BrowserController
        var tab: FakeEngineTab
        var itemID: SidebarItemID
    }

    private func makeHarness() -> Harness {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        let item = SidebarItem(content: .tab(TabContent(url: nil)))
        let space = Space(
            title: "Agent",
            profileID: agentProfile,
            unpinned: [item],
            content: [ContentPane(itemID: item.id)]
        )
        workspace.windows[0].spaces.append(space)
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        _ = controller.makeTab(for: item.id, in: NSView(), bounds: .zero)
        return Harness(controller: controller, tab: engine.createdTabs.last!, itemID: item.id)
    }

    private func position(y: Double) -> EngineScrollPosition {
        EngineScrollPosition(
            x: 0, y: y, scrollWidth: 1280, scrollHeight: 4_400, viewportWidth: 1280, viewportHeight: 713
        )
    }

    @Test("a wheel scroll reports where the document ended up")
    func wheelScrollReportsThePosition() async throws {
        let harness = makeHarness()
        harness.tab.acceptsScroll = true
        harness.tab.scrollPosition = position(y: 800)

        let scroll = try await harness.controller.agentScroll(
            itemID: harness.itemID, deltaX: 0, deltaY: 800
        )

        #expect(scroll.deltaY == 800)
        #expect(scroll.position?.y == 800)
        #expect(scroll.position?.scrollHeight == 4_400)
        #expect(harness.tab.requestedScrollPositionFrames == [nil], "the result asks the top document")
    }

    @Test("a backend with no scroll read leaves the position absent, not zero")
    func wheelScrollWithoutAReadIsAbsent() async throws {
        let harness = makeHarness()
        harness.tab.acceptsScroll = true

        let scroll = try await harness.controller.agentScroll(
            itemID: harness.itemID, deltaX: 0, deltaY: 800
        )

        #expect(scroll.position == nil)
    }

    @Test("scroll_into_view returns the box the element holds afterwards, judged in viewport")
    func scrollIntoViewReportsTheRemeasuredBox() async throws {
        let harness = makeHarness()
        harness.tab.viewportSize = EngineViewport(width: 1280, height: 713)
        harness.tab.elementBoxSlots = [
            EngineElementBoxSlot(
                found: true, role: "textbox", box: .init(x: 100, y: 240, width: 200, height: 32)
            )
        ]
        harness.tab.scrollPosition = position(y: 900)

        let result = try await harness.controller.agentScrollIntoView(
            itemID: harness.itemID, handle: "eh_field"
        )

        #expect(result.handle == "eh_field")
        #expect(result.role == "textbox")
        #expect(result.box.y == 240)
        #expect(result.isInViewport == true)
        #expect(result.position?.y == 900)
        #expect(harness.tab.requestedElementBoxHandles == ["eh_field"])
        #expect(harness.tab.requestedScrollPositionFrames == [nil], "a top-document handle reads the top document")
    }

    /// A scroll that ran but left the element off screen is a fact to report, not a refusal: the
    /// caller needs to know the scroll did not reach it, and the result says `in_viewport: false`.
    @Test("scroll_into_view reports an element that is still outside the viewport")
    func scrollIntoViewCanReportOutside() async throws {
        let harness = makeHarness()
        harness.tab.viewportSize = EngineViewport(width: 1280, height: 713)
        harness.tab.elementBoxSlots = [
            EngineElementBoxSlot(
                found: true, role: "link", box: .init(x: 10, y: 1_018, width: 40, height: 20)
            )
        ]

        let result = try await harness.controller.agentScrollIntoView(
            itemID: harness.itemID, handle: "eh_link"
        )

        #expect(result.isInViewport == false, "the element is still below the fold and the result says so")
    }

    @Test("a backend that cannot measure its viewport reports no in-viewport judgement")
    func scrollIntoViewWithoutAViewportIsUnknown() async throws {
        let harness = makeHarness()
        harness.tab.elementBoxSlots = [
            EngineElementBoxSlot(
                found: true, role: "link", box: .init(x: 10, y: 40, width: 40, height: 20)
            )
        ]

        let result = try await harness.controller.agentScrollIntoView(
            itemID: harness.itemID, handle: "eh_link"
        )

        #expect(result.isInViewport == nil, "false would claim the element is off screen; the truth is unknown")
    }

    @Test("a stale handle is refused, and no scroll is delivered")
    func staleHandleIsRefused() async throws {
        let harness = makeHarness()
        harness.tab.elementBoxSlots = [EngineElementBoxSlot(found: false)]

        await #expect(throws: AgentPageActionError.noSuchHandle("eh_gone")) {
            _ = try await harness.controller.agentScrollIntoView(
                itemID: harness.itemID, handle: "eh_gone"
            )
        }
        #expect(harness.tab.scrollDeltas.isEmpty, "nothing was delivered for a handle the page does not carry")
    }
}
