import Foundation

public enum ConversationArchiveError: Error, Equatable, CustomStringConvertible {
    case capacity, invalid(String), tooLarge
    public var description: String {
        switch self {
        case .capacity: "Saved conversations exceed the 100 conversation or 100 request limit. Stop saving another conversation first."
        case .invalid(let reason): "This conversation cannot be saved or restored: \(reason)"
        case .tooLarge: "Saved conversations exceed the 16 MiB archive limit. Stop saving another conversation first."
        }
    }
}

/// Saved context is historical evidence, never a binding to a live renderer document.
public enum ConversationSource {
    public static let detachedDocumentVersion = UInt64.max
    public static func detached(_ context: PersonTurnContext) -> PersonTurnContext {
        var result = context
        result.documentVersion = detachedDocumentVersion
        result.elementHandle = nil
        return result
    }
}

public struct ConversationDraftRecord: Codable, Sendable, Equatable {
    public var composer: String
    public var context: PersonTurnContext?
    public var sessionID: String?
    public var revision: PersonTurnRevision?
    public var revisionSourceAnswer: String?
    public var updatedAt: Date

    public init(composer: String, context: PersonTurnContext?, sessionID: String?, revision: PersonTurnRevision? = nil,
                revisionSourceAnswer: String? = nil, updatedAt: Date) {
        self.composer = composer; self.context = context; self.sessionID = sessionID
        self.revision = revision; self.revisionSourceAnswer = revisionSourceAnswer; self.updatedAt = updatedAt
    }
}

public struct ConversationRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var turns: [PersonTurn]
    public var draft: ConversationDraftRecord?
    /// The durable page session this chat belongs to. Optional so every archive written before
    /// page sessions existed still decodes; a legacy record simply has no page binding.
    public var pageSessionID: PageSessionID?
    public var tabID: SidebarItemID?
    /// Explicitly shared page snapshots. Empty is the default and means "this page only".
    public var sharedContexts: [SharedPageContext]

    public init(
        id: String,
        turns: [PersonTurn],
        draft: ConversationDraftRecord?,
        pageSessionID: PageSessionID? = nil,
        tabID: SidebarItemID? = nil,
        sharedContexts: [SharedPageContext] = []
    ) {
        self.id = id; self.turns = turns; self.draft = draft
        self.pageSessionID = pageSessionID
        self.tabID = tabID
        self.sharedContexts = sharedContexts
    }

    private enum CodingKeys: String, CodingKey {
        case id, turns, draft, pageSessionID, tabID, sharedContexts
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        turns = try values.decode([PersonTurn].self, forKey: .turns)
        draft = try values.decodeIfPresent(ConversationDraftRecord.self, forKey: .draft)
        pageSessionID = try values.decodeIfPresent(PageSessionID.self, forKey: .pageSessionID)
        tabID = try values.decodeIfPresent(SidebarItemID.self, forKey: .tabID)
        sharedContexts = try values.decodeIfPresent([SharedPageContext].self, forKey: .sharedContexts) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(turns, forKey: .turns)
        try values.encodeIfPresent(draft, forKey: .draft)
        try values.encodeIfPresent(pageSessionID, forKey: .pageSessionID)
        try values.encodeIfPresent(tabID, forKey: .tabID)
        try values.encode(sharedContexts, forKey: .sharedContexts)
    }

    public var isPrivate: Bool {
        turns.contains { $0.context.isPrivate }
            || draft?.context?.isPrivate == true
            || sharedContexts.contains { $0.isPrivate }
    }
}

/// The independent, opt-in conversation document. Consent, delivery authority and UI state are absent.
public struct ConversationArchive: Codable, Sendable, Equatable {
    public static let maximumRecords = 100
    public static let maximumTurns = 100
    public static let maximumEncodedBytes = 16 * 1024 * 1024
    public var conversations: [ConversationRecord]
    public init(conversations: [ConversationRecord] = []) { self.conversations = conversations }

    public func publicSnapshot(restoring: Bool = false) throws -> Self {
        let records = conversations.filter { !$0.isPrivate }.map { record in
            var record = record
            record.sharedContexts = record.sharedContexts.filter { !$0.isPrivate }
            record.turns = record.turns.map { turn in
                var turn = turn
                turn.context = ConversationSource.detached(turn.context)
                if restoring && [.pending, .received].contains(turn.state) { turn.state = .disconnected }
                return turn
            }
            if var draft = record.draft {
                draft.context = draft.context.map(ConversationSource.detached)
                record.draft = draft
            }
            return record
        }
        let result = Self(conversations: records)
        try result.validate()
        return result
    }

