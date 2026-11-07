import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import AgentSurface

/// The **conversation** half of the agent surface: the app observing what an agent does, and an agent
/// asking the person something that blocks its tool call until they answer (`AGENT-SURFACE.md` §8).
///
/// These tests drive `AgentSurfaceHost.call` — the one place authorization, auditing and dispatch are
/// bracketed — rather than the pieces around it, because the failure this suite exists to catch is a
/// seam that is *wired up* but never reached. That is the same class of bug `SECURITY-REVIEW.md` SR-1
/// found in the policy wiring: the engine was correct and the broker asked it the wrong question.
///
/// The suite is `@MainActor` because the seam is: every fake and every assertion about what the person
/// saw is main-actor state. The blocking call itself is dispatched off the main actor by
/// ``callOffMain`` — the host refuses to block the main thread by design, and a test that did so would
/// deadlock rather than fail.
@MainActor
@Suite("Agent conversation — observing the agent and asking the person")
struct AgentConversationTests {

    // MARK: - Fakes

    /// Records every report and answers requests from a queue.
    ///
    /// The queue is the person: each call to `agentRequests` takes the next reply, and an empty queue
    /// cancels. That is deliberately not "approve by default" — a fake that always approves would make
    /// the denial tests pass for the wrong reason.
    @MainActor
    final class FakeActivityReporter: AgentActivityReporting {
        var opened: [AgentSessionInfo] = []
        var closed: [String] = []
        var began: [AgentInFlightAction] = []
        var ended: [AgentActivityEntry] = []
        var statuses: [AgentStatusUpdate] = []
        var history: [[AgentActivityEntry]] = []
        var requests: [AgentRequest] = []
        var replies: [AgentRequestReply] = []

        func agentDidOpenSession(_ session: AgentSessionInfo) { opened.append(session) }
        func agentDidCloseSession(id: String) { closed.append(id) }
        func agentDidBegin(_ action: AgentInFlightAction) { began.append(action) }
        func agentDidEnd(_ entry: AgentActivityEntry) { ended.append(entry) }
        func agentDidReportStatus(_ status: AgentStatusUpdate) { statuses.append(status) }
        func agentDidLoadHistory(_ entries: [AgentActivityEntry]) { history.append(entries) }

        func agentRequests(_ request: AgentRequest) async -> AgentRequestReply {
            requests.append(request)
            return replies.isEmpty ? .cancelled : replies.removeFirst()
        }
    }

    /// A performer that records the one mutation these tests need and does nothing else. Its existence
    /// is what makes "the call proceeded" an assertion about the browser rather than about a returned
    /// string: `navigate` after an approval must reach this object.
    @MainActor
    final class RecordingActionPerformer: AgentActionPerforming {
        var navigations: [(itemID: SidebarItemID, url: URL)] = []
        var attributed: [(itemID: SidebarItemID, sessionID: String)] = []
        var reclaimed: [String] = []
        var detached: [String] = []
        /// The order of reclaim and detach, because detach drops the attribution reclaim needs: a
        /// reclaim that ran after the detach would find nothing and look identical in the counters.
        var sequence: [String] = []
        var reloads: [(itemID: SidebarItemID, ignoringCache: Bool)] = []
        var navigationActions: [AgentNavigationCommand.Action] = []
        var zoomLevels: [(itemID: SidebarItemID, level: Double)] = []
        var paneWidths: [(itemID: SidebarItemID, width: PaneWidthMode, customWidth: Double?)] = []
        var restores = 0

        @discardableResult
        func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID {
            SidebarItemID(rawValue: "si_new")
        }

        func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {
            attributed.append((itemID, sessionID))
        }

        func agentReclaimTabs(sessionID: String) {
            reclaimed.append(sessionID)
            sequence.append("reclaim:\(sessionID)")
        }

        func agentDetachSession(sessionID: String) {
            detached.append(sessionID)
            sequence.append("detach:\(sessionID)")
        }

        func agentNavigate(itemID: SidebarItemID, to url: URL) throws {
            navigations.append((itemID, url))
        }

