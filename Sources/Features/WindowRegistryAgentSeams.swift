import BaseKit
import EngineBridge
import Foundation

/// E1: the agent surface's seams resolve **by item → window → controller**.
///
/// Before this file, `CrabMain` handed the surface the *first* controller. The workspace is shared, so
/// `list_windows` and `list_tabs` reported every window while every read and action still landed on
/// window 1 — a tab owned by the second window answered `noBrowser`/`foreignItem` even though the
/// agent could see it. The registry is the only object that knows the item-to-window mapping, so it is
/// the object the surface talks to.
///
/// Each item-addressed method forwards to the controller that owns the item, so an agent's call is
/// still the person's own path on the controller that owns the tab: one mutation path, one undo
/// stack, one cooperation model. The methods with no item resolve deliberately:
///
/// - `agentOpenTab` opens in the **key** window (where the person is looking), so the tab appears in
///   the agent space on screen; an explicit `space_id` routes to the window that owns that space.
/// - `agentReclaimTabs`, `agentDetachSession` and `agentCooperationSessionEnded` fan out, because a
///   session may have opened tabs in more than one window and every window holds its own attribution.
/// - Page-session routing and person turns go to the controller that **knows the session**, because a
///   transport's activity record and its page-session router are per controller.
/// - `agentRestoreLastClosed` tries the session's own undo stack first, then the other windows'.
/// - `agentCooperationSnapshot` aggregates, because the person may have shared a tab in either window.
extension WindowRegistry: AgentActionPerforming {

    // MARK: Opening

    /// Opens in the window the person is looking at, or in the window that owns an explicit space.
    ///
    /// The explicit `space_id` case is what makes a scripted multi-window run possible: the caller can
    /// name the second window's agent space and get a tab there without moving the person's focus.
    @discardableResult
    public func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID {
        if let spaceID,
           let owner = windowID(containingSpace: spaceID).flatMap({ controllers[$0] }) {
            return try owner.agentOpenTab(url: url, spaceID: spaceID)
        }
        guard let controller = keyController ?? controllers.values.first else {
            throw AgentActionError.noActiveSpace
        }
        return try controller.agentOpenTab(url: url, spaceID: spaceID)
    }

    public func agentOpenSplit(itemID: SidebarItemID, url: URL?) throws -> AgentSplitResult {
        try requireController(for: itemID).agentOpenSplit(itemID: itemID, url: url)
    }

    public func agentCloseSplit(itemID: SidebarItemID) throws -> AgentClosedSplit {
        try requireController(for: itemID).agentCloseSplit(itemID: itemID)
    }

    // MARK: Session attribution

    /// Routes by the tab's owner: the attribution lives in the controller that opened the tab.
    public func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {
        controller(owningItem: itemID)?.agentAttributeTab(itemID, toSession: sessionID)
    }

    /// Fan-out: a session can own tabs in more than one window, and each window's reclaim is its own.
    public func agentReclaimTabs(sessionID: String) {
        for controller in controllers.values {
            controller.agentReclaimTabs(sessionID: sessionID)
        }
    }

    /// Fan-out, for the same reason: the page-session attachments and tab attributions are per window.
    public func agentDetachSession(sessionID: String) {
        for controller in controllers.values {
            controller.agentDetachSession(sessionID: sessionID)
        }
    }

