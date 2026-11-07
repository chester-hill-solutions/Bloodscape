import AppKit
import BaseKit
import EngineBridge
import Foundation

extension BrowserController {
    public var canAskAgent: Bool { !agentActivity.sessions.isEmpty }

    /// These entry points are person actions. Agent replies only update the session model.
    /// Whether the agent surface is on screen.
    ///
    /// One concept, not three. `personTurns.isPresented`, `isWorkInboxPresented` and the deleted
    /// bottom-bar flag all used to gate the same panel, so two commands could disagree about whether
    /// it was open. Conversation and Review are *sections* of one surface; this is whether the surface
    /// exists. **Only a person action sets it** — no agent event does.
    public var isAgentWorkPresented: Bool {
        personTurns.isPresented || isWorkInboxPresented
    }

    public func openAgentWorkPanel() {
        agentActivityFocusSessionID = nil
        isWorkInboxPresented = false
        if personTurns.draftSessionID == nil && !personTurns.isActiveConversationSaved {
            personTurns.draftSessionID = agentActivity.sessions.first?.id
        }
        personTurns.acknowledgeAnswers()
        personTurns.isPresented = true
    }

    /// Opens the work panel already filtered to one connected agent's activity.
    ///
    /// The sidebar's agent rows call this. It is one function rather than the view setting three
    /// separate flags, so "click an agent" cannot leave the panel open on a different filter.
    public func openAgentActivity(for sessionID: String) {
        openAgentWorkPanel()
        personTurns.draftSessionID = sessionID
        agentActivityFocusSessionID = sessionID
    }

    /// Only the person's review entry selects/reveals a result. Incoming work never calls this.
    public func openWorkReview() {
        agentActivityFocusSessionID = nil
        workReviewRequest &+= 1
        isWorkInboxPresented = true
        personTurns.isPresented = true
    }

    public func closeAgentWorkPanel() {
        personContextRequestGeneration &+= 1
        agentActivityFocusSessionID = nil
        personTurns.isPresented = false
        isWorkInboxPresented = false
    }

    /// The tab a session most recently acted on, for the sidebar's "show latest tab" control.
    ///
    /// The activity log is the only place that knows this: entries carry the target ids, and the
    /// app deliberately never stores a title or URL for them. `nil` means the session has not acted
    /// on a tab yet, which is why the control is disabled rather than guessing at its first tab.
    public func latestAgentActivityItemID(sessionID: String) -> SidebarItemID? {
        agentActivity.log.last { entry in
            entry.sessionID == sessionID && !entry.targetItemIDs.isEmpty
        }?.targetItemIDs.first
    }

    public func openCooperationControls() { isCooperationPresented = true }

    /// Setup continues selected work, assigning an unaddressed draft from the person's explicit choice.
    public var hasAgentSetupConversation: Bool {
        personTurns.draftContext != nil || !personTurns.composer.isEmpty ||
            personTurns.draftRevision != nil || !personTurns.displayedTurns.isEmpty
    }

