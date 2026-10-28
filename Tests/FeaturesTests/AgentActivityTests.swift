import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The session bar's model: the product side of `AgentActivityReporting`.
///
/// CEF is not available in tests, and none is needed — these exercise the model logic the bar reads:
/// the in-flight call, the bounded log, the parked request and its exactly-once resume, the cancel a
/// session close causes, and the history replay that keeps a freshly opened surface from being empty.
@MainActor
@Suite("Agent activity — the session bar's model")
struct AgentActivityTests {

    private func makeController() -> BrowserController {
        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    private func session(_ id: String = "s1") -> AgentSessionInfo {
        AgentSessionInfo(id: id, name: "Codex", profileID: .mint())
    }

    private func entry(
        tool: String = "click",
        sessionID: String = "s1",
        outcome: AgentActivityOutcome = .allowed,
        at: Date = Date()
    ) -> AgentActivityEntry {
        AgentActivityEntry(at: at, tool: tool, sessionID: sessionID, outcome: outcome)
    }

    /// Parks a request in a child task and waits until it is published, so the assertions describe a
    /// request that is actually waiting rather than one the scheduler has not reached yet.
    ///
    /// `waitingFor` is the number of requests that must be parked before returning: with more than
    /// one ask, "the list is non-empty" is already true from the first, so a second call has to wait
    /// for its own arrival rather than for non-emptiness.
    @discardableResult
    private func parkRequest(
        _ controller: BrowserController,
        _ request: AgentRequest,
        waitingFor count: Int = 1
    ) async -> Task<AgentRequestReply, Never> {
        let task = Task { @MainActor in await controller.agentRequests(request) }
        for _ in 0..<10_000 {
            if controller.agentActivity.pendingRequests.count >= count { break }
            await Task.yield()
        }
        return task
    }

    // MARK: Observation

    @Test("beginning a call marks it in flight; ending it clears it and appends to the log")
    func beginAndEnd() {
        let controller = makeController()
        let action = AgentInFlightAction(tool: "click", targetItemIDs: [], sessionID: "s1")

        controller.agentDidBegin(action)

        #expect(controller.agentActivity.inFlight["s1"]?.id == action.id)
        #expect(controller.agentActivity.log.isEmpty, "a running call is not a completed entry yet")

        let done = entry()
        controller.agentDidEnd(done)

        #expect(controller.agentActivity.inFlight["s1"] == nil, "ending clears the in-flight call")
        #expect(controller.agentActivity.log == [done])
    }

    @Test("the log is bounded, dropping the oldest entries off the front")
    func theLogIsBounded() {
        let controller = makeController()
        let extra = 50

        for index in 0..<(AgentActivityModel.logLimit + extra) {
            controller.agentDidEnd(entry(tool: "call\(index)"))
        }

        let log = controller.agentActivity.log
        #expect(log.count == AgentActivityModel.logLimit)
        #expect(log.first?.tool == "call\(extra)", "the oldest entries fall off first")
        #expect(log.last?.tool == "call\(AgentActivityModel.logLimit + extra - 1)")
    }

    @Test("a session's declared status is kept, and the most recent one wins")
    func statusIsKept() {
        let controller = makeController()
        controller.agentDidReportStatus(AgentStatusUpdate(sessionID: "s1", text: "Reading source 2 of 3"))
        controller.agentDidReportStatus(
            AgentStatusUpdate(sessionID: "s2", text: "Summarising", at: Date(timeIntervalSinceNow: 1))
        )

        #expect(controller.agentActivity.latestStatus?.text == "Summarising")
        #expect(controller.currentActivityLine == "Summarising", "with nothing in flight, the claim is the line")
    }

    @Test("replayed history seeds the log, ordered and de-duplicated against what is already there")
    func historySeedsTheLog() {
        let controller = makeController()
        let existing = entry(tool: "first")
        controller.agentDidEnd(existing)

        let older = entry(tool: "older", at: Date(timeIntervalSinceNow: -60))
        controller.agentDidLoadHistory([older, existing])

        let log = controller.agentActivity.log
        #expect(log.count == 2, "history merges rather than replacing or duplicating")
        #expect(log.map(\.tool) == ["older", "first"], "one ordering, oldest first")
    }

    @Test("the activity line names the tab the agent is working on, and marks it as the active target")
    func activityLineNamesTheTarget() throws {
        let controller = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        controller.agentDidBegin(
            AgentInFlightAction(tool: "click", targetItemIDs: [itemID], sessionID: "s1")
        )

        let line = try #require(controller.currentActivityLine)
        #expect(line.hasPrefix("Clicking on"))
        #expect(line.contains(controller.displayTitle(for: try #require(controller.item(itemID)))))
        #expect(controller.isAgentActive(itemID: itemID))
        #expect(!controller.isAgentActive(itemID: SidebarItemID(rawValue: "si_other")))
    }

    // MARK: Requests

    @Test("a request parks until the person answers, then resumes with exactly that reply")
    func requestParksAndAnswers() async throws {
        let controller = makeController()
        let request = AgentRequest(kind: .question, prompt: "Which one?", sessionID: "s1")

        let handle = await parkRequest(controller, request)
        #expect(controller.agentActivity.pendingRequests.map(\.id) == [request.id], "the card is published")

        #expect(controller.answer(request, with: .answer("the first")) == true)

        let reply = await handle.value
        #expect(reply == .answer("the first"))
        #expect(controller.agentActivity.pendingRequests.isEmpty, "answering takes the card down")
    }

    @Test("dismissing a request resumes it as cancelled")
    func dismissCancels() async throws {
        let controller = makeController()
        let request = AgentRequest(
            kind: .permission, prompt: "Allow?", capability: "act:tabs(own)", sessionID: "s1"
        )

        let handle = await parkRequest(controller, request)
        #expect(!controller.agentActivity.pendingRequests.isEmpty)

        controller.dismiss(request)

        #expect(await handle.value == .cancelled)
        #expect(controller.agentActivity.pendingRequests.isEmpty)
    }

    @Test("answering twice resumes once; the second answer cannot double-resume")
    func answerResumesExactlyOnce() async throws {
        let controller = makeController()
        let request = AgentRequest(kind: .permission, prompt: "Allow?", sessionID: "s1")

        let handle = await parkRequest(controller, request)

        #expect(controller.answer(request, with: .approved) == true)
        #expect(controller.answer(request, with: .denied) == false, "the continuation is already gone")
        #expect(await handle.value == .approved)
    }

    @Test("closing a session cancels the request it was blocked on, and forbids it")
    func closingASessionCancelsItsRequest() async throws {
        let controller = makeController()
        controller.agentDidOpenSession(session())

        let request = AgentRequest(kind: .question, prompt: "Still there?", sessionID: "s1")
        let handle = await parkRequest(controller, request)

        controller.agentDidCloseSession(id: "s1")

        #expect(await handle.value == .cancelled, "the agent must be told no answer is coming")
        #expect(controller.agentActivity.sessions.isEmpty)
        #expect(controller.agentActivity.pendingRequests.isEmpty)
    }

    @Test("the content signal tracks sessions and requests, but it never opens the bar")
    func barVisibility() async throws {
        let controller = makeController()
        #expect(!controller.hasAgentSessionBarContent, "an idle browser shows no agent chrome")
        #expect(!controller.isAgentWorkPresented)

        controller.agentDidOpenSession(session())
        #expect(controller.hasAgentSessionBarContent)
        #expect(!controller.isAgentWorkPresented, "connecting a session must not open the bar")

        controller.agentDidCloseSession(id: "s1")
        #expect(!controller.hasAgentSessionBarContent)

        let request = AgentRequest(kind: .question, prompt: "Which one?", sessionID: "s2")
        let handle = await parkRequest(controller, request)
        #expect(controller.hasAgentSessionBarContent, "a pending request alone is still content")
        #expect(!controller.isAgentWorkPresented, "a pending request alone must not open the bar")

        controller.dismiss(request)
        #expect(await handle.value == .cancelled)
    }

    // MARK: The person-opened bar (D1/D2)

    @Test("connecting a session leaves the bar closed — the count dot is the only signal")
    func connectingASessionLeavesTheBarClosed() {
        let controller = makeController()

        controller.agentDidOpenSession(session())

        #expect(!controller.isAgentWorkPresented, "no agent event may open the bar")
        #expect(controller.hasAgentAttention, "the status-bar dot appears for a connected session")
        #expect(controller.agentAttentionCount == 0)
        #expect(controller.agentAttentionLabel == "Agent connected")
    }

    @Test("a pending request leaves the bar closed, increments the count, and lights the dot")
    func aPendingRequestRaisesTheCountWithoutOpeningTheBar() async throws {
        let controller = makeController()
        controller.agentDidOpenSession(session())

        let first = AgentRequest(kind: .question, prompt: "Which one?", sessionID: "s1")
        let firstHandle = await parkRequest(controller, first)

        #expect(!controller.isAgentWorkPresented, "a blocking ask must not open the bar")
        #expect(controller.agentAttentionCount == 1)
        #expect(controller.agentAttentionLabel == "1 agent request waiting")

        let second = AgentRequest(kind: .permission, prompt: "Allow?", sessionID: "s1")
        let secondHandle = await parkRequest(controller, second, waitingFor: 2)

        #expect(controller.agentAttentionCount == 2, "each waiting ask adds to the count")
        #expect(!controller.isAgentWorkPresented, "a second ask still does not open the bar")

        controller.dismiss(first)
        controller.dismiss(second)
        #expect(await firstHandle.value == .cancelled)
        #expect(await secondHandle.value == .cancelled)
        #expect(controller.agentAttentionCount == 0, "answering takes the count back down")
        #expect(!controller.isAgentWorkPresented)
    }

    @Test("one command is the person's opener and flips the surface both ways")
    func theToggleCommandFlipsTheSurface() {
        let controller = makeController()
        controller.agentDidOpenSession(session())
        #expect(!controller.isAgentWorkPresented, "a connected session alone leaves it closed")

        controller.perform(CommandID("cmd.agentWork"))
        #expect(controller.isAgentWorkPresented, "the palette command is a person action and opens the surface")

        controller.perform(CommandID("cmd.agentWork"))
        #expect(!controller.isAgentWorkPresented, "the same command closes it")
    }

    @Test("closing the surface sets the flag false without disturbing the count")
    func closeControlHidesTheSurface() async throws {
        let controller = makeController()
        controller.agentDidOpenSession(session())
        controller.openAgentWorkPanel()

        let request = AgentRequest(kind: .question, prompt: "Which one?", sessionID: "s1")
        let handle = await parkRequest(controller, request)
        #expect(controller.isAgentWorkPresented)

        controller.closeAgentWorkPanel()

        #expect(!controller.isAgentWorkPresented, "the person's close control hides the surface")
        #expect(controller.agentAttentionCount == 1, "the ask is still waiting, so the dot still counts it")

        controller.dismiss(request)
        #expect(await handle.value == .cancelled)
    }

    @Test("the always-on label carries no session name, page title, prompt or activity line")
    func theIndicatorLabelIsContentFree() async throws {
        let controller = makeController()
        controller.agentDidOpenSession(
            AgentSessionInfo(id: "s1", name: "Secret Session", profileID: .mint())
        )
        controller.agentDidReportStatus(
            AgentStatusUpdate(sessionID: "s1", text: "Reading your bank statement")
        )

        let request = AgentRequest(
            kind: .permission,
            prompt: "Allow access to bank.example.com?",
            capability: "act:page",
            sessionID: "s1"
        )
        let handle = await parkRequest(controller, request)

        let label = controller.agentAttentionLabel
        #expect(label == "1 agent request waiting", "the label is a count, not a description")
        for leaked in ["Secret Session", "bank", "statement", "Reading", "Allow"] {
            #expect(!label.contains(leaked), "the always-on label must not carry “\(leaked)”")
        }

        controller.dismiss(request)
        #expect(await handle.value == .cancelled)
    }

    @Test("the person's opener exists in the catalogue, is searchable, and is not unimplemented")
    func theOpenerIsDiscoverable() {
        let id = CommandID("cmd.agentWork")
        let command = CommandCatalog.registry.command(id)

        #expect(command?.title == "Show/Hide Agent Work")
        #expect(command?.shortcut == KeyChord("y", [.command, .shift]))
        #expect(!CommandCatalog.isUnimplemented(id), "a performed command must not be greyed out")

        let hits = CommandCatalog.registry.search("agent work").map(\.id)
        #expect(hits.contains(id), "⌘K must be able to find the only way to open the surface")
    }
}
