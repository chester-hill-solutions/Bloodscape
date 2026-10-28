import BaseKit
import EngineBridge
import Foundation
import Testing

@Suite("Conversation archives preserve opt-in evidence without live authority")
struct ConversationStoreTests {
    private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("crab-conversations-" + UUID().uuidString) }
    private func context(_ text: String = "Captured source", isPrivate: Bool = false) -> PersonTurnContext {
        .init(kind: .element, tabID: .mint(), documentVersion: 7, url: "https://captured.example/source",
              text: text, elementHandle: "eh_live_secret_handle", role: "passage", isPrivate: isPrivate)
    }
    private func record(_ id: String = "conversation", isPrivate: Bool = false) -> ConversationRecord {
        let source = context(isPrivate: isPrivate), date = Date(timeIntervalSince1970: 1_000)
        let turn = PersonTurn(conversationID: id, sessionID: "old-agent", question: "Explain",
            context: source, state: .answered, answer: "Before OLD after 🦀", createdAt: date, updatedAt: date,
            sourceQuotes: ["Captured source"])
        return .init(id: id, turns: [turn], draft: .init(composer: "Unsent question", context: source,
            sessionID: "old-agent", updatedAt: date))
    }

    @Test("round trip detaches every source binding while preserving text, answers and literal quotes")
    func roundTrip() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        let original = record()
        try store.save(.init(conversations: [original]))
        let loaded = try #require(store.load().conversations.first)
        #expect(loaded.turns[0].answer == original.turns[0].answer)
        #expect(loaded.turns[0].sourceQuotes == ["Captured source"])
        #expect(loaded.draft?.composer == "Unsent question")
        #expect(loaded.turns[0].context.documentVersion == ConversationSource.detachedDocumentVersion)
        #expect(loaded.draft?.context?.elementHandle == nil)
        #expect(!String(decoding: try Data(contentsOf: store.url), as: UTF8.self).contains("eh_live_secret_handle"))
    }

    @Test("one private context excludes the entire thread on both save and direct archive load")
    func privateThreadsAreNeverImportedOrExported() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        var mixed = record("private-thread")
        mixed.draft?.context = context("PRIVATE SENTINEL", isPrivate: true)
        let archive = ConversationArchive(conversations: [record("public-thread"), mixed])
        try store.save(archive)
        #expect(try store.load().conversations.map(\.id) == ["public-thread"])
        #expect(!String(decoding: try Data(contentsOf: store.url), as: UTF8.self).contains("PRIVATE SENTINEL"))
        try JSONEncoder().encode(StoreEnvelope(schemaVersion: 1, document: archive)).write(to: store.url, options: .atomic)
        #expect(try store.load().conversations.map(\.id) == ["public-thread"])
    }

    @Test("future and corrupt originals remain byte-for-byte intact after attempted writes")
    func protectedOriginals() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        for bytes in [Data("not a valid archive".utf8), Data(#"{"schemaVersion":999,"document":{"sentinel":"future"}}"#.utf8)] {
            try bytes.write(to: store.url)
            #expect(throws: (any Error).self) { try store.save(.init(conversations: [record()])) }
            #expect(try Data(contentsOf: store.url) == bytes)
        }
    }

    @Test("forged source quotes and oversized or duplicate records are rejected without replacing valid bytes")
    func invalidContentDoesNotReplaceGoodArchive() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        try store.save(.init(conversations: [record()]))
        let original = try Data(contentsOf: store.url)
        var forged = record(); forged.turns[0].sourceQuotes = ["invented evidence"]
        var large = record(); large.draft?.composer = String(repeating: "🦀", count: 1_025)
        for archive in [ConversationArchive(conversations: [forged]), .init(conversations: [large]),
                        .init(conversations: [record(), record()]),
                        .init(conversations: [.init(id: "empty", turns: [], draft: nil)])] {
            #expect(throws: (any Error).self) { try store.save(archive) }
            #expect(try Data(contentsOf: store.url) == original)
        }
    }

    @Test("revision drafts require a same-thread recipient, immutable exact answer and complete Unicode range")
    func revisionValidation() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        var valid = record()
        let base = valid.turns[0]
        valid.draft?.revision = .init(previousTurnID: base.id, startUTF16: 7, lengthUTF16: 3, quote: "OLD")
        valid.draft?.revisionSourceAnswer = base.answer
        try store.save(.init(conversations: [valid]))
        let loaded = try #require(store.load().conversations.first)
        #expect(loaded.draft?.revision == valid.draft?.revision)
        #expect(loaded.draft?.context == loaded.turns[0].context)
        var wrongSession = valid; wrongSession.draft?.sessionID = "other-agent"
        var wrongSource = valid; wrongSource.draft?.revisionSourceAnswer = "Modified base"
        var wrongRange = valid; wrongRange.draft?.revision?.quote = "NEW"
        var wrongContext = valid; wrongContext.draft?.context?.text = "Different captured source"
        var missingBase = valid; missingBase.turns.removeAll()
        for invalid in [wrongSession, wrongSource, wrongRange, wrongContext, missingBase] {
            #expect(throws: (any Error).self) { try store.save(.init(conversations: [invalid])) }
        }
    }

    @Test("restoring queued deliveries marks them disconnected without discarding their captured source")
    func waitingBecomesDisconnected() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        var record = record()
        record.turns[0].state = .received; record.turns[0].answer = nil; record.turns[0].sourceQuotes = []
        try store.save(.init(conversations: [record]))
        #expect(try store.load().conversations.first?.turns.first?.state == .disconnected)
    }

    @Test("encoded byte limit covers escaping even when every individual field is valid")
    func encodedLimit() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConversationStore(url: directory.appendingPathComponent("conversations.json"))
        try store.save(.init())
        let original = try Data(contentsOf: store.url)
        var source = context(String(repeating: "\0", count: 8_192))
        source.url = String(repeating: "\0", count: 8_192)
        let turns = (0..<100).map { index in
            PersonTurn(id: "turn-\(index)", conversationID: "large", sessionID: "agent",
                question: String(repeating: "\0", count: 4_096), context: source, state: .answered,
                answer: String(repeating: "\0", count: 16_384))
        }
        #expect(throws: ConversationArchiveError.tooLarge) {
            try store.save(.init(conversations: [.init(id: "large", turns: turns, draft: nil)]))
        }
        #expect(try Data(contentsOf: store.url) == original)
    }

    @Test("a filesystem write failure preserves existing neighboring data")
    func writeFailure() throws {
        let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blocker = directory.appendingPathComponent("not-a-directory")
        let sentinel = Data("keep this file".utf8); try sentinel.write(to: blocker)
        let store = ConversationStore(url: blocker.appendingPathComponent("conversations.json"))
        #expect(throws: (any Error).self) { try store.save(.init()) }
        #expect(try Data(contentsOf: blocker) == sentinel)
    }
}