    /// A person action only: preview a real excerpt, or reopen the existing conversation unchanged.
    /// Connection events never call this path, and preparing a question neither sends nor shares it.
    public func continueAgentSetup(sessionID: String, starterQuestion: AgentStarterQuestion = .custom) async {
        guard isCooperationPresented, !Task.isCancelled else { return }
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else {
            cooperationMessage = "Choose a connected agent before preparing a question."
            return
        }
        if hasAgentSetupConversation {
            personContextRequestGeneration &+= 1
            if personTurns.draftSessionID == nil && personTurns.draftRevision == nil && personTurns.displayedTurns.isEmpty {
                personTurns.draftSessionID = sessionID
            }
            isCooperationPresented = false
            // openAgentWorkPanel can choose a default recipient; an existing draft keeps its own.
            personTurns.acknowledgeAnswers()
            personTurns.isPresented = true
            return
        }
        guard let item = activeItem, let tab = activeTab else {
            cooperationMessage = "Open a page, then prepare your first question."
            return
        }
        let intent = beginPersonContextRequest()
        let identity = tab.pageContextIdentity
        let report = await tab.requestPageText(maxBytes: 8_192, timeout: .seconds(2))
        guard !Task.isCancelled, isCooperationPresented, personContextRequestIsCurrent(intent) else { return }
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else {
            cooperationMessage = "That agent disconnected. Choose a live connection and try again."
            return
        }
        guard self.tab(for: item.id) === tab, tab.pageContextIdentity == identity,
              let report, !report.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            cooperationMessage = "The page changed or did not answer. Select an excerpt on the page and choose Ask agent."
            return
        }
        guard preparePersonTurn(itemID: item.id, tab: tab, kind: .page, text: report.text,
                               recipientID: sessionID, requireConsent: true) else {
            cooperationMessage = personTurns.errorMessage ?? "The question could not be prepared. Continue or clear an existing draft first."
            return
        }
        personTurns.composer = starterQuestion.text
        isCooperationPresented = false
    }

    public func askAboutSelection() {
        personContextRequestGeneration &+= 1
        guard let selection, let tab = tab(for: selection.itemID) else {
            openAgentWorkPanel()
            personTurns.errorMessage = "Select text on the page, then choose Ask agent."
            return
        }
        preparePersonTurn(itemID: selection.itemID, tab: tab, kind: .selection, text: selection.text)
        clearSelection()
    }

    /// A keyboard command can explicitly request page context when no excerpt is selected.
    public func askAboutCurrentPage() async {
        let intent = beginPersonContextRequest()
        guard let item = activeItem, let tab = activeTab else { openAgentWorkPanel(); return }
        let identity = tab.pageContextIdentity
        let report = await tab.requestPageText(maxBytes: 8_192, timeout: .seconds(2))
        guard personContextRequestIsCurrent(intent) else { return }
        guard self.tab(for: item.id) === tab, tab.pageContextIdentity == identity,
              let report, !report.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            openAgentWorkPanel()
            personTurns.errorMessage = "The page changed or did not answer. Select an excerpt and try again."
            return
        }
        preparePersonTurn(itemID: item.id, tab: tab, kind: .page, text: report.text)
    }

    @discardableResult
    func preparePersonTurn(itemID: SidebarItemID, tab: any EngineTab,
                           kind: PersonTurnContext.Kind, text: String,
                           handle: String? = nil, role: String? = nil,
                           recipientID: String? = nil, requireConsent: Bool = false) -> Bool {
        guard let space = workspace.spaceContaining(item: itemID),
              let url = live(itemID).url ?? item(itemID)?.url else { return false }
        let profile = workspace.profile(space.profileID)
        let context = PersonTurnContext(kind: kind, tabID: itemID,
            documentVersion: tab.documentVersion, url: url.absoluteString,
            text: Self.personContextExcerpt(text), elementHandle: handle, role: role,
            isPrivate: profile?.isIncognito == true && profile?.isAgentProfile != true)
        // The page session owns the conversation: asking about a page appends to that page's
        // thread rather than minting a new one the panel would then have to find again.
        let conversationID = ensurePageSession(for: itemID)?.conversationID ?? UUID().uuidString
        return personTurns.prepare(context: context, requiresConsent: requireConsent || profile?.isAgentProfile != true,
                            sessionID: recipientID ?? personTurns.draftSessionID ?? agentActivity.sessions.first?.id,
                            conversationID: conversationID)
    }

    private static func personContextExcerpt(_ text: String) -> String {
        var bytes = Array(text.utf8.prefix(8_192))
        while !bytes.isEmpty {
            if let excerpt = String(bytes: bytes, encoding: .utf8) { return excerpt }
            bytes.removeLast()
        }
        return ""
    }

    public func sendPersonTurn() {
        do {
            let turn = try personTurns.submit(connectedSessionIDs: Set(agentActivity.sessions.map(\.id)))
            (agentSurface as? any AgentPersonTurnSending)?.personTurnQueued(turn)
        } catch { personTurns.errorMessage = String(describing: error) }
    }

    // MARK: Page sessions

    /// The durable chat for a tab, created on first use.
    ///
    /// A page session is not a transport session: it owns the conversation, while `as_…` is only a
    /// connection that may serve it. Private pages get an in-memory session; the store drops it.
    @discardableResult
    public func ensurePageSession(for itemID: SidebarItemID) -> PageSession? {
        guard let item = item(itemID), case .tab = item.content,
              let space = workspace.spaceContaining(item: itemID),
              let profile = workspace.profile(space.profileID) else { return nil }
        let isPrivate = profile.isIncognito && !profile.isAgentProfile
        if var existing = pageSessionRouter.session(forTab: itemID) {
            let changed = existing.profileID != profile.id || existing.isPrivate != isPrivate
            existing.profileID = profile.id
            existing.isPrivate = isPrivate
            existing.lastActiveAt = Date()
            pageSessionRouter.upsert(existing)
            if changed { persistPageSessions() }
            return existing
        }
        let session = PageSession(
            tabID: itemID,
            profileID: profile.id,
            conversationID: UUID().uuidString,
            isPrivate: isPrivate
        )
        pageSessionRouter.upsert(session)
        persistPageSessions()
        return session
    }

    /// Makes a tab's page session the active conversation, without opening the panel.
    ///
    /// This is what makes the existing Agent work panel per-page: the panel renders
    /// `personTurns.displayedTurns`, and that is filtered by the active conversation ID.
    public func activatePageSession(for itemID: SidebarItemID?) {
        guard let itemID, let session = ensurePageSession(for: itemID) else { return }
        let profile = workspace.spaceContaining(item: itemID).flatMap { workspace.profile($0.profileID) }
        personTurns.selectPageConversation(
            id: session.conversationID,
            context: pageTurnContext(for: itemID),
            sessionID: personTurns.draftSessionID ?? agentActivity.sessions.first?.id,
            requiresConsent: profile?.isAgentProfile != true
        )
    }

    /// Unread answers in one tab's thread. Zero for a tab that has no page session yet.
    public func pageSessionUnreadCount(for itemID: SidebarItemID) -> Int {
        guard let session = pageSessionRouter.session(forTab: itemID) else { return 0 }
        return personTurns.conversationSummaries.first { $0.id == session.conversationID }?.unreadCount ?? 0
    }

    /// The tab whose thread is active, if the active conversation belongs to a page session.
    public var activePageSessionTabID: SidebarItemID? {
        pageSessionRouter.session(forConversation: personTurns.activeConversationID)?.tabID
    }

    /// Opens the Agent work panel on one tab's thread. The bubble calls this.
    public func openPageChat(for itemID: SidebarItemID) {
        select(item: itemID)
        activatePageSession(for: itemID)
        openAgentWorkPanel()
    }

    private func pageTurnContext(for itemID: SidebarItemID) -> PersonTurnContext? {
        guard let item = item(itemID), case .tab = item.content else { return nil }
        let space = workspace.spaceContaining(item: itemID)
        let profile = space.flatMap { workspace.profile($0.profileID) }
        let url = live(itemID).url ?? item.url
        return PersonTurnContext(
            kind: .page,
            tabID: itemID,
            documentVersion: tab(for: itemID)?.documentVersion ?? 0,
            url: url?.absoluteString ?? "",
            text: "",
            isPrivate: profile?.isIncognito == true && profile?.isAgentProfile != true
        )
    }

    func persistPageSessions() {
        guard let pageSessionStore else { return }
        // The archive is bounded; the in-memory router is where chats accumulate. Evict before the
        // write so the cap is a bound on what is stored rather than a permanent save failure — and
        // keep the chat the person is looking at, because eviction must never move their view.
        let dropped = pageSessionRouter.trimToMaximum(
            PageSessionArchive.maximumSessions, keeping: activePageSessionID
        )
        if !dropped.isEmpty {
            AppLog.workspace.notice("evicted \(dropped.count) page session(s) to stay within the archive bound")
        }
        do {
            try pageSessionStore.save(PageSessionArchive(sessions: pageSessionRouter.sessions))
            pageSessionError = nil
        } catch {
            pageSessionError = String(describing: error)
        }
    }

    public func personContextIsCurrent(_ context: PersonTurnContext) -> Bool {
        guard context.documentVersion != ConversationSource.detachedDocumentVersion else { return false }
        guard let tab = tab(for: context.tabID) else { return false }
        return tab.documentVersion == context.documentVersion &&
            (live(context.tabID).url ?? item(context.tabID)?.url)?.absoluteString == context.url
    }

    public func retryPersonTurn(_ turn: PersonTurn) {
        guard let stored = personTurns.turns.first(where: { $0.id == turn.id }) else { return }
        do {
            guard try personTurns.retry(turn: stored) else { return }
            if !agentActivity.sessions.contains(where: { $0.id == stored.sessionID }) {
                if stored.revision == nil { personTurns.draftSessionID = nil }
                else { personTurns.errorMessage = PersonTurnModelError.revisionRecipientLocked.description }
            }
        } catch {
            personTurns.errorMessage = String(describing: error)
        }
    }

    public func showPersonTurnSource(_ turn: PersonTurn, quote: String) {
        guard let stored = personTurns.turns.first(where: { $0.id == turn.id }),
              stored.sourceQuotes.contains(quote) else { return }
        guard personContextIsCurrent(stored.context), let tab = tab(for: stored.context.tabID) else {
            personTurns.errorMessage = "The source page changed. The quote still matches the captured excerpt shown with this reply."
            return
        }
        showWorkTab(stored.context.tabID)
        tab.find(quote, forward: true, matchCase: true)
    }

    /// Copy only the stored reply and its accepted evidence; callers cannot substitute a snapshot.
    public func personAnswerText(_ turn: PersonTurn) -> String? {
        guard let stored = personTurns.turns.first(where: { $0.id == turn.id }),
              stored.state == .answered, let answer = stored.answer else { return nil }
        guard !stored.sourceQuotes.isEmpty else { return answer }
        let quotes = stored.sourceQuotes.map { "“" + $0 + "”" }.joined(separator: "\n\n")
        return answer + "\n\nCaptured source — matched in sent excerpt\n" + quotes + "\n\n" + stored.context.url
    }

    public func copyPersonAnswer(_ turn: PersonTurn) {
        guard let text = personAnswerText(turn) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    public func engineTab(_ tab: any EngineTab, shouldOfferAskAgent request: EngineContextMenuRequest) -> Bool {
        canAskAgent && panes.contains { self.tab(for: $0.itemID)?.id == tab.id }
    }

    public func engineTab(_ tab: any EngineTab, didRequestAskAgent request: EngineContextMenuRequest) {
        guard engineTab(tab, shouldOfferAskAgent: request),
              let itemID = panes.first(where: { self.tab(for: $0.itemID)?.id == tab.id })?.itemID else { return }
        let intent = beginPersonContextRequest()
        if !request.selectionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            preparePersonTurn(itemID: itemID, tab: tab, kind: .selection, text: request.selectionText)
            clearSelection()
            return
        }
        let identity = tab.pageContextIdentity
        Task { @MainActor [weak self] in
            let report = await tab.requestElementAtPoint(request.viewportPoint, timeout: .seconds(2))
            guard let self else { return }
            guard self.personContextRequestIsCurrent(intent) else { return }
            guard self.tab(for: itemID) === tab, tab.pageContextIdentity == identity,
                  let element = report?.element,
                  !element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.openAgentWorkPanel()
                self.personTurns.errorMessage = "That part of the page changed or has no readable text. Select an excerpt and try again."
                return
            }
            self.preparePersonTurn(itemID: itemID, tab: tab, kind: .element, text: element.text,
                                   handle: element.handle, role: element.role)
        }
    }

    private struct PersonContextIntent {
        var generation: UInt64
        var nativeFocus: PersonNativeFocusSnapshot
        var editorGeneration: UInt64
        var omniboxFocusRequest: Int
        var findFocusRequest: Int
        var omniboxText: String
        var findQuery: String
        var focusRequest: Int
        var composer: String
        var itemID: SidebarItemID?
        var conversationID: String
    }

    private func beginPersonContextRequest() -> PersonContextIntent {
        personContextRequestGeneration &+= 1
        return PersonContextIntent(generation: personContextRequestGeneration,
            nativeFocus: .capture(in: activeTab?.view.window ?? NSApp?.keyWindow),
            editorGeneration: personEditorIntentGeneration, omniboxFocusRequest: omniboxFocusRequest,
            findFocusRequest: findFocusRequest, omniboxText: omniboxText, findQuery: findQuery,
            focusRequest: personTurns.composerFocusRequest, composer: personTurns.composer, itemID: activeItem?.id,
            conversationID: personTurns.activeConversationID)
    }

    private func personContextRequestIsCurrent(_ intent: PersonContextIntent) -> Bool {
        personContextRequestGeneration == intent.generation &&
            intent.nativeFocus.isCurrent(in: activeTab?.view.window ?? NSApp?.keyWindow) &&
            personEditorIntentGeneration == intent.editorGeneration &&
            omniboxFocusRequest == intent.omniboxFocusRequest && findFocusRequest == intent.findFocusRequest &&
            omniboxText == intent.omniboxText && findQuery == intent.findQuery &&
            personTurns.composerFocusRequest == intent.focusRequest && personTurns.composer == intent.composer &&
            activeItem?.id == intent.itemID && personTurns.activeConversationID == intent.conversationID
    }
}

