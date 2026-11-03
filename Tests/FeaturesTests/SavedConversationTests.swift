import BaseKit
import Features
import Foundation
import Testing

@MainActor
@Suite("Saved conversations are explicit, detached and recoverable")
struct SavedConversationTests {
    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("crab-saved-model-" + UUID().uuidString) }
    private func context(_ text: String = "Captured source", isPrivate: Bool = false) -> PersonTurnContext {
        .init(kind: .element, tabID: .mint(), documentVersion: 42, url: "https://captured.example/source",
              text: text, elementHandle: "eh_never_restore", role: "passage", isPrivate: isPrivate)
    }
    private func prepare(_ model: PersonTurnModel, _ text: String = "Captured source", isPrivate: Bool = false) {
        model.prepare(context: context(text, isPrivate: isPrivate), requiresConsent: true, sessionID: "old-agent")
    }
    private func submit(_ model: PersonTurnModel, _ question: String = "Explain") throws -> PersonTurn {
        model.composer = question; model.hasConsent = true
        return try model.submit(connectedSessionIDs: ["old-agent"])
    }

    @Test("saving includes the current uncached draft and excludes every unsaved or private thread")
    func explicitSnapshotUsesActiveDraft() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model); model.composer = "SAVE THIS CURRENT DRAFT 🦀"
        let saved = model.activeConversationID
        #expect(model.canSaveActiveConversation && !model.isActiveConversationSaved)
        try model.saveActiveConversation()
        prepare(model, "UNSAVED SOURCE"); model.composer = "UNSAVED QUESTION"
        prepare(model, "PRIVATE SOURCE", isPrivate: true); model.composer = "PRIVATE QUESTION"
        #expect(!model.canSaveActiveConversation)
        model.flushSavedConversations()
        let archive = try store.load()
        #expect(archive.conversations.map(\.id) == [saved])
        #expect(archive.conversations.first?.draft?.composer == "SAVE THIS CURRENT DRAFT 🦀")
        let text = String(decoding: try Data(contentsOf: store.url), as: UTF8.self)
        #expect(!text.contains("UNSAVED") && !text.contains("PRIVATE") && !text.contains("eh_never_restore"))
    }

    @Test("restore does not select, present, focus, consent, schedule delivery or retain native source bindings")
    func restoreIsPassiveAndDisconnected() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model)
        let waiting = try submit(model)
        model.composer = "An unsent follow-up"
        try model.saveActiveConversation()
        let restored = PersonTurnModel(schedulesExpiry: false, store: store)
        #expect(restored.savedConversationIDs == [waiting.conversationID])
        #expect(!restored.isPresented && !restored.hasConsent && restored.composerFocusRequest == 0)
        #expect(!restored.isActiveConversationSaved && restored.draftSessionID == nil && restored.displayedTurns.isEmpty)
        #expect(restored.turns.first?.state == .disconnected)
        restored.selectConversation(id: waiting.conversationID)
        #expect(restored.composer == "An unsent follow-up" && restored.draftSessionID == "old-agent")
        #expect(restored.requiresConsent && !restored.hasConsent)
        #expect(restored.draftContext?.documentVersion == ConversationSource.detachedDocumentVersion)
        #expect(restored.draftContext?.elementHandle == nil)
        #expect(try restored.receive(sessionID: "another-agent", includeAnswered: false, limit: 10).isEmpty)
    }

    @Test("a saved revision restores its exact source answer, range and recipient without consent")
    func savedRevisionRestoresCanonicalBase() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model)
        let request = try submit(model)
        let answer = try model.answer(sessionID: "old-agent", turnID: request.id,
            answer: "Before OLD after 🦀", sourceQuotes: ["Captured source"])
        try model.revise(turn: answer, startUTF16: 7, lengthUTF16: 3)
        model.composer = "Replace only OLD"
        let revision = model.draftRevision
        try model.saveActiveConversation()
        let restored = PersonTurnModel(schedulesExpiry: false, store: store)
        restored.selectConversation(id: answer.conversationID)
        #expect(restored.draftRevision == revision && restored.composer == "Replace only OLD")
        #expect(restored.turns.first?.sourceQuotes == ["Captured source"] && !restored.hasConsent)
        #expect(restored.draftContext == restored.turns.first?.context)
        #expect(throws: PersonTurnError.consentRequired) { try restored.submit(connectedSessionIDs: ["old-agent"]) }
        restored.hasConsent = true
        let replacement = try restored.submit(connectedSessionIDs: ["old-agent"])
        let revised = try restored.answer(sessionID: "old-agent", turnID: replacement.id, answer: "NEW")
        #expect(revised.answer == "Before NEW after 🦀")
    }

    @Test("a later answer autosaves alongside an unchanged historical revision draft that remains unsafe to send")
    func staleRevisionDoesNotBlockNewAnswerPersistence() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model)
        let first = try submit(model)
        let original = try model.answer(sessionID: "old-agent", turnID: first.id, answer: "Before OLD after")
        let later = try submit(model, "A full follow-up is already pending")
        try model.revise(turn: original, startUTF16: 7, lengthUTF16: 3)
        model.composer = "Keep my exact replacement instruction"
        let target = model.draftRevision
        #expect(model.isDraftRevisionCurrent)
        try model.saveActiveConversation()
        let focus = model.composerFocusRequest
        _ = try model.answer(sessionID: "old-agent", turnID: later.id, answer: "A newer complete answer")
        #expect(!model.isDraftRevisionCurrent && model.draftRevision == target)
        #expect(model.composerFocusRequest == focus && model.composer == "Keep my exact replacement instruction")
        model.flushSavedConversations()
        #expect(model.storageError == nil)

        let restored = PersonTurnModel(schedulesExpiry: false, store: store)
        restored.selectConversation(id: original.conversationID)
        #expect(restored.turns.first { $0.id == later.id }?.answer == "A newer complete answer")
        #expect(restored.turns.first { $0.id == original.id }?.answer == "Before OLD after")
        #expect(restored.composer == "Keep my exact replacement instruction" && restored.draftRevision == target)
        #expect(!restored.isDraftRevisionCurrent && !restored.hasConsent)
        restored.hasConsent = true
        #expect(throws: PersonTurnError.staleRevision) { try restored.submit(connectedSessionIDs: ["old-agent"]) }
        #expect(restored.draftRevision == target && restored.composer == "Keep my exact replacement instruction")
    }

    @Test("stopping saving removes disk content while keeping live work and cancels an older debounce")
    func stopCannotBeResurrectedByQueuedSave() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model); model.composer = "Initial draft"
        try model.saveActiveConversation()
        model.composer = "Updated live draft"
        try model.stopSavingActiveConversation()
        try await Task.sleep(for: .milliseconds(400))
        model.flushSavedConversations()
        #expect(model.composer == "Updated live draft" && !model.isActiveConversationSaved)
        #expect(try store.load().conversations.isEmpty)
    }

    @Test("autosave records later answers and clear draft releases the persisted revision target")
    func ongoingAnswerAndDraftUpdates() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model)
        let request = try submit(model)
        try model.saveActiveConversation()
        let answer = try model.answer(sessionID: "old-agent", turnID: request.id, answer: "Original answer")
        // A test-harness wait, not the debounce bound: the debounce is sub-second, but the CI runner
        // runs suites concurrently and can delay it. Ten seconds is the failure budget.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while try store.load().conversations.first?.turns.first?.answer == nil {
            guard ContinuousClock.now < deadline else { Issue.record("debounced answer was not saved"); return }
            try await Task.sleep(for: .milliseconds(25))
        }
        try model.revise(turn: answer, startUTF16: 0, lengthUTF16: 8)
        model.composer = "A revision instruction"
        model.flushSavedConversations()
        #expect(try store.load().conversations.first?.draft?.revision != nil)
        model.clearDraft()
        model.flushSavedConversations()
        #expect(try store.load().conversations.first?.draft?.revision == nil)
        #expect(try store.load().conversations.first?.draft?.composer == "")
    }

    @Test("oversized active drafts fail visibly without replacing the last saved question and can recover")
    func oversizedDraftPreservesArchive() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model); model.composer = "Last bounded draft"
        try model.saveActiveConversation()
        let original = try Data(contentsOf: store.url)
        model.composer = String(repeating: "🦀", count: 1_025)
        model.flushSavedConversations()
        #expect(model.storageError != nil && model.composer.utf8.count == 4_100)
        #expect(try Data(contentsOf: store.url) == original)
        model.composer = "Shortened draft"
        model.flushSavedConversations()
        #expect(model.storageError == nil)
        #expect(try store.load().conversations.first?.draft?.composer == "Shortened draft")
    }

    @Test("corrupt existing archives disable writes and saving flags never claim a failed save")
    func corruptArchiveDisablesWriting() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let bytes = Data(#"{"schemaVersion":99,"document":{"keep":"original"}}"#.utf8)
        try bytes.write(to: store.url)
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model); model.composer = "A question"
        #expect(!model.canSaveActiveConversation && model.storageError != nil)
        #expect(throws: (any Error).self) { try model.saveActiveConversation() }
        model.flushSavedConversations()
        #expect(model.savedConversationIDs.isEmpty && !model.isActiveConversationSaved)
        #expect(try Data(contentsOf: store.url) == bytes)
    }

    @Test("saved request history cannot be silently pruned to admit another request")
    func savedTurnsAreProtectedFromEviction() throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = ConversationStore(url: root.appendingPathComponent("conversations.json"))
        let model = PersonTurnModel(schedulesExpiry: false, store: store)
        prepare(model)
        for index in 0..<PersonTurnModel.limit {
            let request = try submit(model, "Question \(index)")
            _ = try model.answer(sessionID: "old-agent", turnID: request.id, answer: "Answer \(index)")
            if index == 0 { try model.saveActiveConversation() }
        }
        model.flushSavedConversations()
        model.composer = "One more"; model.hasConsent = true
        #expect(throws: PersonTurnModelError.savedHistoryCapacity) { try model.submit(connectedSessionIDs: ["old-agent"]) }
        #expect(model.turns.count == 100 && model.turns.first?.question == "Question 0")
        try model.stopSavingActiveConversation()
        _ = try model.submit(connectedSessionIDs: ["old-agent"])
        #expect(model.turns.first?.question == "Question 1")
    }
}
