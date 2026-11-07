import BaseKit
import EngineBridge
import Foundation
import Testing

#if canImport(Darwin)
import Darwin
#endif

@testable import AgentSurface

/// The events channel: how an event is framed, how it fans out, and **which events may be published at
/// all**.
///
/// The last of those is the one that matters most. The channel is subject to §6's boundary like every
/// other part of the surface: an agent that cannot read the user's page title must not be *told* it
/// when the title changes either, so the routing rule is asserted here rather than assumed.
/// Serialized for the same reason as ``LoopbackHTTPTransportTests``: the round-trip helper blocks a
/// pool thread on `poll`/`read`, and concurrent blockers starve the @MainActor deadline tests.
@Suite("Agent events — framing, fan-out and routing", .serialized)
struct AgentEventTests {

    // MARK: Framing

    @Test("an event frames as one JSON-RPC notification, with ids as strings and its provenance")
    func framing() throws {
        let json = AgentEvent.tabCreated(TabCreatedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            spaceID: SpaceID(rawValue: "sp_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            url: "https://a.example/",
            title: "A"
        )).notificationJSON()

        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["jsonrpc"] as? String == "2.0")
        #expect(object["method"] as? String == "notifications/crab/tab_created")
        #expect(object["id"] == nil, "a notification owes no reply, so it carries no id")

        let params = try #require(object["params"] as? [String: Any])
        #expect(params["provenance"] as? String == "pageContent")

