import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("Saved conversations restore as history rather than page authority")
struct SavedConversationStartupTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("crab-saved-startup-" + UUID().uuidString)
    }

    private func controller(root: URL, workspace: WorkspaceStore, archive: ConversationStore,
                            restoringTabs: Bool) -> BrowserController {
        BrowserController.make(engine: FakeEngine(), store: workspace,
            history: HistoryStore(fileURL: root.appendingPathComponent("history.json")),
            downloads: DownloadStore(fileURL: root.appendingPathComponent("downloads.json")),
            settings: SettingsStore(fileURL: root.appendingPathComponent("settings.json"),
                settings: BrowserSettings(restoreSessionOnLaunch: restoringTabs)),
            conversationStore: archive)
    }

    @Test("saved drafts survive disabled tab restoration without choosing a replacement agent")
    func restoredDraftRequiresAnExplicitRecipient() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(store: archive)
        model.prepare(context: .init(kind: .selection, tabID: .mint(), documentVersion: 0,
            url: "https://captured.example/page", text: "Saved source"), requiresConsent: true, sessionID: nil)
        model.composer = "An unfinished saved question 🦀"
        let id = model.activeConversationID
        try model.saveActiveConversation()
        let c = controller(root: root, workspace: WorkspaceStore(url: root.appendingPathComponent("workspace.json")),
                           archive: archive, restoringTabs: false)
        #expect(!c.personTurns.isPresented && c.personTurns.composerFocusRequest == 0)
        #expect(c.personTurns.savedConversationIDs == [id])
        c.personTurns.selectConversation(id: id)
        #expect(c.personTurns.activeConversationID == id)
        #expect(c.personTurns.composer == "An unfinished saved question 🦀")
        #expect(!c.personTurns.hasConsent && c.personTurns.requiresConsent)
        #expect(c.cooperation.sharedTabs.isEmpty)
        let profile = try #require(c.workspace.agentProfileID)
        c.agentDidOpenSession(.init(id: "fresh-session", name: "A new connection", profileID: profile))
        c.openAgentWorkPanel()
        #expect(c.personTurns.draftSessionID == nil)
        #expect(c.personTurns.activeConversationID == id)
        #expect(try c.agentGetPersonTurns(sessionID: "fresh-session", includeAnswered: true, limit: 20).isEmpty)
    }

    @Test("a restored source never matches a new document at the same saved tab and address")
    func restoredSourceIsDetached() throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let workspace = WorkspaceStore(url: root.appendingPathComponent("workspace.json"))
        var saved = Workspace.bootstrap(defaultProfileID: .mint())
        let space = try #require(saved.windows.first?.spaces.first?.id)
        let url = URL(string: "https://captured.example/page")!
        let opened = saved.openTab(url: url, in: space)
        let item = try #require(opened)
        try workspace.save(saved)
        let model = PersonTurnModel(store: archive)
        model.prepare(context: .init(kind: .element, tabID: item, documentVersion: 0,
            url: url.absoluteString, text: "Old captured text", elementHandle: "eh_old", role: "button"),
            requiresConsent: true, sessionID: "old-session")
        model.composer = "Explain this saved element"
        try model.saveActiveConversation()
        let conversationID = model.activeConversationID
        let c = controller(root: root, workspace: workspace, archive: archive, restoringTabs: true)
        c.personTurns.selectConversation(id: conversationID)
        let tab = try #require(c.ensureTab(for: item) as? FakeEngineTab)
        #expect(tab.documentVersion == 0)
        let captured = try #require(c.personTurns.draftContext)
        #expect(captured.documentVersion == UInt64.max && captured.elementHandle == nil)
        #expect(!c.personContextIsCurrent(captured))
        #expect(!c.personTurns.hasConsent && c.cooperation.sharedTabs.isEmpty)
    }
}
