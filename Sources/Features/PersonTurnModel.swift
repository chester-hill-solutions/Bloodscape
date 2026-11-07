import BaseKit
import Foundation
import Observation

public enum PersonTurnModelError: Error, Equatable, CustomStringConvertible {
    case emptyQuestion, emptyAnswer, capacity, draftCapacity, unfinishedDraft, draftTooLarge, draftContextTooLarge
    case revisionRecipientLocked, retryNotReady
    case savedHistoryCapacity, savedDraftCapacity

    public var description: String {
        switch self {
        case .emptyQuestion: "Write a question before sending."
        case .emptyAnswer: "An answer must contain text."
        case .capacity: "There are too many unanswered requests. Cancel a request before sending another."
        case .draftCapacity: "There are too many unfinished conversation drafts. Send or clear a draft before starting another."
        case .unfinishedDraft: "This conversation already has an unfinished draft. Continue or clear it before starting another request."
        case .draftTooLarge: "Shorten the draft to 4,096 UTF-8 bytes before changing conversations."
        case .draftContextTooLarge: "The captured source exceeds the conversation limit. Clear the draft before choosing another source."
        case .revisionRecipientLocked: "This revision belongs to its original agent session. Start a new question to use another agent; the revision draft will stay in its conversation."
        case .retryNotReady: "Cancel a waiting request before preparing a retry. Use Follow up for an answered request."
        case .savedHistoryCapacity: "Saved conversation history has reached the request limit. Stop saving a conversation before adding more requests."
        case .savedDraftCapacity: "Saved conversations have reached the draft limit. Stop saving a conversation before starting another."
        }
    }
}

/// Live requests and opt-in saved history. No delivery event presents UI, grants control, or changes page focus.
@MainActor @Observable
public final class PersonTurnModel {
    public static let limit = 100
    public static let draftLimit = 100
    public static let timeout: TimeInterval = 300
    public var composer = "" {
        didSet {
            if !isRestoringDraft && oldValue != composer { draftUpdatedAt = clock(); scheduleSavedFlush() }
        }
    }
    public private(set) var draftContext: PersonTurnContext?
    public private(set) var draftRevision: PersonTurnRevision?
    public var draftSessionID: String? {
        get { recipientID }
        set {
            guard newValue != recipientID else { return }
            guard draftRevision == nil else {
                hasConsent = false
                errorMessage = PersonTurnModelError.revisionRecipientLocked.description
                return
            }
            var next = activeDraft
            next.sessionID = newValue
            next.revision = nil
            next.revisionSourceAnswer = nil
            next.updatedAt = clock()
            // Assigning the first recipient completes this draft. Changing an already addressed
            // conversation still preserves its original recipient and question in another thread.
            let id = recipientID == nil && displayedTurns.isEmpty ? draftConversationID : UUID().uuidString
            _ = activate(next, conversationID: id, present: false, requestFocus: false)
        }
    }
    public var hasConsent = false
    public private(set) var requiresConsent = false
    public var isPresented = false {
        didSet { if isPresented { acknowledgeAnswers() } }
    }
    public var errorMessage: String?
    public private(set) var turns: [PersonTurn] = []
    public private(set) var unreadAnswerIDs: Set<String> = []
    public private(set) var composerFocusRequest = 0
    public private(set) var savedConversationIDs: Set<String> = []
    public private(set) var storageError: String?

    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let schedulesExpiry: Bool
    @ObservationIgnored private var expiryTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var isRestoringDraft = false
    private var draftConversationID = UUID().uuidString
    private var recipientID: String?
    private var draftUpdatedAt: Date
    private var drafts: [String: ConversationDraft] = [:]
    private var conversationOrder: [String: UInt64] = [:]
    private var nextConversationOrder: UInt64 = 0
    private var consentRequiredByTurn: [String: Bool] = [:]
    private var draftRevisionSourceAnswer: String?
    @ObservationIgnored private let conversations: SharedConversations
    @ObservationIgnored private var savingDisabled = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var saveGeneration: UInt64 = 0

    public convenience init(now: @escaping @MainActor () -> Date = { Date() }, schedulesExpiry: Bool = true,
                store: ConversationStore? = nil) {
        self.init(now: now, schedulesExpiry: schedulesExpiry,
                  conversations: SharedConversations(store: store))
    }