    /// Tries the session's own window first, then every other window's in-memory undo stack.
    ///
    /// A session that closed a tab in the second window must be able to restore it even when the first
    /// window is key. A controller with nothing to restore throws `nothingToRestore`, which is why the
    /// first real failure is kept and rethrown rather than letting the last empty window answer.
    public func agentRestoreLastClosed() throws -> AgentRestoredTab {
        var firstError: Error?
        for controller in orderedControllers(preferring: AgentOperationContext.current?.sessionID) {
            do {
                return try controller.agentRestoreLastClosed()
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? AgentActionError.nothingToRestore
    }

    // MARK: Tab mutations

    public func agentNavigate(itemID: SidebarItemID, to url: URL) throws {
        try requireController(for: itemID).agentNavigate(itemID: itemID, to: url)
    }

    public func agentCloseTab(itemID: SidebarItemID) throws {
        try requireController(for: itemID).agentCloseTab(itemID: itemID)
    }

    /// Fan-out: a session can own tabs in more than one window, and each window's batch is its own.
    /// A window with nothing matching contributes nothing; a refusal (paused, stale) is rethrown
    /// only when no window closed anything, so a partial batch reports the partial success instead
    /// of looking like nothing happened.
    public func agentCloseTabs(filter: AgentTabCloseFilter, limit: Int) throws -> AgentClosedTabs {
        var combined = AgentClosedTabs()
        var firstError: Error?
        for controller in controllers.values {
            do {
                let part = try controller.agentCloseTabs(filter: filter, limit: limit)
                combined.closed += part.closed
                combined.skipped += part.skipped
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        if combined.closed.isEmpty, let firstError { throw firstError }
        return combined
    }

    public func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws {
        try requireController(for: itemID).agentSetPinned(itemID: itemID, pinned: pinned)
    }

    public func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws {
        try requireController(for: itemID).agentMoveTab(itemID: itemID, to: tier)
    }

    public func agentReload(itemID: SidebarItemID, ignoringCache: Bool) throws -> AgentNavigationCommand {
        try requireController(for: itemID).agentReload(itemID: itemID, ignoringCache: ignoringCache)
    }

    public func agentStopLoading(itemID: SidebarItemID) throws -> AgentNavigationCommand {
        try requireController(for: itemID).agentStopLoading(itemID: itemID)
    }

    public func agentGoBack(itemID: SidebarItemID) throws -> AgentNavigationCommand {
        try requireController(for: itemID).agentGoBack(itemID: itemID)
    }

    public func agentGoForward(itemID: SidebarItemID) throws -> AgentNavigationCommand {
        try requireController(for: itemID).agentGoForward(itemID: itemID)
    }

    public func agentSetZoom(itemID: SidebarItemID, level: Double) throws -> AgentZoomResult {
        try requireController(for: itemID).agentSetZoom(itemID: itemID, level: level)
    }

    public func agentSetPaneWidth(
        itemID: SidebarItemID,
        width: PaneWidthMode,
        customWidth: Double?
    ) throws -> AgentPaneWidthResult {
        try requireController(for: itemID).agentSetPaneWidth(itemID: itemID, width: width, customWidth: customWidth)
    }
}

// MARK: - Page reads

extension WindowRegistry: AgentPageReading {

    public func agentPageText(
        itemID: SidebarItemID,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageText(itemID: itemID, maxBytes: maxBytes, timeout: timeout)
    }

    public func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await agentPageText(
            itemID: itemID, frameID: frameID, offset: 0, expectedMutationGen: nil,
            maxBytes: maxBytes, timeout: timeout
        )
    }

    public func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await agentPageText(
            itemID: itemID, frameID: frameID, offset: offset, expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes, includeOptionLists: false, timeout: timeout
        )
    }

    public func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageText(
                itemID: itemID,
                frameID: frameID,
                offset: offset,
                expectedMutationGen: expectedMutationGen,
                maxBytes: maxBytes,
                includeOptionLists: includeOptionLists,
                timeout: timeout
            )
    }

    public func agentDistilledPage(
        itemID: SidebarItemID,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentDistilledPage(itemID: itemID, maxNodes: maxNodes, timeout: timeout)
    }

    public func agentDistilledPage(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentDistilledPage(itemID: itemID, frameID: frameID, maxNodes: maxNodes, timeout: timeout)
    }

    public func agentPageElements(
        itemID: SidebarItemID,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageElements(itemID: itemID, maxHandles: maxHandles, timeout: timeout)
    }

    public func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageElements(itemID: itemID, frameID: frameID, maxHandles: maxHandles, timeout: timeout)
    }