        let data = try #require(params["data"] as? [String: Any])
        // The whole reason the shape is written out by hand: the id types' synthesised `Codable` emits
        // `{"rawValue": …}`, which is a persistence detail and a poor thing to hand a client.
        #expect(data["tab_id"] as? String == "si_a", "ids must be strings on the wire, not {rawValue} objects")
        #expect(data["space_id"] as? String == "sp_a")
        #expect(data["profile_id"] as? String == "pf_a")
        #expect(data["url"] as? String == "https://a.example/")
    }

    @Test("load_failed always says whether it was a refusal or a failure")
    func blockedIsAlwaysExplicit() {
        let blocked = AgentEvent.loadFailed(LoadFailedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            url: "https://ads.example/",
            blocked: true
        )).notificationJSON()
        #expect(blocked.contains("\"blocked\":true"))
        #expect(blocked.contains("notifications/crab/load_failed"))

        let failed = AgentEvent.loadFailed(LoadFailedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            url: "https://x.example/",
            code: -2,
            message: "net down",
            blocked: false
        )).notificationJSON()
        #expect(failed.contains("\"blocked\":false"), "a failure must not be inferable only from a missing code")
        #expect(failed.contains("\"code\":-2"))
    }

    @Test("an ids-only event reports appState; one carrying page values reports pageContent")
    func provenanceReflectsContents() {
        let closed = AgentEvent.tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            spaceID: SpaceID(rawValue: "sp_a"),
            profileID: EngineProfileID(rawValue: "pf_a")
        ))
        #expect(closed.provenance == .appState)

        let started = AgentEvent.navigationStarted(NavigationEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            url: "https://x.example/",
            title: ""
        ))
        #expect(started.provenance == .pageContent, "a URL is page-authored, so the event is page content")

        let action = AgentEvent.agentActionCompleted(AgentActionCompletedEvent(
            tool: "click",
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            summary: "clicked the button at (5, 5)"
        ))
        #expect(action.provenance == .pageContent, "the summary names the page's element, so it is page content")

        let title = AgentEvent.titleChanged(TitleChangedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            title: "(3) Inbox"
        ))
        #expect(title.provenance == .pageContent, "a title is whatever the page wrote into <title>")

        let download = AgentEvent.downloadStarted(DownloadStartedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            url: "https://files.example/report.pdf",
            fileName: "report.pdf"
        ))
        #expect(download.provenance == .pageContent,
                "a download carries a page-chosen URL and a name derived from the page's suggestion")
    }

    @Test("title_changed frames as a notification carrying the tab, profile and the page's title")
    func titleChangedFraming() throws {
        let json = AgentEvent.titleChanged(TitleChangedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            title: "(3) Inbox"
        )).notificationJSON()

        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["method"] as? String == "notifications/crab/title_changed")
        #expect(object["id"] == nil, "a notification owes no reply")

        let params = try #require(object["params"] as? [String: Any])
        #expect(params["provenance"] as? String == "pageContent", "the title is the page's words")

        let data = try #require(params["data"] as? [String: Any])
        #expect(data["tab_id"] as? String == "si_a")
        #expect(data["profile_id"] as? String == "pf_a")
        #expect(data["title"] as? String == "(3) Inbox")
    }

    @Test("download_started frames as a notification carrying the source and the file name")
    func downloadStartedFraming() throws {
        let json = AgentEvent.downloadStarted(DownloadStartedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            url: "https://files.example/report.pdf",
            fileName: "report.pdf"
        )).notificationJSON()

        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["method"] as? String == "notifications/crab/download_started")
        #expect(object["id"] == nil, "a notification owes no reply")

        let params = try #require(object["params"] as? [String: Any])
        #expect(params["provenance"] as? String == "pageContent",
                "the address and the file name are page-influenced, so the whole event is page content")

        let data = try #require(params["data"] as? [String: Any])
        #expect(data["tab_id"] as? String == "si_a")
        #expect(data["profile_id"] as? String == "pf_a")
        #expect(data["url"] as? String == "https://files.example/report.pdf")
        #expect(data["file_name"] as? String == "report.pdf")
    }

    @Test("an action-completed event frames as a notification carrying the tool, tab, profile and summary")
    func actionCompletedFraming() throws {
        let json = AgentEvent.agentActionCompleted(AgentActionCompletedEvent(
            tool: "type_text",
            tabID: SidebarItemID(rawValue: "si_a"),
            profileID: EngineProfileID(rawValue: "pf_a"),
            summary: "typed 3 characters into the textbox"
        )).notificationJSON()

        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(object["method"] as? String == "notifications/crab/agent_action_completed")
        #expect(object["id"] == nil, "a notification owes no reply")

        let params = try #require(object["params"] as? [String: Any])
        // The summary is the page's words, so the envelope warns about it the way a tool result does (§11).
        #expect(params["provenance"] as? String == "pageContent")

        let data = try #require(params["data"] as? [String: Any])
        #expect(data["tool"] as? String == "type_text")
        #expect(data["tab_id"] as? String == "si_a")
        #expect(data["profile_id"] as? String == "pf_a")
        #expect(data["summary"] as? String == "typed 3 characters into the textbox")
    }

    @Test("the SSE frame wraps the notification in a data line and ends with a blank line")
    func sseFraming() {
        let frame = AgentEvent.spaceChanged(SpaceChangedEvent(
            windowID: WindowID(rawValue: "ws_a"),
            spaceID: SpaceID(rawValue: "sp_a"),
            profileID: EngineProfileID(rawValue: "pf_a")
        )).sseFrame()
        #expect(frame.hasPrefix("event: message\ndata: "))
        #expect(frame.hasSuffix("\n\n"))
    }

    // MARK: Fan-out

    private func streamPair() -> (stream: HTTPEventStream, peer: Int32) {
        var descriptors: [Int32] = [-1, -1]
        _ = Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors)
        let stream = HTTPEventStream(
            queue: DispatchQueue(label: "crab.test.event-stream"),
            heartbeat: 60,
            maxLifetime: 60
        )
        stream.attach(fd: descriptors[0])
        return (stream, descriptors[1])
    }

    private static func tabClosed(profile: EngineProfileID = .mint(),
                                  tab: String = "si_event") -> AgentEvent {
        .tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: tab),
            spaceID: SpaceID(rawValue: "sp_event"),
            profileID: profile
        ))
    }

    private static func readSome(_ fd: Int32, seconds: TimeInterval = 1) -> String {
        // `SO_RCVTIMEO` is not dependable on these AF_UNIX sockets — it can leave `read` blocked
        // forever, and an assertion about "nothing should arrive" then hangs the whole suite while
        // holding SwiftPM's build lock. `poll` makes the bound explicit.
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(seconds)
        while true {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(remaining * 1000)) > 0 else { break }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                out.append(contentsOf: chunk[0..<count])
                continue
            }
            break
        }
        return String(data: out, encoding: .utf8) ?? ""
    }

    @Test("publish reaches every open stream")
    func publishFansOut() {
        let broadcaster = AgentEventBroadcaster()
        let a = streamPair(); defer { Darwin.close(a.peer) }
        let b = streamPair(); defer { Darwin.close(b.peer) }
        broadcaster.subscribe(sessionID: "ms_1", stream: a.stream)
        broadcaster.subscribe(sessionID: "ms_2", stream: b.stream)
        #expect(broadcaster.openStreamCount == 2)
        #expect(broadcaster.subscribedSessionCount == 2)

        broadcaster.publish(Self.tabClosed())
        #expect(Self.readSome(a.peer).contains("notifications/crab/tab_closed"))
        #expect(Self.readSome(b.peer).contains("notifications/crab/tab_closed"))
    }

    @Test("a targetless publish also reaches a stdio session, in the stdio framing")
    func publishReachesAChannel() throws {
        var descriptors: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let channel = UnixSocketChannel(fd: descriptors[0],
                                        queue: DispatchQueue(label: "crab.test.event-channel"))
        defer { channel.close(); Darwin.close(descriptors[1]) }
        let broadcaster = AgentEventBroadcaster()
        broadcaster.subscribe(sessionID: "as_1", channel: channel)

        broadcaster.publish(Self.tabClosed())
        let received = Self.readSome(descriptors[1])
        #expect(received.contains("notifications/crab/tab_closed"), "a connected stdio session was not told")
        #expect(!received.contains("event: message"), "stdio must not receive SSE's envelope")
        #expect(received.hasSuffix("\n"), "the socket speaks newline-delimited JSON-RPC")
    }

    @Test("targeted delivery reaches one session and never its neighbour, on either transport")
    func targetedDeliveryIsPerSession() throws {
        var descriptors: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let channel = UnixSocketChannel(fd: descriptors[0],
                                        queue: DispatchQueue(label: "crab.test.targeted-channel"))
        defer { channel.close(); Darwin.close(descriptors[1]) }
        let streamed = streamPair(); defer { Darwin.close(streamed.peer) }

        let broadcaster = AgentEventBroadcaster()
        broadcaster.subscribe(sessionID: "as_stdio", channel: channel)
        broadcaster.subscribe(sessionID: "ms_sse", stream: streamed.stream)

        broadcaster.publish(Self.tabClosed(tab: "si_only_stdio"), to: "as_stdio")
        #expect(Self.readSome(descriptors[1]).contains("si_only_stdio"))
        #expect(Self.readSome(streamed.peer, seconds: 0.3) == "",
                "a targeted event must not leak to another connected session")

        broadcaster.publish(Self.tabClosed(tab: "si_only_sse"), to: "ms_sse")
        #expect(Self.readSome(streamed.peer).contains("si_only_sse"))
        #expect(Self.readSome(descriptors[1], seconds: 0.3) == "")
    }

    @Test("ending HTTP sessions closes streams and leaves a connected stdio session subscribed")
    func streamTeardownDoesNotReachStdio() throws {
        var descriptors: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let channel = UnixSocketChannel(fd: descriptors[0],
                                        queue: DispatchQueue(label: "crab.test.teardown-channel"))
        defer { channel.close(); Darwin.close(descriptors[1]) }
        let streamed = streamPair(); defer { Darwin.close(streamed.peer) }
        let broadcaster = AgentEventBroadcaster()
        broadcaster.subscribe(sessionID: "as_stdio", channel: channel)
        broadcaster.subscribe(sessionID: "ms_sse", stream: streamed.stream)

        broadcaster.unsubscribeAllStreams()

        #expect(broadcaster.openStreamCount == 0)
        #expect(broadcaster.subscribedSessionCount == 1, "tier 2 teardown evicted a tier-1 session")
        broadcaster.publish(Self.tabClosed(tab: "si_after_http_stop"))
        #expect(Self.readSome(descriptors[1]).contains("si_after_http_stop"))
        #expect(Self.readSome(streamed.peer) == "", "the stream should have been closed")
    }

    @Test("a person-turn nudge is framed for the session's transport")
    func notificationFramingFollowsTransport() throws {
        var descriptors: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let channel = UnixSocketChannel(fd: descriptors[0],
                                        queue: DispatchQueue(label: "crab.test.notification-channel"))
        defer { channel.close(); Darwin.close(descriptors[1]) }
        let streamed = streamPair(); defer { Darwin.close(streamed.peer) }
        let broadcaster = AgentEventBroadcaster()
        broadcaster.subscribe(sessionID: "as_stdio", channel: channel)
        broadcaster.subscribe(sessionID: "ms_sse", stream: streamed.stream)
        let json = PersonTurnWire.notification(turnID: "pt_1")

        broadcaster.publish(notification: json, to: "as_stdio")
        broadcaster.publish(notification: json, to: "ms_sse")

        let stdioLine = Self.readSome(descriptors[1])
        #expect(stdioLine.contains("\"method\":\"notifications/crab/person_turn\""))
        #expect(!stdioLine.contains("event: message"))
        let sseFrame = Self.readSome(streamed.peer)
        #expect(sseFrame.contains("event: message") && sseFrame.contains("\"pt_1\""))
    }

    @Test("an event published before socket handoff is delivered after attachment")
    func publishBeforeAttachmentIsBuffered() throws {
        var descriptors: [Int32] = [-1, -1]
        try #require(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let stream = HTTPEventStream(queue: DispatchQueue(label: "crab.test.pending-event"),
            heartbeat: 60, maxLifetime: 60)
        defer { stream.close(); Darwin.close(descriptors[1]) }
        let broadcaster = AgentEventBroadcaster()
        broadcaster.subscribe(sessionID: "ms_pending", stream: stream)
        let event = Self.tabClosed()
        let frame = event.sseFrame()

        // This is the exact header/descriptor-handoff window, without a scheduling assumption.
        broadcaster.publish(event)
        stream.attach(fd: descriptors[0])

        let received = try LoopbackHTTPTransportTests.readSSEFrame(fd: descriptors[1])
        #expect(received == frame)
        #expect(broadcaster.openStreamCount == 1)
    }

    @Test("unsubscribe closes the stream and forgets it")
    func unsubscribeCloses() {
        let broadcaster = AgentEventBroadcaster()
        let a = streamPair()
        broadcaster.subscribe(sessionID: "ms_1", stream: a.stream)
        broadcaster.unsubscribe(sessionID: "ms_1")

        #expect(broadcaster.openStreamCount == 0)
        #expect(Self.readSome(a.peer) == "", "the client should see EOF, not a live socket")
        Darwin.close(a.peer)
    }

    /// A session that reopens its stream replaces the old one — and the old stream's own close must not
    /// evict the stream that replaced it. Getting this wrong drops a live subscriber silently, which is
    /// exactly the kind of "worked until it didn't" this codebase keeps finding.
    @Test("replacing a session's stream is identity-checked, so the old close cannot evict the new one")
    func replacementIsIdentityChecked() {
        let broadcaster = AgentEventBroadcaster()
        let old = streamPair(); defer { Darwin.close(old.peer) }
        let fresh = streamPair(); defer { Darwin.close(fresh.peer) }

        broadcaster.subscribe(sessionID: "ms_1", stream: old.stream)
        broadcaster.subscribe(sessionID: "ms_1", stream: fresh.stream)   // closes `old`

        #expect(broadcaster.openStreamCount == 1, "the replaced stream must not have taken the new one with it")
        broadcaster.publish(Self.tabClosed(tab: "si_replacement"))
        #expect(Self.readSome(fresh.peer).contains("si_replacement"), "the live stream must still receive")
    }

    // MARK: Routing (the boundary on the event channel)

    private func makeState(agentTabCount: Int = 0) -> AgentSurfaceState {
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

    @Test("a change in the agent's own profile is published; one in the user's is not")
    func routingIsScopedToTheAgentProfile() throws {
        let state = makeState()
        let agent = try #require(state.workspace.agentProfileID)
        let user = try #require(state.workspace.defaultProfileID)
        #expect(agent != user, "the test assumes the two profiles differ")

        let inAgent = AgentEvent.tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: "si_a"), spaceID: SpaceID(rawValue: "sp_a"), profileID: agent
        ))
        let inUser = AgentEvent.tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: "si_b"), spaceID: SpaceID(rawValue: "sp_u"), profileID: user
        ))

        #expect(AgentSurfaceHost.shouldPublish(inAgent, state: state))
        #expect(!AgentSurfaceHost.shouldPublish(inUser, state: state),
                "the user's changes must not reach the agent — an event channel would be a hole in §6")
    }

    @Test("with no agent profile nothing is published — fail closed, like the tools")
    func routingFailsClosedWithoutAnAgentProfile() {
        var state = makeState()
        state.workspace.profiles.removeAll { $0.isAgentProfile }

        let anyEvent = AgentEvent.tabClosed(TabClosedEvent(
            tabID: SidebarItemID(rawValue: "si_a"),
            spaceID: SpaceID(rawValue: "sp_a"),
            profileID: EngineProfileID(rawValue: "pf_whatever")
        ))
        #expect(!AgentSurfaceHost.shouldPublish(anyEvent, state: state))
    }

    /// An agent must not be told about an action it could not have taken: an `agent_action_completed` for
    /// the user's profile is dropped exactly as a navigation in it would be (§6).
    @Test("an action completed in the agent's profile is published; one in the user's is not")
    func actionRoutingIsScopedToTheAgentProfile() throws {
        let state = makeState()
        let agent = try #require(state.workspace.agentProfileID)
        let user = try #require(state.workspace.defaultProfileID)

        func action(in profile: EngineProfileID) -> AgentEvent {
            .agentActionCompleted(AgentActionCompletedEvent(
                tool: "click",
                tabID: SidebarItemID(rawValue: "si_a"),
                profileID: profile,
                summary: "clicked the button at (5, 5)"
            ))
        }

        #expect(AgentSurfaceHost.shouldPublish(action(in: agent), state: state))
        #expect(!AgentSurfaceHost.shouldPublish(action(in: user), state: state),
                "an agent must not be told about an action it could not have taken")
    }

    /// The two events that landed with their surfaces carry page-authored values, so they are subject to
    /// the same routing rule as everything else: a title or a download in the user's profile is dropped.
    @Test("title_changed and download_started are scoped to the agent's profile like every other event")
    func newEventsAreScopedToTheAgentProfile() throws {
        let state = makeState()
        let agent = try #require(state.workspace.agentProfileID)
        let user = try #require(state.workspace.defaultProfileID)

        func title(in profile: EngineProfileID) -> AgentEvent {
            .titleChanged(TitleChangedEvent(
                tabID: SidebarItemID(rawValue: "si_a"), profileID: profile, title: "T"
            ))
        }
        func download(in profile: EngineProfileID) -> AgentEvent {
            .downloadStarted(DownloadStartedEvent(
                tabID: SidebarItemID(rawValue: "si_a"), profileID: profile,
                url: "https://files.example/x", fileName: "x"
            ))
        }

        #expect(AgentSurfaceHost.shouldPublish(title(in: agent), state: state))
        #expect(!AgentSurfaceHost.shouldPublish(title(in: user), state: state),
                "an agent must not be told when the user's page retitles itself")
        #expect(AgentSurfaceHost.shouldPublish(download(in: agent), state: state))
        #expect(!AgentSurfaceHost.shouldPublish(download(in: user), state: state),
                "an agent must not be told about the user's downloads")
    }

    @Test("the audience is the sessions the registry opened for that profile, not every stream")
    func audienceComesFromTheSessionRegistry() {
        let registry = AgentSessionRegistry()
        let agent = EngineProfileID.mint()
        let other = EngineProfileID.mint()
        _ = registry.open(id: "as_agent", name: "Agent", profileID: agent, startedAt: Date())
        _ = registry.open(id: "as_other", name: "Other", profileID: other, startedAt: Date())

        #expect(registry.openSessionIDs(matching: agent) == ["as_agent"])
        #expect(registry.openSessionIDs(matching: other) == ["as_other"])
        #expect(registry.openSessionIDs(matching: .mint()).isEmpty,
                "a profile with no session must produce no delivery targets")
        registry.close(id: "as_agent")
        #expect(registry.openSessionIDs(matching: agent).isEmpty)
    }
}