        func agentCloseTab(itemID: SidebarItemID) throws {}
        func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws {}
        func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws {}
        func agentReload(itemID: SidebarItemID, ignoringCache: Bool) throws -> AgentNavigationCommand {
            reloads.append((itemID, ignoringCache))
            return AgentNavigationCommand(itemID: itemID,
                                          action: ignoringCache ? .forceReload : .reload,
                                          isLoading: false, canGoBack: true, canGoForward: false)
        }
        func agentStopLoading(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            navigationActions.append(.stop)
            return AgentNavigationCommand(itemID: itemID, action: .stop,
                                          isLoading: false, canGoBack: true, canGoForward: true)
        }
        func agentGoBack(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            navigationActions.append(.back)
            return AgentNavigationCommand(itemID: itemID, action: .back,
                                          isLoading: true, canGoBack: false, canGoForward: true)
        }
        func agentGoForward(itemID: SidebarItemID) throws -> AgentNavigationCommand {
            navigationActions.append(.forward)
            return AgentNavigationCommand(itemID: itemID, action: .forward,
                                          isLoading: true, canGoBack: true, canGoForward: false)
        }
        func agentSetZoom(itemID: SidebarItemID, level: Double) throws -> AgentZoomResult {
            zoomLevels.append((itemID, level))
            return AgentZoomResult(level: level, zoomFactor: 1.2)
        }
        func agentSetPaneWidth(itemID: SidebarItemID, width: PaneWidthMode, customWidth: Double?) throws -> AgentPaneWidthResult {
            paneWidths.append((itemID, width, customWidth))
            return AgentPaneWidthResult(itemID: itemID, paneID: PaneID(rawValue: "pn_1"), widthMode: width, customWidth: customWidth)
        }
        func agentRestoreLastClosed() throws -> AgentRestoredTab {
            restores += 1
            return AgentRestoredTab(itemID: SidebarItemID(rawValue: "si_restored"))
        }
    }

    // MARK: - Fixtures