    public func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        scopeSelector: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageElements(
                itemID: itemID, frameID: frameID, scopeSelector: scopeSelector,
                maxHandles: maxHandles, timeout: timeout
            )
    }

    public func agentPageTable(
        itemID: SidebarItemID,
        query: EngineTableQuery,
        timeout: Duration
    ) async throws -> AgentTable {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageTable(itemID: itemID, query: query, timeout: timeout)
    }

    public func agentPageGrep(
        itemID: SidebarItemID,
        query: EngineGrepQuery,
        timeout: Duration
    ) async throws -> AgentGrep {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageGrep(itemID: itemID, query: query, timeout: timeout)
    }

    public func agentDOMOutline(
        itemID: SidebarItemID,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentDOMOutline(itemID: itemID, maxNodes: maxNodes, timeout: timeout)
    }

    public func agentDOMOutline(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentDOMOutline(itemID: itemID, frameID: frameID, maxNodes: maxNodes, timeout: timeout)
    }

    public func agentPageScreenshot(
        itemID: SidebarItemID,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageScreenshot(itemID: itemID, maxPixelSize: maxPixelSize, timeout: timeout)
    }

    public func agentPageScreenshot(
        itemID: SidebarItemID,
        fullPage: Bool,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageScreenshot(itemID: itemID, fullPage: fullPage, maxPixelSize: maxPixelSize,
                                 timeout: timeout)
    }

    public func agentPageField(
        itemID: SidebarItemID,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageField(itemID: itemID, selector: selector, maxBytes: maxBytes, timeout: timeout)
    }

    public func agentPageField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageField(itemID: itemID, frameID: frameID, selector: selector,
                            maxBytes: maxBytes, timeout: timeout)
    }

    public func agentPageFrames(
        itemID: SidebarItemID,
        maxFrames: Int,
        timeout: Duration
    ) async throws -> [AgentFrame] {
        try await requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentPageFrames(itemID: itemID, maxFrames: maxFrames, timeout: timeout)
    }
}

// MARK: - Page actions

extension WindowRegistry: AgentPageActing {

    public func agentFill(
        itemID: SidebarItemID,
        handle: String,
        text: String
    ) async throws -> AgentPageTyping {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentFill(itemID: itemID, handle: handle, text: text)
    }

    public func agentPressKey(
        itemID: SidebarItemID,
        handle: String,
        key: String
    ) async throws -> AgentPageClick {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentPressKey(itemID: itemID, handle: handle, key: key)
    }

    public func agentPressKey(
        itemID: SidebarItemID,
        handle: String,
        key: String,
        modifiers: String
    ) async throws -> AgentPageClick {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentPressKey(itemID: itemID, handle: handle, key: key, modifiers: modifiers)
    }

    public func agentScroll(
        itemID: SidebarItemID,
        deltaX: Double,
        deltaY: Double
    ) async throws -> AgentPageScroll {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentScroll(itemID: itemID, deltaX: deltaX, deltaY: deltaY)
    }

    public func agentScrollIntoView(
        itemID: SidebarItemID,
        handle: String
    ) async throws -> AgentPageScrollIntoView {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentScrollIntoView(itemID: itemID, handle: handle)
    }

    public func agentClick(
        itemID: SidebarItemID,
        handle: String,
        clickCount: Int
    ) async throws -> AgentPageClick {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentClick(itemID: itemID, handle: handle, clickCount: clickCount)
    }

    public func agentClickAt(
        itemID: SidebarItemID,
        point: EnginePoint,
        clickCount: Int
    ) async throws -> AgentPageClick {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentClickAt(itemID: itemID, point: point, clickCount: clickCount)
    }

    public func agentElementAtPoint(
        itemID: SidebarItemID,
        point: EnginePoint
    ) async throws -> EngineElementAtPoint? {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentElementAtPoint(itemID: itemID, point: point)
    }

    public func agentTypeText(
        itemID: SidebarItemID,
        handle: String,
        text: String
    ) async throws -> AgentPageTyping {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentTypeText(itemID: itemID, handle: handle, text: text)
    }

    public func agentSetField(
        itemID: SidebarItemID,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentSetField(itemID: itemID, selector: selector, value: value, timeout: timeout)
    }

    public func agentCheck(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        checked: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentCheck(
                itemID: itemID, frameID: frameID, selector: selector,
                checked: checked, timeout: timeout
            )
    }

