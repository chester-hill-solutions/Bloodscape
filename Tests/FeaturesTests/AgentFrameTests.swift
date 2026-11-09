import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Frame enumeration and frame-addressed reads/actions through the controller.
///
/// The fake engine stands in for CEF's frame tree, so this covers the gate, parentage, origin
/// relation and the handle→frame routing. Whether CEF actually lists a cross-origin OOPIF is a
/// measured property of the pinned runtime, not something this test can assert.
@MainActor
@Suite("Frames")
struct AgentFrameTests {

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
        let tab = engine.createdTabs.last!
        tab.frames = [
            EngineFrame(id: "main", parentID: nil, name: "", url: "http://a.example/index", isMain: true),
            EngineFrame(id: "same", parentID: "main", name: "child", url: "http://a.example/child", isMain: false),
            EngineFrame(id: "cross", parentID: "main", name: "canvas", url: "http://b.example/canvas", isMain: false),
        ]
        return Harness(controller: controller, tab: tab, itemID: item.id)
    }

    @Test("list_frames reports parentage and the origin relation to the top document")
    func listsFrames() async throws {
        let harness = makeHarness()
        let frames = try await harness.controller.agentPageFrames(
            itemID: harness.itemID, maxFrames: 32, timeout: .seconds(1)
        )
        #expect(frames.count == 3)
        #expect(frames[0].isMain)
        #expect(frames[0].parentID == nil)
        #expect(frames[1].parentID == "main")
        #expect(frames[1].isSameOriginAsTop)
        #expect(frames[2].parentID == "main")
        #expect(frames[2].isSameOriginAsTop == false)
    }

    @Test("a frame read returns that document's text and leaves the top read unchanged")
    func readsAFrame() async throws {
        let harness = makeHarness()
        harness.tab.pageText = "top text"
        harness.tab.frameText["same"] = "child text"
        let top = try await harness.controller.agentPageText(
            itemID: harness.itemID, maxBytes: 1000, timeout: .seconds(1)
        )
        let child = try await harness.controller.agentPageText(
            itemID: harness.itemID, frameID: "same", maxBytes: 1000, timeout: .seconds(1)
        )
        #expect(top.text == "top text")
        #expect(child.text == "child text")
    }

    @Test("a stale frame id is noSuchFrame, never a silent top-document read")
    func refusesAStaleFrame() async throws {
        let harness = makeHarness()
        do {
            _ = try await harness.controller.agentPageText(
                itemID: harness.itemID, frameID: "gone", maxBytes: 100, timeout: .seconds(1)
            )
            Issue.record("expected noSuchFrame")
        } catch let error as AgentPageReadError {
            #expect(error == .noSuchFrame("gone"))
        }
    }

    @Test("a handle read in a frame clicks through that frame's document")
    func clicksAFrameHandle() async throws {
        let harness = makeHarness()
        let box = EngineElementHandles.Box(x: 10, y: 20, width: 30, height: 40)
        harness.tab.frameHandles["same"] = EngineElementHandles(
            elements: [.init(handle: "eh_frame", role: "link", text: "Docs", box: box)],
            isTruncated: false
        )
        harness.tab.elementBoxSlots = [
            EngineElementBoxSlot(found: true, role: "link", box: box)
        ]

        let elements = try await harness.controller.agentPageElements(
            itemID: harness.itemID, frameID: "same", maxHandles: 10, timeout: .seconds(1)
        )
        #expect(elements.elements.first?.frameID == "same")

        let click = try await harness.controller.agentClick(
            itemID: harness.itemID, handle: "eh_frame", clickCount: 1
        )
        #expect(click.handle == "eh_frame")
        #expect(harness.tab.requestedElementBoxHandles == ["eh_frame"])
    }

    /// `FIELD-NOTES-16.md` §9: an empty handle list is also what a loading page and a challenge look
    /// like. When the page's own text names a challenge, the read says so instead of leaving the
    /// caller to guess why there is nothing to click.
    @Test("an empty element read names a challenge from the page's text")
    func emptyReadDetectsAChallenge() async throws {
        let harness = makeHarness()
        harness.tab.elementHandles = EngineElementHandles(elements: [], isTruncated: false)
        harness.tab.pageText = "One more step. Please verify you are a human."

        let elements = try await harness.controller.agentPageElements(
            itemID: harness.itemID, maxHandles: 10, timeout: .seconds(1)
        )

        #expect(elements.elements.isEmpty)
        #expect(elements.challenge != nil, "the text named a challenge, so the empty read must say so")
        #expect(elements.challenge?.kind == .interactive)
        #expect(harness.tab.requestedPageTextBudgets == [4_096], "the classifier gets a bounded prefix, not the page")
    }

    /// The classifier runs only for an empty interactive top read: a page that offered elements is
    /// not re-read as text, and a frame read is not classified as the tab.
    @Test("a non-empty read does not spend a second read on challenge detection")
    func nonEmptyReadSkipsClassification() async throws {
        let harness = makeHarness()
        harness.tab.elementHandles = EngineElementHandles(
            elements: [.init(handle: "eh_1", role: "button", text: "Go", box: .init(x: 0, y: 0, width: 10, height: 10))],
            isTruncated: false
        )
        harness.tab.pageText = "Please verify you are a human."

        let elements = try await harness.controller.agentPageElements(
            itemID: harness.itemID, maxHandles: 10, timeout: .seconds(1)
        )

        #expect(elements.elements.count == 1)
        #expect(elements.challenge == nil)
        #expect(harness.tab.requestedPageTextBudgets.isEmpty, "a page with controls is not re-read")
    }
}