    /// A workspace shaped like the app's: a user profile with a space, and the agent's own profile and
    /// space. Built here rather than through `BrowserController`, because `AgentSurface` must not depend
    /// on `Features` (§9) and this is a test of the surface.
    private func makeState() -> AgentSurfaceState {
        let userProfile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: userProfile)
        let agentProfile = EngineProfileID.mint()
        workspace.profiles.append(
            Profile(id: agentProfile, name: "Agent", isIncognito: true, isAgentProfile: true)
        )
        workspace.windows[0].spaces.append(Space(title: "Agent", profileID: agentProfile))
        return AgentSurfaceState(
            workspace: workspace,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            activeWindowID: workspace.windows[0].id
        )
    }

    private func makeHost(
        reporter: FakeActivityReporter,
        performer: RecordingActionPerformer? = nil,
        state: AgentSurfaceState? = nil
    ) -> AgentSurfaceHost {
        // A per-host scratch directory: the audit log is written for real, and two tests must not see
        // each other's lines. The socket listener does not create its parent, so it is created here.
        // The name is short and the socket explicit for the same reason as `RunToolTests`: a full
        // UUID pushes `…/agent.sock` past `sockaddr_un`'s 104-byte cap and the host silently falls
        // back to the *shared* `$TMPDIR/crab-<uid>.sock`, which another host may already hold.
        let supportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("crab-conv-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)

        let host = AgentSurfaceHost(
            configuration: .init(supportDirectory: supportDirectory,
                                 socketPath: supportDirectory.appendingPathComponent("agent.sock").path,
                                 waitForCDPPort: false),
            stateProvider: { [state = state ?? makeState()] in state },
            actionPerformer: performer
        )
        host.activityReporter = reporter
        return host
    }

    /// The session id every test uses. A real one is minted per connection; here it only has to be
    /// stable so an approval is visible to the next call.
    private let sessionID = "as_test"

    /// Runs a tool call off the main actor and waits for it.
    ///
    /// `Task.detached` rather than a bare `try`: the host blocks the calling thread on the main actor,
    /// and doing that *on* the main actor would deadlock. The test itself stays on the main actor and
    /// merely suspends at `.value`, which is what leaves the main actor free to answer the hop.
    private func callOffMain(
        _ host: AgentSurfaceHost,
        _ tool: String,
        _ arguments: [String: String] = [:]
    ) async throws -> String {
        // Captured by value: `self` is main-actor state, and a detached task must not reach back into
        // it. The id is the only thing this helper needs from the suite.
        let sessionID = self.sessionID
        return try await Task.detached {
            try host.call(tool, arguments: arguments, transport: .stdio, sessionID: sessionID)
        }.value
    }

    private func result(_ json: String) throws -> ToolResult {
        try JSONDecoder().decode(ToolResult.self, from: Data(json.utf8))
    }

    private func payload(_ result: ToolResult) throws -> [String: Any] {
        try #require(
            try JSONSerialization.jsonObject(with: Data(result.data.utf8)) as? [String: Any]
        )
    }

    /// Waits for a condition that is produced on another queue. The main actor stays free while this
    /// sleeps, which is what lets the socket's callback hop onto it.
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("the condition was not met within five seconds")
    }

    // MARK: - Session lifecycle

    /// The whole of §8's "an agent used my browser" trace starts here: a connection is announced with
    /// the name the client gave itself, the recent audit log is replayed, and the close is reported.
    ///
    /// This drives the real socket rather than the registry, because the piece that has been wrong in
    /// this codebase before is the *wiring* — a hook that exists and is never attached.
    @Test("connecting opens a named session, replays history, and closes it on disconnect")
    func sessionLifecycleIsReported() async throws {
        let reporter = FakeActivityReporter()
        let host = makeHost(reporter: reporter)
        host.start()
        defer { host.stop() }

        let client = try UnixSocketListener.connect(
            path: host.socketPath,
            queue: DispatchQueue(label: "crab.test.agent-conversation.session")
        )
        client.send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Claude Desktop"}}}"#
        )

        try await waitUntil { !reporter.opened.isEmpty }
        let opened = try #require(reporter.opened.first)
        #expect(opened.name == "Claude Desktop", "the session carries the name the client gave itself")
        // The replay is read off the handshake's path (FIELD-NOTES-14 §1), so it lands a moment
        // after the session opens rather than inside the connect that opened it.
        try await waitUntil { !reporter.history.isEmpty }
        #expect(reporter.history.count == 1, "history is replayed once, at connect")

        client.close()
        try await waitUntil { !reporter.closed.isEmpty }
        #expect(reporter.closed.first == opened.id, "the close names the session that opened")
    }

    /// H5, driven through the real socket: the tab is attributed at birth and **survives** the
    /// connection that opened it. The disconnect detaches the session; it does not close the tab.
    @Test("a tab opened by a session survives that session's disconnect")
    func openTabSurvivesDisconnect() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)
        host.start()
        defer { host.stop() }

        let client = try UnixSocketListener.connect(
            path: host.socketPath,
            queue: DispatchQueue(label: "crab.test.agent-conversation.reclaim")
        )
        client.send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Reclaimer"}}}"#
        )
        try await waitUntil { !reporter.opened.isEmpty }
        let session = try #require(reporter.opened.first)

        client.send(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"open_tab","arguments":{"url":"https://example.com/"}}}"#
        )
        try await waitUntil { !performer.attributed.isEmpty }
        #expect(performer.attributed.first?.itemID.rawValue == "si_new")
        #expect(performer.attributed.first?.sessionID == session.id, "attributed to the session that opened it")

        client.close()
        try await waitUntil { !performer.detached.isEmpty }
        #expect(performer.detached == [session.id], "the disconnect detaches the session; it does not close its tab")
        #expect(performer.reclaimed.isEmpty, "reclaim is the explicit page-session close, not the transport disconnect")
    }

    /// The other half of H5, and the caller `agentReclaimTabs` never had. A client going away leaves
    /// its tabs; the person ending the session closes them. Without this distinction the function was
    /// a documented safety property that no product path ever reached.
    @Test("ending a client from the person's side reclaims the tabs it opened")
    func explicitDisconnectReclaims() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)
        host.start()
        defer { host.stop() }

        let client = try UnixSocketListener.connect(
            path: host.socketPath,
            queue: DispatchQueue(label: "crab.test.agent-conversation.explicit-reclaim")
        )
        client.send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Claude Desktop"}}}"#
        )
        try await waitUntil { !reporter.opened.isEmpty }
        let session = try #require(reporter.opened.first)

        client.send(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"open_tab","arguments":{"url":"https://example.com/"}}}"#
        )
        try await waitUntil { !performer.attributed.isEmpty }

        #expect(host.disconnectAllAgentClients() == 1)

        #expect(performer.reclaimed == [session.id], "the explicit end closes what the session opened")
        #expect(performer.detached == [session.id], "and the session still ends")
        #expect(
            performer.sequence == ["reclaim:\(session.id)", "detach:\(session.id)"],
            "reclaim runs before detach, which is what drops the attribution naming the tab"
        )
        client.close()
    }

    /// Quitting is not the person saying the work is finished. A stop that reclaimed would archive
    /// every agent tab on every relaunch, which is precisely the page-session lifetime H5 keeps.
    @Test("stopping the surface leaves agent tabs alone")
    func stopDoesNotReclaim() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)
        host.start()

        let client = try UnixSocketListener.connect(
            path: host.socketPath,
            queue: DispatchQueue(label: "crab.test.agent-conversation.stop")
        )
        client.send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"Claude Desktop"}}}"#
        )
        try await waitUntil { !reporter.opened.isEmpty }
        client.send(
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"open_tab","arguments":{"url":"https://example.com/"}}}"#
        )
        try await waitUntil { !performer.attributed.isEmpty }

        host.stop()

        #expect(performer.reclaimed.isEmpty, "a shutdown is not an explicit end of the agent's work")
        #expect(performer.detached.count == 1, "the session still detaches")
        client.close()
    }

    /// One agent's session ending is not the other's. The per-agent control ends exactly one.
    @Test("disconnecting one agent reclaims only its tabs")
    func perAgentDisconnectReclaimsOnlyItsOwn() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)
        host.start()
        defer { host.stop() }

        func connect(name: String, queue: String) async throws -> (UnixSocketChannel, AgentSessionInfo) {
            let client = try UnixSocketListener.connect(
                path: host.socketPath, queue: DispatchQueue(label: queue)
            )
            client.send(
                #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"\#(name)"}}}"#
            )
            try await waitUntil { reporter.opened.count == (name == "First" ? 1 : 2) }
            return (client, try #require(reporter.opened.last))
        }

        let (first, firstSession) = try await connect(
            name: "First", queue: "crab.test.agent-conversation.first"
        )
        let (second, secondSession) = try await connect(
            name: "Second", queue: "crab.test.agent-conversation.second"
        )
        defer { first.close(); second.close() }

        #expect(host.disconnectAgentClient(sessionID: firstSession.id))
        #expect(performer.reclaimed == [firstSession.id], "only the disconnected agent's tabs")
        #expect(!performer.reclaimed.contains(secondSession.id))
    }

    @Test("a client that never names itself still gets a neutral session name")
    func unnamedSessionFallsBackToAgent() async throws {
        let reporter = FakeActivityReporter()
        let host = makeHost(reporter: reporter)
        host.start()
        defer { host.stop() }

        let client = try UnixSocketListener.connect(
            path: host.socketPath,
            queue: DispatchQueue(label: "crab.test.agent-conversation.unnamed")
        )
        client.send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)

        try await waitUntil { !reporter.opened.isEmpty }
        #expect(reporter.opened.first?.name == "Agent")
        client.close()
    }

    // MARK: - Observation

    @Test("a call reports one begin and one end, sharing an id, with the allowed outcome")
    func reportsBeginAndEndOnce() async throws {
        let reporter = FakeActivityReporter()
        let host = makeHost(reporter: reporter)

        _ = try await callOffMain(host, "list_tabs")

        #expect(reporter.began.count == 1, "exactly one in-flight action per call")
        #expect(reporter.ended.count == 1, "exactly one completed entry per call")
        #expect(reporter.began.first?.tool == "list_tabs")
        #expect(reporter.ended.first?.tool == "list_tabs")
        #expect(reporter.ended.first?.outcome == .allowed)
        #expect(reporter.began.first?.sessionID == sessionID)
        #expect(reporter.ended.first?.sessionID == sessionID)
        #expect(
            reporter.began.first?.id == reporter.ended.first?.id,
            "the same id lets a UI replace the running row with its finished one instead of guessing"
        )
    }

    @Test("a denied call ends as denied, not failed")
    func reportsDeniedOutcome() async throws {
        let reporter = FakeActivityReporter()
        let host = makeHost(reporter: reporter)

        var thrown: Error?
        do {
            // A file navigation needs `navigate:file`, which no default grant holds. The policy denies
            // it before dispatch, and the person's list must show a refusal rather than a failure.
            _ = try await callOffMain(host, "navigate", ["tab_id": "si_x", "url": "file:///etc/hosts"])
        } catch {
            thrown = error
        }

        #expect(thrown is PolicyDenial)
        #expect(reporter.began.count == 1)
        #expect(reporter.ended.count == 1)
        #expect(reporter.ended.first?.outcome == .denied)
        #expect(reporter.ended.first?.targetItemIDs.isEmpty == true,
                "An unknown caller-supplied ID cannot name an app row or become cleartext activity.")
    }

    @Test("report_activity reaches the reporter as the agent's own claim")
    func reportActivityReachesTheReporter() async throws {
        let reporter = FakeActivityReporter()
        let host = makeHost(reporter: reporter)

        _ = try await callOffMain(host, "report_activity", ["status": "Reading the page"])

        #expect(reporter.statuses.count == 1)
        #expect(reporter.statuses.first?.text == "Reading the page")
        #expect(reporter.statuses.first?.sessionID == sessionID)
        #expect(reporter.ended.last?.outcome == .allowed)
    }

    // MARK: - ask_user

    @Test("ask_user blocks and returns the person's answer verbatim")
    func askUserReturnsTheAnswer() async throws {
        let reporter = FakeActivityReporter()
        reporter.replies = [.answer("The second one")]
        let host = makeHost(reporter: reporter)

        let json = try await callOffMain(
            host,
            "ask_user",
            ["question": "Which tab?", "options": #"["First","Second"]"#]
        )
        let data = try payload(result(json))

        #expect(data["answer"] as? String == "The second one")
        #expect(reporter.requests.count == 1)
        #expect(reporter.requests.first?.kind == .question)
        #expect(reporter.requests.first?.prompt == "Which tab?")
        #expect(reporter.requests.first?.options ?? [] == ["First", "Second"])
        #expect(reporter.requests.first?.sessionID == sessionID)
    }

    @Test("ask_user reports cancellation rather than inventing an answer")
    func askUserCancelled() async throws {
        let reporter = FakeActivityReporter()
        // No queued reply: the person dismissed the card (or the session ended).
        let host = makeHost(reporter: reporter)

        let json = try await callOffMain(host, "ask_user", ["question": "Continue?"])
        let data = try payload(result(json))

        #expect(data["answer"] is NSNull, "a cancelled question says `answer: null`, not `\"\"`")
        #expect(data["cancelled"] as? Bool == true)
        #expect(reporter.ended.last?.outcome == .allowed)
    }

    // MARK: - request_permission

    @Test("an approved request_permission widens the session's grant for a later call")
    func permissionApprovalWidensTheGrant() async throws {
        let reporter = FakeActivityReporter()
        // First reply: the permission. Second: the L3 confirmation the *later* call raises.
        reporter.replies = [.approved, .approved]
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)

        let permission = try await callOffMain(
            host, "request_permission", ["capability": "navigate:file", "reason": "read a local file"]
        )
        #expect(try payload(result(permission))["approved"] as? Bool == true)

        // Before the approval this call was a **denial** (rule 2: the grant did not hold the
        // capability). Now it reaches L3 and asks the person — which is the observable proof that the
        // approval was recorded against this session, because an unrecorded capability never gets this
        // far. `navigate:file` is L3 by §12, so the grant holding it buys a prompt, not a pass.
        _ = try await callOffMain(
            host, "navigate", ["tab_id": "si_x", "url": "file:///etc/hosts"]
        )

        #expect(reporter.requests.count == 2, "the approval is asked for, then the L3 verb is confirmed")
        #expect(reporter.requests.last?.capability == "navigate:file")
        #expect(performer.navigations.count == 1, "the approved call proceeded to the browser")
        #expect(performer.navigations.first?.url.absoluteString == "file:///etc/hosts")
        #expect(reporter.ended.last?.outcome == .allowed)
    }

    @Test("a denied request_permission leaves the grant unchanged")
    func permissionDenialLeavesTheGrantAlone() async throws {
        let reporter = FakeActivityReporter()
        reporter.replies = [.denied]
        let host = makeHost(reporter: reporter)

        let permission = try await callOffMain(
            host, "request_permission", ["capability": "navigate:file"]
        )
        #expect(try payload(result(permission))["approved"] as? Bool == false)

        var thrown: Error?
        do {
            _ = try await callOffMain(
                host, "navigate", ["tab_id": "si_x", "url": "file:///etc/hosts"]
            )
        } catch {
            thrown = error
        }

        #expect(thrown is PolicyDenial)
        #expect(
            reporter.requests.count == 1,
            "an unrecorded capability is a denial at rule 2, so the person is never asked a second time"
        )
        #expect(reporter.ended.last?.outcome == .denied)
    }

    // MARK: - requireConfirmation (L3)

    @Test("requireConfirmation prompts, and an approval proceeds with the call")
    func requireConfirmationApprovedProceeds() async throws {
        let reporter = FakeActivityReporter()
        reporter.replies = [.approved, .approved]
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)

        // Put `navigate:file` on the grant without going through the L3 branch, so the next call reaches
        // rule 4 rather than rule 2.
        _ = try await callOffMain(host, "request_permission", ["capability": "navigate:file"])

        _ = try await callOffMain(
            host, "navigate", ["tab_id": "si_x", "url": "file:///etc/hosts"]
        )

        #expect(reporter.requests.count == 2)
        #expect(reporter.requests.last?.kind == .permission)
        #expect(reporter.requests.last?.capability == "navigate:file")
        #expect(performer.navigations.count == 1)
        #expect(reporter.ended.last?.outcome == .allowed)
    }

    @Test("requireConfirmation prompts, and a denial fails with the existing shape")
    func requireConfirmationDeniedFails() async throws {
        let reporter = FakeActivityReporter()
        reporter.replies = [.approved, .denied]
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)

        _ = try await callOffMain(host, "request_permission", ["capability": "navigate:file"])

        var thrown: Error?
        do {
            _ = try await callOffMain(
                host, "navigate", ["tab_id": "si_x", "url": "file:///etc/hosts"]
            )
        } catch {
            thrown = error
        }

        guard case .confirmationRequired? = thrown as? PolicyDenial else {
            Issue.record("a denied confirmation must fail with the existing shape, got \(String(describing: thrown))")
            return
        }
        #expect(performer.navigations.isEmpty, "a denied confirmation must not reach the browser")
        #expect(reporter.ended.last?.outcome == .denied)
    }

    @Test("requireConfirmation with no reporter fails closed rather than proceeding")
    func requireConfirmationWithoutAReporterFailsClosed() async throws {
        // A headless surface has nobody to ask. "Nobody answered" is not "yes".
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)
        host.activityReporter = nil

        var thrown: Error?
        do {
            _ = try await callOffMain(
                host, "navigate", ["tab_id": "si_x", "url": "file:///etc/hosts"]
            )
        } catch {
            thrown = error
        }

        #expect(thrown is PolicyDenial)
        #expect(performer.navigations.isEmpty)
    }

    @Test("navigation, zoom, pane width and restore reach the performer with their arguments")
    func navigationAndViewVerbsDispatch() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        let host = makeHost(reporter: reporter, performer: performer)

        let reload = try payload(try result(try await callOffMain(
            host, "reload", ["tab_id": "si_agent", "ignore_cache": "true"]
        )))
        #expect(reload["action"] as? String == "force_reload")
        #expect(reload["can_go_back"] as? Bool == true)
        #expect(performer.reloads.count == 1 && performer.reloads[0].ignoringCache)

        _ = try await callOffMain(host, "stop", ["tab_id": "si_agent"])
        _ = try await callOffMain(host, "go_back", ["tab_id": "si_agent"])
        _ = try await callOffMain(host, "go_forward", ["tab_id": "si_agent"])
        #expect(performer.navigationActions == [.stop, .back, .forward])

        let zoom = try payload(try result(try await callOffMain(
            host, "set_zoom", ["tab_id": "si_agent", "level": "1"]
        )))
        #expect((zoom["level"] as? NSNumber)?.doubleValue == 1)
        #expect((zoom["zoom_factor"] as? NSNumber)?.doubleValue == 1.2)
        #expect(performer.zoomLevels.count == 1)

        let width = try payload(try result(try await callOffMain(
            host, "set_pane_width", ["tab_id": "si_agent", "width": "1280"]
        )))
        #expect(width["width_mode"] as? String == "1280")
        #expect(width["pane_id"] as? String == "pn_1")
        #expect(width["width_px"] == nil, "an absent override is absent on the wire, not zero")
        #expect(performer.paneWidths.first?.width == .wide1280)
        #expect(performer.paneWidths.first?.customWidth == nil)

        // The custom width rides its own argument (DEC-6: overloading `width` would make "1024"
        // ambiguous between the preset and a custom 1024), and the result reports the value stored.
        let custom = try payload(try result(try await callOffMain(
            host, "set_pane_width", ["tab_id": "si_agent", "width": "contain", "width_px": "900"]
        )))
        #expect((custom["width_px"] as? NSNumber)?.intValue == 900)
        #expect(custom["width_mode"] as? String == "contain", "the preset stays what the pane falls back to")
        #expect(performer.paneWidths.count == 2)
        #expect(performer.paneWidths.last?.customWidth == 900)
        #expect(performer.paneWidths.last?.width == .contain)

        let restored = try payload(try result(try await callOffMain(host, "restore_last_closed")))
        #expect(restored["tab_id"] as? String == "si_restored")
        #expect(performer.restores == 1)

        // A closed set stays closed: a width the schema does not advertise never reaches the browser.
        _ = try? await callOffMain(host, "set_pane_width", ["tab_id": "si_agent", "width": "999"])
        // And the advertised range is a promise, not a suggestion: an out-of-range `width_px` is
        // refused the same way, rather than clamped to the nearest bound (DEC-17).
        _ = try? await callOffMain(host, "set_pane_width", ["tab_id": "si_agent", "width": "1280", "width_px": "3000"])
        #expect(performer.paneWidths.count == 2)
    }

    /// Every schema offers `tb_…` as an alternative to the durable `si_…` id. Canonicalising at the
    /// surface's entry is what makes a live handle reach an acting verb at all
    /// (`FIELD-NOTES-9.md` §4), and the negative test below proves the alias still hits the profile rule.
    @Test("a live tb_ handle is canonicalised to the durable si_ id before an acting verb")
    func liveHandleIsCanonicalised() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        var state = makeState()
        let live = SidebarItem(
            id: SidebarItemID(rawValue: "si_live"),
            content: .tab(TabContent(url: nil, engineTabID: EngineTabID(rawValue: "tb_live")))
        )
        let agentSpace = try #require(state.workspace.windows[0].spaces.firstIndex { $0.title == "Agent" })
        state.workspace.windows[0].spaces[agentSpace].append(live, to: .unpinned)
        let host = makeHost(reporter: reporter, performer: performer, state: state)

        _ = try await callOffMain(host, "set_zoom", ["tab_id": "tb_live", "level": "1"])

        #expect(
            performer.zoomLevels.first?.itemID == SidebarItemID(rawValue: "si_live"),
            "the seam must receive the durable id, not the live handle it cannot resolve"
        )
    }

    /// A `tb_…` that resolves to a tab in **another profile** must be canonicalised before policy and
    /// then refused by rule 3 — not skipped because the caller spelled the id as an engine handle.
    /// This is the negative half of the alias test: without it, the positive test would pass even if
    /// the alias bypassed the target-profile check.
    @Test("a tb_ handle for a personal tab is refused before the action seam")
    func liveHandleCannotReachAnotherProfile() async throws {
        let reporter = FakeActivityReporter()
        let performer = RecordingActionPerformer()
        var state = makeState()
        let personalTab = SidebarItem(
            id: SidebarItemID(rawValue: "si_private"),
            content: .tab(TabContent(url: nil, engineTabID: EngineTabID(rawValue: "tb_private")))
        )
        // Space 0 is the person's; `makeState` appends the agent's space.
        state.workspace.windows[0].spaces[0].append(personalTab, to: .unpinned)
        let host = makeHost(reporter: reporter, performer: performer, state: state)

        await #expect(throws: PolicyDenial.self) {
            _ = try await callOffMain(host, "set_zoom", ["tab_id": "tb_private", "level": "1"])
        }
        #expect(performer.zoomLevels.isEmpty, "a foreign alias must not reach the acting seam")
    }
}