    public func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentSetField(itemID: itemID, frameID: frameID, selector: selector,
                           value: value, timeout: timeout)
    }

    public func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        commit: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentSetField(
                itemID: itemID, frameID: frameID, selector: selector,
                value: value, commit: commit, timeout: timeout
            )
    }

    public func agentUploadFile(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        fileName: String,
        mimeType: String,
        data: Data,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentUploadFile(
                itemID: itemID, frameID: frameID, selector: selector, fileName: fileName,
                mimeType: mimeType, data: data, timeout: timeout
            )
    }
}

// MARK: - Waits

extension WindowRegistry: AgentNavigationObserving {

    public func agentWaitForNavigation(
        itemID: SidebarItemID,
        timeout: Duration
    ) async throws -> NavigationObservation {
        try await requireController(for: itemID, error: AgentNavigationWaitError.noSuchItem(itemID))
            .agentWaitForNavigation(itemID: itemID, timeout: timeout)
    }

    public func agentWaitForSelector(
        itemID: SidebarItemID,
        selector: String,
        timeout: Duration
    ) async throws -> SelectorObservation {
        try await requireController(for: itemID, error: AgentWaitError.noSuchItem(itemID))
            .agentWaitForSelector(itemID: itemID, selector: selector, timeout: timeout)
    }

    public func agentWaitForSelector(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        timeout: Duration
    ) async throws -> SelectorObservation {
        try await requireController(for: itemID, error: AgentWaitError.noSuchItem(itemID))
            .agentWaitForSelector(itemID: itemID, frameID: frameID, selector: selector,
                                  timeout: timeout)
    }

    public func agentWaitForLoadState(
        itemID: SidebarItemID,
        state: AgentLoadState,
        timeout: Duration
    ) async throws -> LoadStateObservation {
        try await requireController(for: itemID, error: AgentWaitError.noSuchItem(itemID))
            .agentWaitForLoadState(itemID: itemID, state: state, timeout: timeout)
    }

    public func agentWaitForContentQuiet(
        itemID: SidebarItemID,
        quiet: Duration,
        timeout: Duration
    ) async throws -> ContentQuietObservation {
        try await requireController(for: itemID, error: AgentWaitError.noSuchItem(itemID))
            .agentWaitForContentQuiet(itemID: itemID, quiet: quiet, timeout: timeout)
    }

    public func agentWaitForRows(
        itemID: SidebarItemID,
        selector: String,
        minRows: Int,
        timeout: Duration
    ) async throws -> RowsObservation {
        try await requireController(for: itemID, error: AgentWaitError.noSuchItem(itemID))
            .agentWaitForRows(itemID: itemID, selector: selector, minRows: minRows, timeout: timeout)
    }
}

// MARK: - Live tab observation

extension WindowRegistry: AgentTabObservationProviding {
    /// Only the owning controller has the live browser; another controller would report `nil` for a
    /// tab it does not hold, which the snapshot would then present as "nothing measured".
    public func agentTabObservation(_ itemID: SidebarItemID) -> AgentTabObservation? {
        controller(owningItem: itemID)?.agentTabObservation(itemID)
    }
}

// MARK: - Cooperation

extension WindowRegistry: AgentNativeControlling {
    public func agentPageDialog(itemID: SidebarItemID) throws -> EnginePageDialogState {
        try requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID)).agentPageDialog(itemID: itemID)
    }
    public func agentHandleDialog(itemID: SidebarItemID, dialogID: String, accept: Bool, promptText: String?) throws {
        try requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentHandleDialog(itemID: itemID, dialogID: dialogID, accept: accept, promptText: promptText)
    }
    public func agentNativeSurfaces(itemID: SidebarItemID) throws -> [EngineNativeSurface] {
        try requireController(for: itemID, error: AgentPageReadError.noSuchItem(itemID))
            .agentNativeSurfaces(itemID: itemID)
    }
    public func agentCancelNativeSurface(itemID: SidebarItemID, surfaceID: String) throws -> Bool {
        try requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentCancelNativeSurface(itemID: itemID, surfaceID: surfaceID)
    }
    public func agentSelectOption(itemID: SidebarItemID, frameID: String?, request: EngineSelectOptionRequest,
                                  timeout: Duration) async throws -> EngineSelectOptionReport {
        try await requireController(for: itemID, error: AgentPageActionError.noSuchItem(itemID))
            .agentSelectOption(itemID: itemID, frameID: frameID, request: request, timeout: timeout)
    }
}