    /// The multi-window form: one archive owner, many models.
    ///
    /// Every window restores the same saved conversations and contributes only its own records on
    /// save, so a chat saved in one window is never deleted by another window's whole-file write.
    public init(now: @escaping @MainActor () -> Date = { Date() }, schedulesExpiry: Bool = true,
                conversations: SharedConversations) {
        self.clock = now
        self.schedulesExpiry = schedulesExpiry
        self.draftUpdatedAt = now()
        self.conversations = conversations
        if let error = conversations.storageError {
            storageError = error
            savingDisabled = !conversations.canWrite
        }
        restoreSaved(conversations.archive)
    }

    @discardableResult
    public func prepare(context: PersonTurnContext, requiresConsent: Bool, sessionID: String?) -> Bool {
        prepare(context: context, requiresConsent: requiresConsent, sessionID: sessionID,
                conversationID: UUID().uuidString)
    }

    /// Prepares a blank question in a **named** conversation.
    ///
    /// A durable page session owns its thread, so asking about a page must not mint a new
    /// conversation each time the panel opens. The named conversation is the page's identity; the
    /// question, its context and every answer stay inside it.
    public func prepare(
        context: PersonTurnContext,
        requiresConsent: Bool,
        sessionID: String?,
        conversationID: String
    ) -> Bool {
        // Asking about a new selection or the page updates the *source*, not the sentence someone
        // already typed. Minting a new conversation used to provide that protection; a page-owned
        // thread does not mint, so the draft is carried across explicitly.
        let existing = draft(for: conversationID)
        let next = ConversationDraft(
            composer: existing?.composer ?? "",
            context: context,
            sessionID: sessionID,
            requiresConsent: requiresConsent,
            revision: nil,
            revisionSourceAnswer: nil,
            updatedAt: clock()
        )
        if case .success = activate(next, conversationID: conversationID) { return true }
        return false
    }

    /// Selects a page session's thread without presenting the panel.
    ///
    /// An existing unsent question is restored rather than overwritten — switching tabs is not a
    /// reason to throw away what someone typed on the other page. A thread with no draft starts
    /// from the page context the caller captured, or from no context when the tab is blank.
    public func selectPageConversation(
        id: String,
        context: PersonTurnContext?,
        sessionID: String?,
        requiresConsent: Bool
    ) {
        if let existing = draft(for: id), existing.isMeaningful {
            _ = activate(existing, conversationID: id, present: false, requestFocus: false)
            return
        }
        let next = ConversationDraft(composer: "", context: context, sessionID: sessionID,
                                     requiresConsent: requiresConsent, revision: nil,
                                     revisionSourceAnswer: nil, updatedAt: clock())
        _ = activate(next, conversationID: id, present: false, requestFocus: false)
    }

    /// Whether a conversation has any turn or draft worth showing. Used by the page bubble so an
    /// untouched page does not look like it has a conversation waiting.
    public func hasConversation(id: String) -> Bool {
        turns.contains { $0.conversationID == id }
            || (draft(for: id)?.isMeaningful == true)
    }

    public var activeConversationID: String { draftConversationID }
    public var isActiveConversationSaved: Bool { savedConversationIDs.contains(draftConversationID) }
    public var isDraftRevisionCurrent: Bool {
        guard let revision = draftRevision else { return true }
        guard let sessionID = recipientID, let context = draftContext,
              let (_, answer, _) = try? revisionBase(revision, sessionID: sessionID,
                conversationID: draftConversationID, context: context) else { return false }
        return answer.utf8.elementsEqual((draftRevisionSourceAnswer ?? "").utf8)
    }
    public var canSaveActiveConversation: Bool {
        conversations.canWrite && !savingDisabled && draft(for: draftConversationID) != nil
            && (draftContext != nil || !displayedTurns.isEmpty)
            && activeDraft.canBeSaved && !threadIsPrivate(draftConversationID)
    }

    public func saveActiveConversation() throws {
        do {
            guard canSaveActiveConversation else { throw ConversationArchiveError.invalid("saving is unavailable, the source is private, or the draft exceeds its limits") }
            try writeSaved(savedConversationIDs.union([draftConversationID]))
        } catch { recordStorageFailure(error); throw error }
    }

