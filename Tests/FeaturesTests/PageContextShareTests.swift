import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// WS-H H4: sharing a page's text into a chat is an explicit person act, removal is explicit, a
/// navigation marks the snapshot stale rather than silently updating it, and the audit records the
/// action and ids — never the text.
@MainActor
@Suite("Shared page context")
struct PageContextShareTests {

    private final class Surface: AgentSurfaceControlling, @unchecked Sendable {
        var events: [(PageContextAuditAction, PageSessionID, SidebarItemID, Bool)] = []
        var agentHTTPStatus = AgentHTTPStatusSnapshot(
            isEnabled: false, isListening: false, port: 0, sessionCount: 0, tokenHex: nil
        )
        var cdpStatus = CDPAttachmentSnapshot.off
        var onStatusChange: (@Sendable () -> Void)?
        func startAgentHTTP() {}
        @discardableResult func stopAgentHTTP() -> Int { 0 }
        @discardableResult func disconnectAllAgentClients() -> Int { 0 }
        @discardableResult func disconnectAgentClient(sessionID: String) -> Bool { false }
        func recordPageContextEvent(
            pageSessionID: PageSessionID,
            sourceTabID: SidebarItemID,
            action: PageContextAuditAction,
            allowed: Bool
        ) {
            events.append((action, pageSessionID, sourceTabID, allowed))
        }
    }

    private struct Harness {
        var controller: BrowserController
        var surface: Surface
        var itemA: SidebarItem
        var itemB: SidebarItem
        var tabA: FakeEngineTab
    }

    private func makeHarness() -> Harness {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        let itemA = SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.example/")!)))
        let itemB = SidebarItem(content: .tab(TabContent(url: URL(string: "https://b.example/")!)))
        let space = Space(
            title: "Two tabs", profileID: profile,
            unpinned: [itemA, itemB],
            content: [ContentPane(itemID: itemA.id), ContentPane(itemID: itemB.id)]
        )
        workspace.windows[0].spaces = [space]
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine, workspace: workspace, windowID: workspace.windows[0].id
        )
        _ = controller.makeTab(for: itemA.id, in: NSView(), bounds: .zero)
        _ = controller.makeTab(for: itemB.id, in: NSView(), bounds: .zero)
        let surface = Surface()
        controller.attachAgentSurface(surface)
        controller.select(item: itemA.id)
        return Harness(
            controller: controller, surface: surface,
            itemA: itemA, itemB: itemB, tabA: engine.createdTabs.first!
        )
    }

    @Test("sharing a page attaches its text to the chat and audits ids, not text")
    func shareAppearsInTheThread() async throws {
        let harness = makeHarness()
        let page = try #require(harness.controller.activePageSessionID)
        harness.tabA.pageText = "Shared page text"

        await harness.controller.sharePage(itemID: harness.itemA.id)

        let shared = try #require(harness.controller.activePageSessionSharedContexts.first)
        #expect(shared.sourceTabID == harness.itemA.id)
        #expect(shared.text == "Shared page text")
        #expect(shared.isStale == false)
        #expect(harness.surface.events.count == 1)
        let event = try #require(harness.surface.events.first)
        #expect(event.0 == .share)
        #expect(event.1 == page)
        #expect(event.2 == harness.itemA.id)
        #expect(event.3 == true)
    }

    @Test("a navigation marks the snapshot stale, and removal deletes it")
    func navigationMarksStaleAndRemovalDeletes() async throws {
        let harness = makeHarness()
        harness.tabA.pageText = "Before navigation"
        await harness.controller.sharePage(itemID: harness.itemA.id)
        #expect(harness.controller.activePageSessionSharedContexts.first?.isStale == false)

        // A load starts on the shared tab: the engine has already advanced its document version.
        harness.tabA.documentVersion = 1
        var state = harness.tabA.state
        state.isLoading = true
        harness.controller.engineTab(harness.tabA, didUpdate: state)

        let stale = try #require(harness.controller.activePageSessionSharedContexts.first)
        #expect(stale.isStale, "the old text must not claim to describe the new document")
        #expect(stale.text == "Before navigation")
        #expect(harness.surface.events.contains { $0.0 == .invalidate })

        harness.controller.removeSharedContext(sourceTabID: harness.itemA.id)
        #expect(harness.controller.activePageSessionSharedContexts.isEmpty)
        #expect(harness.surface.events.contains { $0.0 == .remove })
    }

    @Test("a share belongs to the active page's chat, not to another page's")
    func shareIsScopedToTheActivePage() async throws {
        let harness = makeHarness()
        let pageA = try #require(harness.controller.activePageSessionID)
        harness.tabA.pageText = "A's text"
        await harness.controller.sharePage(itemID: harness.itemA.id)

        harness.controller.select(item: harness.itemB.id)
        let pageB = try #require(harness.controller.activePageSessionID)
        #expect(pageB != pageA)
        #expect(harness.controller.activePageSessionSharedContexts.isEmpty,
                "B's chat must not inherit A's shared page")

        harness.controller.select(item: harness.itemA.id)
        #expect(harness.controller.activePageSessionSharedContexts.first?.text == "A's text")
    }
}