extension WindowRegistry: AgentCooperationAuthorizing {

    /// Authorizes against the controller that owns the tab, because that is where the person's share,
    /// pause and takeover state for it lives. A call with no tab uses the session's own window.
    public func agentAuthorizeOperation(
        sessionID: String,
        tool: String,
        itemID: SidebarItemID?
    ) throws -> AgentOperationContext {
        guard let controller = itemID.flatMap({ controller(owningItem: $0) })
            ?? sessionHome(sessionID) else {
            throw AgentActionError.noActiveSpace
        }
        return try controller.agentAuthorizeOperation(sessionID: sessionID, tool: tool, itemID: itemID)
    }

    /// The union across windows: the person may have shared one tab in each, and a paused window means
    /// the agent is paused. Tabs are deduplicated by id so a shared tab cannot appear twice.
    public func agentCooperationSnapshot(sessionID: String) -> CooperationSnapshot {
        var isPaused = false
        var sharedTabs: [CooperationTabSnapshot] = []
        var tabs: [String: TabAuthoritySnapshot] = [:]
        for controller in controllers.values {
            let snapshot = controller.agentCooperationSnapshot(sessionID: sessionID)
            isPaused = isPaused || snapshot.isPaused
            tabs.merge(snapshot.tabs ?? [:], uniquingKeysWith: { current, _ in current })
            for tab in snapshot.sharedTabs where !sharedTabs.contains(where: { $0.tabID == tab.tabID }) {
                sharedTabs.append(tab)
            }
        }
        return CooperationSnapshot(isPaused: isPaused, sharedTabs: sharedTabs, tabs: tabs)
    }

    public func agentCooperationSessionEnded(sessionID: String) {
        for controller in controllers.values {
            controller.agentCooperationSessionEnded(sessionID: sessionID)
        }
    }
}

// MARK: - Page sessions and person turns

/// A transport's activity record is shared by every window, but its page-session router and the
/// person's thread for that page are not: they belong to the controller that owns the tab. So a
/// selection resolves to the tab's window, and every later page-scoped read follows the attachment.
extension WindowRegistry: AgentPageSessionRouting {

    public func agentSelectPageSession(
        sessionID: String,
        identifier: String
    ) throws -> AgentPageSessionSummary {
        guard let controller = pageSessionOwner(identifier: identifier, sessionID: sessionID) else {
            throw AgentPageSessionError.unknownIdentifier(identifier)
        }
        return try controller.agentSelectPageSession(sessionID: sessionID, identifier: identifier)
    }

    public func agentCurrentPageSession(sessionID: String) -> AgentPageSessionSummary? {
        pageSessionHome(sessionID)?.agentCurrentPageSession(sessionID: sessionID)
    }

    public func agentRequirePageSession(sessionID: String) throws -> AgentPageSessionSummary {
        guard let controller = pageSessionHome(sessionID) else {
            throw AgentPageSessionError.noPageSession
        }
        return try controller.agentRequirePageSession(sessionID: sessionID)
    }
}

extension WindowRegistry: AgentPersonTurnHandling {

    public func agentGetPersonTurns(
        sessionID: String,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn] {
        try requireSessionController(sessionID).agentGetPersonTurns(
            sessionID: sessionID, includeAnswered: includeAnswered, limit: limit
        )
    }

    public func agentAnswerPersonTurn(
        sessionID: String,
        turnID: String,
        answer: String
    ) throws -> PersonTurn {
        try requireSessionController(sessionID).agentAnswerPersonTurn(
            sessionID: sessionID, turnID: turnID, answer: answer
        )
    }

    public func agentAnswerPersonTurn(
        sessionID: String,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        try requireSessionController(sessionID).agentAnswerPersonTurn(
            sessionID: sessionID, turnID: turnID, answer: answer, sourceQuotes: sourceQuotes
        )
    }

