import AppKit
import BaseKit
import EngineBridge
@testable import Features
import Foundation
import Testing

/// H2: the active page session owns the active conversation, so the existing Agent work panel is
/// per-page without a second chat surface. Two tabs must never share a thread, and an unread answer
/// must be counted on the tab it belongs to.
@MainActor
@Suite("Per-page chats")
struct PageChatTests {

    private struct Harness {
        var controller: BrowserController
        var itemA: SidebarItem
        var itemB: SidebarItem
        var tabA: any EngineTab
        var tabB: any EngineTab
        var sessionID: String
    }

    private func makeHarness() -> Harness {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        let itemA = SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.example/")!)))
        let itemB = SidebarItem(content: .tab(TabContent(url: URL(string: "https://b.example/")!)))
        let space = Space(
            title: "Two tabs",
            profileID: profile,
            unpinned: [itemA, itemB],
            content: [ContentPane(itemID: itemA.id), ContentPane(itemID: itemB.id)]
        )
        workspace.windows[0].spaces = [space]
        workspace.windows[0].activeSpaceID = space.id

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        let tabA = controller.makeTab(for: itemA.id, in: NSView(), bounds: .zero)!
        let tabB = controller.makeTab(for: itemB.id, in: NSView(), bounds: .zero)!

        let sessionID = "as_page_chat"
        controller.agentActivity.agentDidOpenSession(
            AgentSessionInfo(id: sessionID, name: "Test agent", profileID: profile)
        )
        controller.personTurns.draftSessionID = sessionID
        return Harness(
            controller: controller, itemA: itemA, itemB: itemB,
            tabA: tabA, tabB: tabB, sessionID: sessionID
        )
    }

    private func ask(_ harness: Harness, item: SidebarItem, tab: any EngineTab, question: String) {
        let prepared = harness.controller.preparePersonTurn(
            itemID: item.id, tab: tab, kind: .page, text: "Text for \(item.title)"
        )
        #expect(prepared)
        harness.controller.personTurns.composer = question
        harness.controller.personTurns.hasConsent = true
        harness.controller.sendPersonTurn()
    }

    @Test("two tabs own different page sessions and conversations")
    func tabsHaveSeparateSessions() throws {
        let harness = makeHarness()

        harness.controller.select(item: harness.itemA.id)
        let pageA = try #require(harness.controller.ensurePageSession(for: harness.itemA.id))
        #expect(harness.controller.personTurns.activeConversationID == pageA.conversationID)

        harness.controller.select(item: harness.itemB.id)
        let pageB = try #require(harness.controller.ensurePageSession(for: harness.itemB.id))
        #expect(pageB.id != pageA.id)
        #expect(pageB.conversationID != pageA.conversationID)
        #expect(harness.controller.personTurns.activeConversationID == pageB.conversationID)
    }

    @Test("a question sent on one tab never appears on the other tab's thread")
    func questionsStayOnTheirPage() throws {
        let harness = makeHarness()

        harness.controller.select(item: harness.itemA.id)
        ask(harness, item: harness.itemA, tab: harness.tabA, question: "What is on A?")
        #expect(harness.controller.personTurns.displayedTurns.map(\.question) == ["What is on A?"])

        harness.controller.select(item: harness.itemB.id)
        #expect(harness.controller.personTurns.displayedTurns.isEmpty,
                "B's thread must not contain A's question")

        ask(harness, item: harness.itemB, tab: harness.tabB, question: "What is on B?")
        #expect(harness.controller.personTurns.displayedTurns.map(\.question) == ["What is on B?"])

        // Switching back restores A's thread intact, with its own turn and no trace of B's.
        harness.controller.select(item: harness.itemA.id)
        #expect(harness.controller.personTurns.displayedTurns.map(\.question) == ["What is on A?"])
    }

    @Test("an unread answer is counted on its page and cleared by opening that page's chat")
    func unreadBubbleIsPerPage() throws {
        let harness = makeHarness()

        harness.controller.select(item: harness.itemA.id)
        ask(harness, item: harness.itemA, tab: harness.tabA, question: "Question for A")
        let turn = try #require(harness.controller.personTurns.displayedTurns.first)

        // Move to B before the answer arrives: the answer belongs to A's thread and is unread there.
        harness.controller.select(item: harness.itemB.id)
        _ = try harness.controller.personTurns.answer(
            sessionID: harness.sessionID, turnID: turn.id, answer: "Answer for A"
        )
        #expect(harness.controller.pageSessionUnreadCount(for: harness.itemA.id) == 1)
        #expect(harness.controller.pageSessionUnreadCount(for: harness.itemB.id) == 0)

        harness.controller.openPageChat(for: harness.itemA.id)
        #expect(harness.controller.pageSessionUnreadCount(for: harness.itemA.id) == 0)
        #expect(harness.controller.activePageSessionTabID == harness.itemA.id)
    }
}