    public func validate() throws {
        guard conversations.count <= Self.maximumRecords,
              conversations.reduce(0, { $0 + $1.turns.count }) <= Self.maximumTurns else { throw ConversationArchiveError.capacity }
        guard Set(conversations.map(\.id)).count == conversations.count else { throw ConversationArchiveError.invalid("duplicate conversation IDs") }
        let allTurns = conversations.flatMap(\.turns)
        guard Set(allTurns.map(\.id)).count == allTurns.count else { throw ConversationArchiveError.invalid("duplicate request IDs") }
        for record in conversations {
            guard Self.identifier(record.id), !record.isPrivate else { throw ConversationArchiveError.invalid("invalid or private conversation") }
            guard record.pageSessionID.map({ $0.rawValue.utf8.count <= 512 }) ?? true,
                  record.tabID.map({ $0.rawValue.utf8.count <= 512 }) ?? true,
                  record.sharedContexts.count <= 20,
                  record.sharedContexts.allSatisfy({
                      !$0.isPrivate && $0.text.utf8.count <= 8_192 && $0.url.utf8.count <= 8_192
                  }) else { throw ConversationArchiveError.invalid("invalid page-session metadata") }
            guard !record.turns.isEmpty || record.draft?.context != nil else { throw ConversationArchiveError.invalid("conversation has no captured source") }
            let byID = Dictionary(uniqueKeysWithValues: record.turns.map { ($0.id, $0) })
            for turn in record.turns {
                guard turn.conversationID == record.id, Self.identifier(turn.id), Self.identifier(turn.sessionID),
                      !turn.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      turn.question.utf8.count <= 4_096, (turn.answer?.utf8.count ?? 0) <= 16_384,
                      turn.createdAt.timeIntervalSince1970.isFinite, turn.updatedAt.timeIntervalSince1970.isFinite,
                      turn.state != .answered || !(turn.answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw ConversationArchiveError.invalid("invalid request or answer") }
                guard turn.state == .answered || (turn.answer == nil && turn.sourceQuotes.isEmpty) else {
                    throw ConversationArchiveError.invalid("an unanswered request contains a reply")
                }
                try Self.validateContext(turn.context)
                guard turn.sourceQuotes.count <= 5, turn.sourceQuotes.reduce(0, { $0 + $1.utf8.count }) <= 4_096,
                      turn.sourceQuotes.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1_024 && turn.context.text.range(of: $0, options: .literal) != nil })
                else { throw ConversationArchiveError.invalid("source quotes do not match the captured excerpt") }
                if let revision = turn.revision {
                    _ = try Self.revisionParent(revision, in: record, byID: byID, sessionID: turn.sessionID, context: turn.context)
                    guard let parentIndex = record.turns.firstIndex(where: { $0.id == revision.previousTurnID }),
                          let childIndex = record.turns.firstIndex(where: { $0.id == turn.id }), parentIndex < childIndex
                    else { throw ConversationArchiveError.invalid("revision history is not chronological") }
                }
            }
            if let draft = record.draft {
                guard draft.composer.utf8.count <= 4_096, draft.updatedAt.timeIntervalSince1970.isFinite,
                      draft.sessionID.map(Self.identifier) ?? true else { throw ConversationArchiveError.invalid("draft exceeds its limits") }
                if let context = draft.context { try Self.validateContext(context) }
                if let revision = draft.revision {
                    guard let session = draft.sessionID, let context = draft.context else { throw ConversationArchiveError.invalid("revision draft lacks its source or recipient") }
                    let parent = try Self.revisionParent(revision, in: record, byID: byID, sessionID: session, context: context)
                    // A later reply can make an unsent target stale without invalidating its saved
                    // history. Runtime submission still requires the latest answer; archiving keeps
                    // the exact old target so newer replies and the person's instruction survive.
                    guard (draft.revisionSourceAnswer ?? "").utf8.elementsEqual((parent.answer ?? "").utf8)
                    else { throw ConversationArchiveError.invalid("revision draft no longer matches its captured answer") }
                } else if draft.revisionSourceAnswer != nil { throw ConversationArchiveError.invalid("revision source has no target") }
            }
        }
    }

    private static func identifier(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 512 }
    private static func validateContext(_ context: PersonTurnContext) throws {
        guard !context.isPrivate, context.text.utf8.count <= 8_192, context.url.utf8.count <= 8_192,
              (context.role?.utf8.count ?? 0) <= 128, context.tabID.rawValue.utf8.count <= 512,
              context.elementHandle == nil, context.documentVersion == ConversationSource.detachedDocumentVersion
        else { throw ConversationArchiveError.invalid("invalid captured source") }
    }
    private static func revisionParent(_ revision: PersonTurnRevision, in record: ConversationRecord,
                                       byID: [String: PersonTurn], sessionID: String, context: PersonTurnContext) throws -> PersonTurn {
        guard let parent = byID[revision.previousTurnID], parent.conversationID == record.id,
              parent.sessionID == sessionID, parent.context == context, parent.state == .answered,
              let answer = parent.answer,
              let range = PersonTurnRevision.range(in: answer, startUTF16: revision.startUTF16, lengthUTF16: revision.lengthUTF16),
              String(answer[range]).utf8.elementsEqual(revision.quote.utf8)
        else { throw ConversationArchiveError.invalid("revision source, recipient or selected passage is invalid") }
        return parent
    }
}