    public func stopSavingActiveConversation() throws {
        guard isActiveConversationSaved else { return }
        do { try writeSaved(savedConversationIDs.subtracting([draftConversationID])) }
        catch { recordStorageFailure(error); throw error }
    }

    /// Root calls this before termination. Pending debounce tasks never carry stale archive values.
    public func flushSavedConversations() {
        cancelSavedFlush()
        guard !savedConversationIDs.isEmpty, conversations.canWrite, !savingDisabled else { return }
        do { try writeSaved(savedConversationIDs) }
        catch { recordStorageFailure(error) }
    }

    /// Canonical request order for the selected thread, independent of background reply order.
    public var displayedTurns: [PersonTurn] { turns.filter { $0.conversationID == draftConversationID } }

    public var conversationSummaries: [PersonConversationSummary] {
        var saved = drafts
        if activeDraft.isMeaningful || saved[draftConversationID] != nil { saved[draftConversationID] = activeDraft }
        let identifiers = Set(saved.filter { $0.value.isMeaningful }.keys).union(turns.map(\.conversationID))
        return identifiers.map { id in
            let thread = turns.filter { $0.conversationID == id }
            let draft = saved[id]
            let context = draft?.context ?? thread.last?.context
            let question = draft.flatMap { $0.composer.isEmpty ? nil : $0.composer }
            let text = thread.first?.question ?? question ?? context?.text ?? "New conversation"
            let title = String(text.prefix(240).split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))
            let updated = max(draft?.updatedAt ?? .distantPast, thread.map(\.updatedAt).max() ?? .distantPast)
            return PersonConversationSummary(id: id, title: title.isEmpty ? "New conversation" : title,
                sourceURL: context?.url ?? "", isPrivate: context?.isPrivate == true || thread.contains { $0.context.isPrivate },
                pendingCount: thread.filter { Self.isWaiting($0.state) }.count,
                unreadCount: thread.filter { unreadAnswerIDs.contains($0.id) }.count,
                hasDraft: draft?.hasDraft == true, updatedAt: updated)
        }.sorted { left, right in
            if left.updatedAt != right.updatedAt { return left.updatedAt > right.updatedAt }
            let leftOrder = conversationOrder[left.id] ?? .max, rightOrder = conversationOrder[right.id] ?? .max
            return leftOrder == rightOrder ? left.id < right.id : leftOrder < rightOrder
        }
    }

    /// Explicit person selection restores a draft, source and recipient with fresh consent.
    /// An unknown ID leaves every part of the current draft, attention and focus unchanged.
    public func selectConversation(id: String) {
        guard let next = draft(for: id) else { return }
        _ = activate(next, conversationID: id)
    }

    /// Explicitly discards only the selected thread's unsent question and local revision target.
    public func clearDraft() {
        isRestoringDraft = true
        composer = ""
        draftRevision = nil
        draftRevisionSourceAnswer = nil
        hasConsent = false
        errorMessage = nil
        draftUpdatedAt = clock()
        isRestoringDraft = false
        drafts[draftConversationID] = activeDraft.savedPlaceholderIfNeeded
        composerFocusRequest &+= 1
        scheduleSavedFlush()
    }

    /// Explicitly starts a blank ordinary question, retaining a revision and its instruction in the
    /// previous thread. A replacement instruction is never copied into full-answer mode.
    public func startNewQuestion() {
        guard let context = draftContext else { errorMessage = PersonTurnError.missingContext.description; return }
        prepare(context: context, requiresConsent: true, sessionID: nil)
    }

    /// Restores only a canonical terminal request. Revisions must still resolve to the latest exact
    /// source answer; stale bases are refused before changing the person's current work.
    @discardableResult
    public func retry(turn: PersonTurn) throws -> Bool {
        guard let stored = turns.first(where: { $0.id == turn.id }) else { try refuse(PersonTurnError.unknownTurn) }
        guard [.cancelled, .disconnected, .expired].contains(stored.state) else { try refuse(PersonTurnModelError.retryNotReady) }
        var sourceAnswer: String?
        if let revision = stored.revision {
            do {
                sourceAnswer = try revisionBase(revision, sessionID: stored.sessionID,
                    conversationID: stored.conversationID, context: stored.context).1
            } catch { try refuse(error) }
        }
        if let existing = draft(for: stored.conversationID), !existing.composer.isEmpty {
            let sameRetry = existing.composer == stored.question && existing.context == stored.context
                && existing.sessionID == stored.sessionID && existing.revision == stored.revision
                && existing.revisionSourceAnswer == sourceAnswer
            if !sameRetry {
                try activate(existing, conversationID: stored.conversationID).get()
                errorMessage = PersonTurnModelError.unfinishedDraft.description
                return false
            }
        }
        let next = ConversationDraft(composer: stored.question, context: stored.context, sessionID: stored.sessionID,
            requiresConsent: true, revision: stored.revision, revisionSourceAnswer: sourceAnswer, updatedAt: clock())
        try activate(next, conversationID: stored.conversationID).get()
        return true
    }

    @discardableResult
    public func submit(connectedSessionIDs: Set<String>) throws -> PersonTurn {
        expire(now: clock())
        guard let sessionID = draftSessionID, connectedSessionIDs.contains(sessionID) else { try refuse(PersonTurnError.noSession) }
        guard let context = draftContext else { try refuse(PersonTurnError.missingContext) }
        let question = composer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { try refuse(PersonTurnModelError.emptyQuestion) }
        guard question.utf8.count <= 4_096, context.text.utf8.count <= 8_192,
              context.url.utf8.count <= 8_192, (context.elementHandle?.utf8.count ?? 0) <= 512,
              (context.role?.utf8.count ?? 0) <= 128 else { try refuse(PersonTurnError.tooLarge) }
        guard !requiresConsent || hasConsent else { try refuse(PersonTurnError.consentRequired) }
        if let revision = draftRevision {
            do {
                let (_, answer, _) = try revisionBase(revision, sessionID: sessionID,
                    conversationID: draftConversationID, context: context)
                guard answer.utf8.elementsEqual((draftRevisionSourceAnswer ?? "").utf8) else { throw PersonTurnError.staleRevision }
            } catch { try refuse(error) }
        }
        if turns.count >= Self.limit {
            var protected = Set(turns.filter { Self.isWaiting($0.state) }.compactMap { $0.revision?.previousTurnID })
            protected.formUnion(turns.filter { savedConversationIDs.contains($0.conversationID) }.map(\.id))
            protected.formUnion(drafts.values.compactMap { $0.revision?.previousTurnID })
            if let revision = draftRevision { protected.insert(revision.previousTurnID) }
            guard let index = turns.firstIndex(where: { !Self.isWaiting($0.state) && !protected.contains($0.id) }) else {
                try refuse(savedConversationIDs.isEmpty ? PersonTurnModelError.capacity : .savedHistoryCapacity)
            }
            let removed = turns.remove(at: index)
            expiryTasks.removeValue(forKey: removed.id)?.cancel()
            consentRequiredByTurn[removed.id] = nil
            unreadAnswerIDs.remove(removed.id)
        }
        let date = clock()
        let turn = PersonTurn(conversationID: draftConversationID, sessionID: sessionID, question: question,
                              context: context, createdAt: date, updatedAt: date, revision: draftRevision)
        turns.append(turn)
        consentRequiredByTurn[turn.id] = requiresConsent
        composer = ""
        hasConsent = false
        draftRevision = nil
        draftRevisionSourceAnswer = nil
        draftUpdatedAt = date
        drafts[draftConversationID] = activeDraft
        pruneConversationOrder()
        errorMessage = nil
        scheduleSavedFlush()
        if schedulesExpiry {
            expiryTasks[turn.id] = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(Self.timeout)) } catch { return }
                self?.finishWaiting(id: turn.id, state: .expired)
            }
        }
        return turn
    }

    public func receive(sessionID: String, includeAnswered: Bool, limit: Int) throws -> [PersonTurn] {
        try receive(sessionID: sessionID, conversationID: nil,
                    includeAnswered: includeAnswered, limit: limit)
    }

    /// The page-scoped read. `conversationID == nil` is the legacy session-wide read.
    ///
    /// The filter is applied **before** pending turns become received: marking another page's
    /// requests as delivered would silently swallow them from the page that owns them.
    public func receive(
        sessionID: String,
        conversationID: String?,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn] {
        expire(now: clock())
        guard (1...Self.limit).contains(limit) else { throw PersonTurnError.tooLarge }
        let owned = turns.indices.filter {
            turns[$0].sessionID == sessionID
                && (conversationID == nil || turns[$0].conversationID == conversationID)
        }
        let waiting = owned.filter { Self.isWaiting(turns[$0].state) }
        // Including history must never let an answered prefix hide newly queued requests.
        let indices = (includeAnswered ? waiting + owned.filter { !Self.isWaiting(turns[$0].state) } : waiting).prefix(limit)
        for index in indices where turns[index].state == .pending {
            turns[index].state = .received
            turns[index].updatedAt = clock()
        }
        scheduleSavedFlush()
        return indices.map { turns[$0] }
    }

    @discardableResult
    public func answer(sessionID: String, turnID: String, answer: String) throws -> PersonTurn {
        try self.answer(sessionID: sessionID, conversationID: nil, turnID: turnID,
                        answer: answer, sourceQuotes: [])
    }

    @discardableResult
    public func answer(sessionID: String, turnID: String, answer: String, sourceQuotes: [String]) throws -> PersonTurn {
        try self.answer(sessionID: sessionID, conversationID: nil, turnID: turnID,
                        answer: answer, sourceQuotes: sourceQuotes)
    }

    /// The page-scoped answer. `conversationID == nil` is the legacy session-wide answer; a named
    /// conversation refuses a turn that belongs to another page.
    @discardableResult
    public func answer(
        sessionID: String,
        conversationID: String?,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        expire(now: clock())
        guard let index = turns.firstIndex(where: { $0.id == turnID }) else { throw PersonTurnError.unknownTurn }
        guard turns[index].sessionID == sessionID else { throw PersonTurnError.foreignSession }
        if let conversationID, turns[index].conversationID != conversationID {
            throw PersonTurnError.wrongConversation
        }
        guard Self.isWaiting(turns[index].state) else { throw PersonTurnError.notWaiting }
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PersonTurnModelError.emptyAnswer }
        guard answer.utf8.count <= 16_384 else { throw PersonTurnError.tooLarge }
        guard sourceQuotes.count <= 5, sourceQuotes.allSatisfy({ $0.utf8.count <= 1_024 }),
              sourceQuotes.reduce(0, { $0 + $1.utf8.count }) <= 4_096 else { throw PersonTurnError.tooLarge }
        guard sourceQuotes.allSatisfy({ !$0.isEmpty && turns[index].context.text.range(of: $0, options: .literal) != nil }) else {
            throw PersonTurnError.invalidSourceQuote
        }
        var fullAnswer = answer
        if let revision = turns[index].revision {
            let (_, previousAnswer, range) = try revisionBase(revision, sessionID: sessionID,
                conversationID: turns[index].conversationID, context: turns[index].context)
            fullAnswer = previousAnswer.replacingCharacters(in: range, with: answer)
            guard fullAnswer.utf8.count <= 16_384 else { throw PersonTurnError.tooLarge }
        }
        turns[index].answer = fullAnswer
        turns[index].sourceQuotes = sourceQuotes
        turns[index].state = .answered
        turns[index].updatedAt = clock()
        expiryTasks.removeValue(forKey: turnID)?.cancel()
        if !isPresented || turns[index].conversationID != draftConversationID { unreadAnswerIDs.insert(turnID) }
        scheduleSavedFlush()
        return turns[index]
    }

    public func acknowledgeAnswers() {
        unreadAnswerIDs.subtract(turns.filter { $0.conversationID == draftConversationID }.map(\.id))
    }

    public func disconnect(sessionID: String) {
        for turn in turns where turn.sessionID == sessionID && Self.isWaiting(turn.state) {
            finishWaiting(id: turn.id, state: .disconnected)
        }
    }

    public func cancel(id: String) { finishWaiting(id: id, state: .cancelled) }

    public func followUp(turn: PersonTurn) {
        guard let stored = turns.first(where: { $0.id == turn.id }) else {
            errorMessage = PersonTurnError.unknownTurn.description
            return
        }
        if let existing = draft(for: stored.conversationID), !existing.composer.isEmpty {
            selectConversation(id: stored.conversationID)
            if activeConversationID == stored.conversationID { errorMessage = PersonTurnModelError.unfinishedDraft.description }
            return
        }
        let next = ConversationDraft(composer: "", context: stored.context, sessionID: stored.sessionID,
            requiresConsent: consentRequiredByTurn[stored.id] ?? true, revision: nil,
            revisionSourceAnswer: nil, updatedAt: clock())
        _ = activate(next, conversationID: stored.conversationID)
    }

    /// Binds a person-selected range to the exact latest stored answer; no search-and-replace.
    public func revise(turn: PersonTurn, startUTF16: Int, lengthUTF16: Int) throws {
        guard let stored = turns.first(where: { $0.id == turn.id }) else { try refuse(PersonTurnError.unknownTurn) }
        guard stored.sessionID == turn.sessionID else { try refuse(PersonTurnError.foreignSession) }
        guard stored == turn, stored.state == .answered, let answer = stored.answer,
              answer.utf8.elementsEqual((turn.answer ?? "").utf8) else { try refuse(PersonTurnError.staleRevision) }
        guard turns.last(where: { $0.conversationID == stored.conversationID && $0.state == .answered })?.id == stored.id else {
            try refuse(PersonTurnError.staleRevision)
        }
        let range: Range<String.Index>
        do { range = try Self.revisionRange(in: answer, startUTF16: startUTF16, lengthUTF16: lengthUTF16) }
        catch { try refuse(error) }
        let revision = PersonTurnRevision(previousTurnID: stored.id, startUTF16: startUTF16,
            lengthUTF16: lengthUTF16, quote: String(answer[range]))
        if let existing = draft(for: stored.conversationID), !existing.composer.isEmpty {
            guard existing.revision == revision,
                  existing.revisionSourceAnswer?.utf8.elementsEqual(answer.utf8) == true else {
                try refuse(PersonTurnModelError.unfinishedDraft)
            }
            try activate(existing, conversationID: stored.conversationID).get()
            return
        }
        let next = ConversationDraft(composer: "", context: stored.context, sessionID: stored.sessionID,
            requiresConsent: true, revision: revision, revisionSourceAnswer: answer, updatedAt: clock())
        try activate(next, conversationID: stored.conversationID).get()
    }

    private struct ConversationDraft {
        var composer: String
        var context: PersonTurnContext?
        var sessionID: String?
        var requiresConsent: Bool
        var revision: PersonTurnRevision?
        var revisionSourceAnswer: String?
        var updatedAt: Date

        var hasDraft: Bool { !composer.isEmpty || revision != nil }
        var isMeaningful: Bool { context != nil || hasDraft }
        var contextWithinBounds: Bool {
            guard let context else { return true }
            return context.text.utf8.count <= 8_192 && context.url.utf8.count <= 8_192
                && (context.elementHandle?.utf8.count ?? 0) <= 512 && (context.role?.utf8.count ?? 0) <= 128
        }
        var canBeSaved: Bool { composer.utf8.count <= 4_096 && contextWithinBounds }

        /// An invalid active input may remain editable for submit validation, but is never copied
        /// into retained draft storage. Leaving a nonempty invalid draft is refused by activate.
        var savedPlaceholderIfNeeded: Self {
            guard !canBeSaved else { return self }
            return Self(composer: "", context: nil, sessionID: sessionID, requiresConsent: requiresConsent,
                        revision: nil, revisionSourceAnswer: nil, updatedAt: updatedAt)
        }
    }

    private var activeDraft: ConversationDraft {
        ConversationDraft(composer: composer, context: draftContext, sessionID: recipientID,
                          requiresConsent: requiresConsent, revision: draftRevision,
                          revisionSourceAnswer: draftRevisionSourceAnswer, updatedAt: draftUpdatedAt)
    }

    private func draft(for id: String) -> ConversationDraft? {
        if id == draftConversationID && (activeDraft.isMeaningful || drafts[id] != nil) { return activeDraft }
        if let saved = drafts[id] { return saved }
        guard let last = turns.last(where: { $0.conversationID == id }) else { return nil }
        return ConversationDraft(composer: "", context: last.context, sessionID: last.sessionID,
            requiresConsent: consentRequiredByTurn[last.id] ?? true, revision: nil,
            revisionSourceAnswer: nil, updatedAt: last.updatedAt)
    }

    /// Plans storage before changing any visible draft field, including the recipient. No nonempty
    /// question or revision target is evicted; only empty records can make room for another thread.
    @discardableResult
    private func activate(_ next: ConversationDraft, conversationID: String,
                          present: Bool = true, requestFocus: Bool = true) -> Result<Void, PersonTurnModelError> {
        let current = activeDraft
        if conversationID != draftConversationID {
            guard current.composer.utf8.count <= 4_096 else {
                errorMessage = PersonTurnModelError.draftTooLarge.description
                return .failure(.draftTooLarge)
            }
            guard !current.hasDraft || current.contextWithinBounds else {
                errorMessage = PersonTurnModelError.draftContextTooLarge.description
                return .failure(.draftContextTooLarge)
            }
        }
        var retained = drafts
        if current.canBeSaved && (current.isMeaningful || retained[draftConversationID] != nil) {
            retained[draftConversationID] = current
        } else if !current.hasDraft {
            retained.removeValue(forKey: draftConversationID)
        }
        retained[conversationID] = next.savedPlaceholderIfNeeded
        while retained.count > Self.draftLimit {
            let removable = retained.filter { $0.key != conversationID && !$0.value.hasDraft && !savedConversationIDs.contains($0.key) }
                .min { left, right in
                    if left.value.updatedAt != right.value.updatedAt { return left.value.updatedAt < right.value.updatedAt }
                    return (conversationOrder[left.key] ?? 0) < (conversationOrder[right.key] ?? 0)
                }
            guard let removable else {
                let failure: PersonTurnModelError = savedConversationIDs.isEmpty ? .draftCapacity : .savedDraftCapacity
                errorMessage = failure.description
                return .failure(failure)
            }
            retained.removeValue(forKey: removable.key)
        }
        drafts = retained
        if conversationOrder[conversationID] == nil {
            conversationOrder[conversationID] = nextConversationOrder
            nextConversationOrder &+= 1
        }
        isRestoringDraft = true
        draftConversationID = conversationID
        composer = next.composer
        draftContext = next.context
        recipientID = next.sessionID
        requiresConsent = next.requiresConsent
        draftRevision = next.revision
        draftRevisionSourceAnswer = next.revisionSourceAnswer
        draftUpdatedAt = next.updatedAt
        hasConsent = false
        errorMessage = nil
        isRestoringDraft = false
        pruneConversationOrder()
        if present { isPresented = true }
        if requestFocus { composerFocusRequest &+= 1 }
        scheduleSavedFlush()
        return .success(())
    }

    private func pruneConversationOrder() {
        let retained = Set(drafts.keys).union(turns.map(\.conversationID)).union([draftConversationID])
        conversationOrder = conversationOrder.filter { retained.contains($0.key) }
    }

    private func revisionBase(_ revision: PersonTurnRevision, sessionID: String, conversationID: String,
                              context: PersonTurnContext) throws -> (PersonTurn, String, Range<String.Index>) {
        guard let previous = turns.first(where: { $0.id == revision.previousTurnID }) else { throw PersonTurnError.staleRevision }
        guard previous.sessionID == sessionID else { throw PersonTurnError.foreignSession }
        guard previous.conversationID == conversationID, previous.context == context,
              previous.state == .answered, let answer = previous.answer,
              turns.last(where: { $0.conversationID == conversationID && $0.state == .answered })?.id == previous.id else {
            throw PersonTurnError.staleRevision
        }
        let range = try Self.revisionRange(in: answer, startUTF16: revision.startUTF16, lengthUTF16: revision.lengthUTF16)
        guard String(answer[range]).utf8.elementsEqual(revision.quote.utf8) else { throw PersonTurnError.staleRevision }
        return (previous, answer, range)
    }

    private static func revisionRange(in answer: String, startUTF16: Int, lengthUTF16: Int) throws -> Range<String.Index> {
        guard let range = PersonTurnRevision.range(in: answer, startUTF16: startUTF16, lengthUTF16: lengthUTF16) else {
            throw PersonTurnError.invalidRevision
        }
        return range
    }

    public func expire(now: Date = Date()) {
        for turn in turns where Self.isWaiting(turn.state) && now.timeIntervalSince(turn.createdAt) >= Self.timeout {
            finishWaiting(id: turn.id, state: .expired, at: now)
        }
    }

    private func finishWaiting(id: String, state: PersonTurn.State, at date: Date? = nil) {
        guard let index = turns.firstIndex(where: { $0.id == id }), Self.isWaiting(turns[index].state) else { return }
        turns[index].state = state
        turns[index].updatedAt = date ?? clock()
        expiryTasks.removeValue(forKey: id)?.cancel()
        scheduleSavedFlush()
    }

    private func threadIsPrivate(_ id: String) -> Bool {
        let thread = turns.filter { $0.conversationID == id }
        let draft = id == draftConversationID ? activeDraft : drafts[id]
        if thread.contains(where: { $0.context.isPrivate }) || draft?.context?.isPrivate == true { return true }
        let parents = thread.compactMap { $0.revision?.previousTurnID } + [draft?.revision?.previousTurnID].compactMap { $0 }
        return turns.contains { parents.contains($0.id) && $0.context.isPrivate }
    }

    private func savedSnapshot(_ ids: Set<String>) throws -> ConversationArchive {
        var records: [ConversationRecord] = []
        for id in ids.sorted(by: { (conversationOrder[$0] ?? .max) < (conversationOrder[$1] ?? .max) }) where !threadIsPrivate(id) {
            let draft = draft(for: id)
            guard let draft, draft.canBeSaved else { throw ConversationArchiveError.invalid("shorten the draft or its captured source before saving") }
            records.append(.init(id: id, turns: turns.filter { $0.conversationID == id }, draft: .init(
                composer: draft.composer, context: draft.context, sessionID: draft.sessionID,
                revision: draft.revision, revisionSourceAnswer: draft.revisionSourceAnswer, updatedAt: draft.updatedAt)))
        }
        return try ConversationArchive(conversations: records).publicSnapshot()
    }

    private func writeSaved(_ ids: Set<String>) throws {
        cancelSavedFlush()
        guard conversations.canWrite, !savingDisabled else {
            throw ConversationArchiveError.invalid("archive writing is disabled")
        }
        let snapshot = try savedSnapshot(ids)
        let desired = Set(snapshot.conversations.map(\.id))
        // Only what this model was tracking and no longer wants is removed. A conversation another
        // window saved — which this model never loaded — is not mentioned here and therefore survives.
        try conversations.upsert(snapshot.conversations, removing: savedConversationIDs.subtracting(desired))
        savedConversationIDs = desired
        storageError = nil
    }

    private func cancelSavedFlush() {
        saveGeneration &+= 1
        saveTask?.cancel()
        saveTask = nil
    }

    private func scheduleSavedFlush() {
        guard !savedConversationIDs.isEmpty, conversations.canWrite, !savingDisabled else { return }
        cancelSavedFlush()
        let generation = saveGeneration
        saveTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard let self, self.saveGeneration == generation else { return }
            self.flushSavedConversations()
        }
    }

    private func recordStorageFailure(_ error: any Error) {
        storageError = String(describing: error)
        // Fixable draft/size limits leave autosave available after the person corrects the draft.
        // An unreadable/future archive or I/O failure disables writes until the next launch.
        if error is ConversationStoreError { savingDisabled = true; cancelSavedFlush() }
    }

    private func restoreSaved(_ archive: ConversationArchive) {
        for record in archive.conversations {
            turns += record.turns
            if let draft = record.draft {
                drafts[record.id] = ConversationDraft(composer: draft.composer, context: draft.context,
                    sessionID: draft.sessionID, requiresConsent: true, revision: draft.revision,
                    revisionSourceAnswer: draft.revisionSourceAnswer, updatedAt: draft.updatedAt)
            }
            for turn in record.turns { consentRequiredByTurn[turn.id] = true }
            conversationOrder[record.id] = nextConversationOrder
            nextConversationOrder &+= 1
            savedConversationIDs.insert(record.id)
        }
        // Intentionally leave the initial blank active conversation, panel, consent and focus alone.
    }

    private static func isWaiting(_ state: PersonTurn.State) -> Bool { state == .pending || state == .received }
    private func refuse(_ error: any Error) throws -> Never {
        errorMessage = String(describing: error)
        throw error
    }
}