    public func agentGetPersonTurns(
        sessionID: String,
        pageSessionID: PageSessionID,
        includeAnswered: Bool,
        limit: Int
    ) throws -> [PersonTurn] {
        try requireSessionController(sessionID).agentGetPersonTurns(
            sessionID: sessionID, pageSessionID: pageSessionID,
            includeAnswered: includeAnswered, limit: limit
        )
    }

    public func agentAnswerPersonTurn(
        sessionID: String,
        pageSessionID: PageSessionID,
        turnID: String,
        answer: String,
        sourceQuotes: [String]
    ) throws -> PersonTurn {
        try requireSessionController(sessionID).agentAnswerPersonTurn(
            sessionID: sessionID, pageSessionID: pageSessionID,
            turnID: turnID, answer: answer, sourceQuotes: sourceQuotes
        )
    }
}

// MARK: - Feedback

extension WindowRegistry: AgentFeedbackRecording {
    /// The registry is the app's `actionPerformer`, and feedback is product-level, so it answers
    /// directly from the shared store instead of routing to a controller. No controller is needed:
    /// this writes a report, not browser state.
    @discardableResult
    public func agentRecordFeedback(
        sessionID: String,
        profileID: EngineProfileID,
        area: AgentFeedback.Area,
        severity: AgentFeedback.Severity,
        message: String,
        tool: String?,
        suggestion: String?,
        environment: String?
    ) throws -> AgentFeedback {
        try feedbackStore.record(
            sessionID: sessionID, profileID: profileID, area: area, severity: severity,
            message: message, tool: tool, suggestion: suggestion, environment: environment
        )
    }
}

// MARK: - Work

extension WindowRegistry: AgentWorkManaging {
    /// Work lives on the shared workspace, so any window can answer; the registry answers directly.
    public func agentListWork(sessionID: String) -> [WorkItem] {
        document.workspace.work(for: sessionID)
    }

    /// Authorizes each tab in **its own** window, submits once on the shared workspace, then lets each
    /// window take over the tabs it holds.
    ///
    /// The per-tab rules (`foreignSession`, `takenOver`, the agent-space check) are the controller's,
    /// and grouping by owner is what keeps them applied to the window that can actually see the tab.
    /// Submitting once is what keeps a result with tabs from two windows one result rather than two.
    @discardableResult
    public func agentSubmitWork(
        sessionID: String,
        id: String?,
        title: String,
        summary: String,
        tabIDs: [SidebarItemID]
    ) throws -> WorkItem {
        var groups: [(controller: BrowserController, tabIDs: [SidebarItemID])] = []
        for tabID in tabIDs {
            guard let controller = controller(owningItem: tabID) ?? sessionHome(sessionID) else {
                throw AgentActionError.noSuchItem(tabID)
            }
            if let index = groups.firstIndex(where: { $0.controller === controller }) {
                groups[index].tabIDs.append(tabID)
            } else {
                groups.append((controller, [tabID]))
            }
        }
        for group in groups {
            try group.controller.agentAuthorizeWork(sessionID: sessionID, tabIDs: group.tabIDs)
        }

        var workspace = document.workspace
        let result = try workspace.submitWork(
            sessionID: sessionID, id: id, title: title, summary: summary, tabIDs: tabIDs
        )
        document.workspace = workspace

        for group in groups {
            group.controller.agentDidSubmitWork(tabIDs: group.tabIDs)
        }
        return result
    }
}

// MARK: - Resolution

extension WindowRegistry {

    /// The window whose model holds `itemID`, or `nil` when no window does.
    public func windowID(containingItem itemID: SidebarItemID) -> WindowID? {
        document.workspace.windows.first { window in
            window.spaces.contains { space in space.allItems.contains { $0.id == itemID } }
        }?.id
    }

    /// The window that owns `spaceID`, or `nil` when no window does.
    public func windowID(containingSpace spaceID: SpaceID) -> WindowID? {
        document.workspace.windows.first { $0.space(spaceID) != nil }?.id
    }

    /// The controller that owns an item's window, if that window has a live controller.
    public func controller(owningItem itemID: SidebarItemID) -> BrowserController? {
        windowID(containingItem: itemID).flatMap { controllers[$0] }
    }