extension BrowserController: AgentPersonTurnHandling {
    public func agentGetPersonTurns(sessionID: String, includeAnswered: Bool, limit: Int) throws -> [PersonTurn] {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else { throw PersonTurnError.noSession }
        let result = try personTurns.receive(sessionID: sessionID, includeAnswered: includeAnswered, limit: limit)
        agentReadiness.didPoll(sessionID: sessionID)
        return result
    }

    public func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String) throws -> PersonTurn {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else { throw PersonTurnError.noSession }
        let result = try personTurns.answer(sessionID: sessionID, turnID: turnID, answer: answer)
        agentReadiness.didAnswer(sessionID: sessionID)
        return result
    }

    public func agentAnswerPersonTurn(sessionID: String, turnID: String, answer: String, sourceQuotes: [String]) throws -> PersonTurn {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else { throw PersonTurnError.noSession }
        let result = try personTurns.answer(sessionID: sessionID, turnID: turnID, answer: answer, sourceQuotes: sourceQuotes)
        agentReadiness.didAnswer(sessionID: sessionID)
        return result
    }

    // MARK: Page-scoped person turns (WS-H H3)

    /// Reads only the thread of the page session this transport serves.
    public func agentGetPersonTurns(
        sessionID: String,
        pageSessionID: PageSessionID,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn] {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else { throw PersonTurnError.noSession }
        guard let page = pageSessionRouter.sessions.first(where: { $0.id == pageSessionID }) else {
            throw PersonTurnError.noPageSession
        }
        guard pageSessionRouter.canRead(pageSessionID, transportID: sessionID) else {
            throw PersonTurnError.foreignSession
        }
        let result = try personTurns.receive(
            sessionID: sessionID,
            conversationID: page.conversationID,
            includeAnswered: includeAnswered,
            limit: limit
        )
        agentReadiness.didPoll(sessionID: sessionID)
        return result
    }

    /// Answers a turn only when it belongs to the page this transport serves.
    public func agentAnswerPersonTurn(
        sessionID: String,
        pageSessionID: PageSessionID,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else { throw PersonTurnError.noSession }
        guard let page = pageSessionRouter.sessions.first(where: { $0.id == pageSessionID }) else {
            throw PersonTurnError.noPageSession
        }
        guard pageSessionRouter.canRead(pageSessionID, transportID: sessionID) else {
            throw PersonTurnError.foreignSession
        }
        let result = try personTurns.answer(
            sessionID: sessionID,
            conversationID: page.conversationID,
            turnID: turnID,
            answer: answer,
            sourceQuotes: sourceQuotes
        )
        agentReadiness.didAnswer(sessionID: sessionID)
        return result
    }
}
