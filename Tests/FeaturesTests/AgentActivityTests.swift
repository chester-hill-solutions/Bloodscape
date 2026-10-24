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
    @discardableResult
    private func parkRequest(
        _ controller: BrowserController,
        _ request: AgentRequest
    ) async -> Task<AgentRequestReply, Never> {
        let task = Task { @MainActor in await controller.agentRequests(request) }
        for _ in 0..<10_000 {
            if !controller.agentActivity.pendingRequests.isEmpty { break }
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

    @Test("the bar has content while a session is connected or a request is pending, and not otherwise")
    func barVisibility() async throws {
        let controller = makeController()
        #expect(!controller.hasAgentSessionBarContent, "an idle browser shows no agent chrome")

        controller.agentDidOpenSession(session())
        #expect(controller.hasAgentSessionBarContent)

        controller.agentDidCloseSession(id: "s1")
        #expect(!controller.hasAgentSessionBarContent)

        let request = AgentRequest(kind: .question, prompt: "Which one?", sessionID: "s2")
        let handle = await parkRequest(controller, request)
        #expect(controller.hasAgentSessionBarContent, "a pending request alone must show the bar")

        controller.dismiss(request)
        #expect(await handle.value == .cancelled)
    }
}