    /// The controller that should answer for an item-addressed call.
    ///
    /// An item in a model window with no live controller (a window being restored, or one whose
    /// controller just went away) falls back to the key controller, which answers with the model-level
    /// error — `noSuchItem` or `foreignItem` — rather than a misleading `noBrowser`.
    private func agentController(for itemID: SidebarItemID) -> BrowserController? {
        controller(owningItem: itemID) ?? keyController ?? controllers.values.first
    }

    /// The item-addressed forwarder with a protocol-specific "nothing to answer" error.
    private func requireController(
        for itemID: SidebarItemID,
        error: @autoclosure () -> any Error
    ) throws -> BrowserController {
        guard let controller = agentController(for: itemID) else { throw error() }
        return controller
    }

    private func requireController(for itemID: SidebarItemID) throws -> BrowserController {
        try requireController(for: itemID, error: AgentActionError.noSuchItem(itemID))
    }

    /// The controller whose activity model holds this transport.
    private func controller(knowingSession sessionID: String) -> BrowserController? {
        controllers.values.first { controller in
            controller.agentActivity.sessions.contains { $0.id == sessionID }
        }
    }

    private func sessionHome(_ sessionID: String) -> BrowserController? {
        controller(knowingSession: sessionID) ?? keyController ?? controllers.values.first
    }

    /// The controller that owns the page session's tab, then the session's own window.
    ///
    /// The router is shared by every window, so "which router mentions this transport" no longer
    /// identifies a window — every window's does. The tab names the owner, which is the same rule
    /// ``pageSessionOwner(identifier:sessionID:)`` uses for a `ps_…` identifier.
    private func pageSessionHome(_ sessionID: String) -> BrowserController? {
        guard let page = controllers.values.lazy.compactMap({
            $0.pageSessionRouter.pageSession(forTransport: sessionID)
        }).first else { return sessionHome(sessionID) }
        return controller(owningItem: page.tabID) ?? sessionHome(sessionID)
    }

    private func requireSessionController(_ sessionID: String) throws -> BrowserController {
        guard let controller = pageSessionHome(sessionID) else {
            throw PersonTurnError.noSession
        }
        return controller
    }

    /// The controller that should serve a `select_page_session` identifier.
    ///
    /// A page session names a tab, so the tab's window owns it; a `tb_…` handle is resolved by the
    /// controller that holds the browser; anything unrecognised falls back to the session's window so
    /// the controller answers with its own typed refusal rather than a second rule here.
    private func pageSessionOwner(identifier: String, sessionID: String) -> BrowserController? {
        if identifier.hasPrefix("pt_") {
            for controller in controllers.values {
                if let turn = controller.personTurns.turns.first(where: {
                    $0.id == identifier && $0.sessionID == sessionID
                }), let owner = self.controller(owningItem: turn.context.tabID) { return owner }
            }
        } else if identifier.hasPrefix("ps_") {
            let pageID = PageSessionID(rawValue: identifier)
            for controller in controllers.values {
                if let page = controller.pageSessionRouter.sessions.first(where: { $0.id == pageID }),
                   let owner = self.controller(owningItem: page.tabID) {
                    return owner
                }
            }
        } else if identifier.hasPrefix("tb_") {
            let tabID = EngineTabID(rawValue: identifier)
            if let owner = controllers.values.first(where: { $0.item(forEngineTab: tabID) != nil }) {
                return owner
            }
        } else if identifier.hasPrefix("si_") {
            let itemID = SidebarItemID(rawValue: identifier)
            if let owner = controller(owningItem: itemID) { return owner }
        }
        return sessionHome(sessionID)
    }

    /// The session's window first, then the key window, then the rest — stable and deduplicated.
    private func orderedControllers(preferring sessionID: String?) -> [BrowserController] {
        var ordered: [BrowserController] = []
        if let sessionID, let home = controller(knowingSession: sessionID) {
            ordered.append(home)
        }
        if let key = keyController, !ordered.contains(where: { $0 === key }) {
            ordered.append(key)
        }
        for controller in controllers.values where !ordered.contains(where: { $0 === controller }) {
            ordered.append(controller)
        }
        return ordered
    }
}
