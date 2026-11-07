import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@testable import Features

/// Two windows write two whole-file archives. Before this, each controller loaded its own copy at
/// construction and saved that copy, so window 2's save deleted the row window 1 had just written —
/// silently, and only visible as missing history on the next launch.
///
/// The fix is ownership, not a merge heuristic: one `SharedPageSessions` router and one
/// `SharedConversations` archive are created by the first controller and adopted by the registry, so
/// every window reads and writes the same value. These tests drive two real controllers against one
/// file each and reload the file, which is the only way the loss was observable.
@MainActor
@Suite("Two windows share one archive")
struct MultiWindowArchiveTests {

    private struct Harness {
        var registry: WindowRegistry
        var first: BrowserController
        var pageStore: PageSessionStore
        var conversationStore: ConversationStore
    }

    private func makeHarness() -> Harness {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-multiwin-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let pageStore = PageSessionStore(url: root.appendingPathComponent("page-sessions.json"))
        let conversationStore = ConversationStore(url: root.appendingPathComponent("conversations.json"))

        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let document = WorkspaceDocument(workspace)
        let agentActivity = AgentActivityModel()
        let history = HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let downloads = DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        let first = BrowserController(
            engine: engine, document: document, windowID: workspace.windows[0].id,
            history: history, downloads: downloads,
            conversationStore: conversationStore, pageSessionStore: pageStore,
            agentActivity: agentActivity
        )
        let registry = WindowRegistry(
            document: document, engine: engine,
            history: history, downloads: downloads,
            conversationStore: conversationStore, pageSessionStore: pageStore,
            agentActivity: agentActivity
        )
        registry.windowPresenter = { _ in }
        registry.register(first)
        return Harness(
            registry: registry, first: first,
            pageStore: pageStore, conversationStore: conversationStore
        )
    }

    /// Opens and selects a tab, which is what gives it a durable page chat.
    private func pageChat(in controller: BrowserController, url: String) throws -> SidebarItemID {
        controller.openTab(url: URL(string: url))
        let item = try #require(controller.activeSpace?.allItems.last?.id)
        controller.select(item: item)
        _ = try #require(controller.ensurePageSession(for: item))
        return item
    }

    private func saveConversation(in controller: BrowserController, marker: String) throws -> String {
        controller.personTurns.prepare(
            context: PersonTurnContext(
                kind: .element, tabID: .mint(), documentVersion: 42,
                url: "https://captured.example/\(marker)", text: "Source \(marker)",
                role: "passage"
            ),
            requiresConsent: true,
            sessionID: "agent-\(marker)"
        )
        controller.personTurns.composer = "Question \(marker)"
        try controller.personTurns.saveActiveConversation()
        return controller.personTurns.activeConversationID
    }

    @Test("page chats saved by two windows both survive a reload")
    func pageSessionsFromTwoWindowsSurvive() throws {
        let harness = makeHarness()
        // Both windows exist before either writes. A controller that loads the archive at
        // construction and then saves its own copy is exactly the stale view that deleted rows.
        let second = try #require(harness.registry.newWindow())
        let firstTab = try pageChat(in: harness.first, url: "https://first.example/")
        let secondTab = try pageChat(in: second, url: "https://second.example/")

        #expect(secondTab != firstTab)
        let reloaded = try harness.pageStore.load()
        #expect(
            Set(reloaded.sessions.map(\.tabID)) == [firstTab, secondTab],
            "a save from one window must not delete the row the other wrote"
        )
    }

    @Test("saved conversations from two windows both survive a reload")
    func conversationsFromTwoWindowsSurvive() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let firstConversation = try saveConversation(in: harness.first, marker: "first")
        let secondConversation = try saveConversation(in: second, marker: "second")

        #expect(firstConversation != secondConversation)
        let reloaded = try harness.conversationStore.load()
        #expect(
            Set(reloaded.conversations.map(\.id)) == [firstConversation, secondConversation],
            "the second window's save must contribute, not replace"
        )
    }

    @Test("stopping a save removes only that conversation, never the other window's")
    func stoppingASaveRemovesOnlyItsOwn() throws {
        let harness = makeHarness()
        let second = try #require(harness.registry.newWindow())
        let firstConversation = try saveConversation(in: harness.first, marker: "first")
        let secondConversation = try saveConversation(in: second, marker: "second")
        try second.personTurns.stopSavingActiveConversation()

        let reloaded = try harness.conversationStore.load()
        #expect(reloaded.conversations.map(\.id) == [firstConversation])
        #expect(!reloaded.conversations.map(\.id).contains(secondConversation))
    }

    @Test("a corrupt archive is still refused, not overwritten by the shared owner")
    func corruptArchiveStillRefusesWrites() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-multiwin-corrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("conversations.json")
        let corrupt = Data("not an archive".utf8)
        try corrupt.write(to: url)

        let shared = SharedConversations(store: ConversationStore(url: url))
        let model = PersonTurnModel(schedulesExpiry: false, conversations: shared)
        #expect(!shared.canWrite)
        #expect(!model.canSaveActiveConversation)
        #expect(try Data(contentsOf: url) == corrupt, "the refusal must leave the file untouched")
    }
}
