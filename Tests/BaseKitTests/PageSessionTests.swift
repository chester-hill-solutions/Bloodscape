import EngineBridge
import Foundation
import Testing

@testable import BaseKit

@Suite("Per-page sessions")
struct PageSessionTests {

    private func session(
        tab: SidebarItemID = .mint(),
        profile: EngineProfileID = .mint(),
        conversation: String = "conversation",
        private isPrivate: Bool = false
    ) -> PageSession {
        PageSession(tabID: tab, profileID: profile, conversationID: conversation, isPrivate: isPrivate)
    }

    private func turn(tab: SidebarItemID, conversation: String = "conversation") -> PersonTurn {
        PersonTurn(
            conversationID: conversation,
            sessionID: "as_test",
            question: "What is this?",
            context: PersonTurnContext(
                kind: .page, tabID: tab, documentVersion: 1,
                url: "https://example.com/", text: "page text"
            )
        )
    }

    @Test("the store round-trips sessions and clears runtime attachments")
    func storeRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-page-sessions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var first = session()
        first.attachedSessionIDs = ["as_live"]
        let archive = PageSessionArchive(sessions: [first])
        let store = PageSessionStore(url: url)
        try store.save(archive)
        let loaded = try store.load()
        #expect(loaded.sessions.count == 1)
        #expect(loaded.sessions[0].id == first.id)
        #expect(loaded.sessions[0].attachedSessionIDs.isEmpty,
                "a transport connection must not survive a relaunch")
    }

    @Test("private sessions and private shared contexts are never persisted")
    func privateSessionsAreExcluded() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-page-sessions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let publicSession = session(conversation: "public")
        let privateSession = session(conversation: "private", private: true)
        var withPrivateShare = session(conversation: "shared")
        withPrivateShare.sharedContexts = [
            SharedPageContext(sourceTabID: .mint(), documentVersion: 1,
                              url: "https://private.example/", text: "secret", isPrivate: true),
        ]
        let store = PageSessionStore(url: url)
        try store.save(.init(sessions: [publicSession, privateSession, withPrivateShare]))
        let loaded = try store.load()
        #expect(loaded.sessions.map(\.conversationID) == ["public", "shared"])
        #expect(loaded.sessions.allSatisfy { $0.sharedContexts.isEmpty })
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("secret"))
    }

    @Test("an old conversation record without page metadata still decodes")
    func oldConversationRecordDecodes() throws {
        let tab = SidebarItemID.mint()
        let record = ConversationRecord(id: "conversation", turns: [turn(tab: tab)], draft: nil)
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any]
        )
        object.removeValue(forKey: "pageSessionID")
        object.removeValue(forKey: "tabID")
        object.removeValue(forKey: "sharedContexts")
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(ConversationRecord.self, from: old)
        #expect(decoded.pageSessionID == nil)
        #expect(decoded.tabID == nil)
        #expect(decoded.sharedContexts.isEmpty)
        #expect(decoded.turns.count == 1)
    }

    @Test("new page metadata round-trips on a conversation record")
    func pageMetadataRoundTrip() throws {
        let tab = SidebarItemID.mint()
        let page = PageSessionID.mint()
        let shared = SharedPageContext(sourceTabID: .mint(), documentVersion: 4,
                                       url: "https://shared.example/", text: "shared")
        let record = ConversationRecord(
            id: "conversation", turns: [turn(tab: tab)], draft: nil,
            pageSessionID: page, tabID: tab, sharedContexts: [shared]
        )
        let decoded = try JSONDecoder().decode(ConversationRecord.self, from: JSONEncoder().encode(record))
        #expect(decoded.pageSessionID == page)
        #expect(decoded.tabID == tab)
        #expect(decoded.sharedContexts == [shared])
    }

    @Test("a transport serves one page, and a turn for another page is refused")
    func routingSeparatesPages() throws {
        let tabA = SidebarItemID.mint()
        let tabB = SidebarItemID.mint()
        let pageA = session(tab: tabA, conversation: "a")
        let pageB = session(tab: tabB, conversation: "b")
        var router = PageSessionRouter(sessions: [pageA, pageB])
        try router.attach(transportID: "as_one", to: pageA.id)
        #expect(router.canRead(pageA.id, transportID: "as_one"))
        #expect(router.canRead(pageB.id, transportID: "as_one") == false)

        try router.route(turn(tab: tabA, conversation: "a"), to: pageA.id, transportID: "as_one")
        #expect(throws: PageSessionRoutingError.tabMismatch(expected: tabA, actual: tabB)) {
            try router.route(turn(tab: tabB, conversation: "b"), to: pageA.id, transportID: "as_one")
        }

        try router.attach(transportID: "as_one", to: pageB.id)
        #expect(router.canRead(pageA.id, transportID: "as_one") == false)
        #expect(router.canRead(pageB.id, transportID: "as_one"))
        #expect(router.pageSession(forTransport: "as_one")?.id == pageB.id)
    }

    @Test("sharing is explicit, refuses private pages, and is invalidated by navigation")
    func sharedContextRules() throws {        let tab = SidebarItemID.mint()
        let page = session(tab: tab, conversation: "a")
        var router = PageSessionRouter(sessions: [page])
        let sharedTab = SidebarItemID.mint()
        let shared = SharedPageContext(sourceTabID: sharedTab, documentVersion: 2,
                                       url: "https://shared.example/", text: "shared")
        try router.share(shared, into: page.id)
        #expect(router.session(forTab: tab)?.sharedContexts == [shared])

        let privateContext = SharedPageContext(sourceTabID: .mint(), documentVersion: 1,
                                               url: "https://private.example/", text: "secret", isPrivate: true)
        #expect(throws: PageSessionRoutingError.privateContext) {
            try router.share(privateContext, into: page.id)
        }

        router.invalidateSharedContexts(forTab: sharedTab, currentDocumentVersion: 3)
        let invalidated = try #require(router.session(forTab: tab)?.sharedContexts.first)
        #expect(invalidated.isStale, "a navigation keeps the snapshot as history and marks it stale")
        #expect(invalidated.text == "shared")

        router.removeSharedContext(sourceTabID: sharedTab, from: page.id)
        #expect(router.session(forTab: tab)?.sharedContexts.isEmpty == true)
    }

    /// The agent receives and feeds back these ids, so they must be the same strings the rest of the
    /// surface uses — never a nested `rawValue` object.
    @Test("the agent page-session summary encodes ids as strings")
    func summaryUsesStringIDs() throws {        let page = PageSessionID.mint()
        let tab = SidebarItemID.mint()
        let profile = EngineProfileID.mint()
        let summary = AgentPageSessionSummary(
            pageSessionID: page, tabID: tab, profileID: profile,
            url: "https://example.test/", title: "Example"
        )
        let object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any]
        )
        #expect(object["page_session_id"] as? String == page.rawValue)
        #expect(object["tab_id"] as? String == tab.rawValue)
        #expect(object["profile_id"] as? String == profile.rawValue)

        let decoded = try JSONDecoder().decode(
            AgentPageSessionSummary.self, from: JSONEncoder().encode(summary)
        )
        #expect(decoded == summary)
    }

    @Test("a stale shared context survives the archive with its mark")
    func staleSharedContextRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-page-sessions-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let page = session(conversation: "stale")
        var withContext = page
        withContext.sharedContexts = [
            SharedPageContext(
                sourceTabID: .mint(), documentVersion: 2,
                url: "https://shared.example/", text: "old text", isStale: true
            ),
        ]
        let store = PageSessionStore(url: url)
        try store.save(.init(sessions: [withContext]))
        let loaded = try store.load()
        let context = try #require(loaded.sessions.first?.sharedContexts.first)
        #expect(context.isStale)
        #expect(context.text == "old text")
    }
}
