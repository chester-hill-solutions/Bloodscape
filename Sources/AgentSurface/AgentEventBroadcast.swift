import BaseKit
import Foundation

/// Fans one event out to the sessions that are **connected**, whatever transport they arrived on.
///
/// The table is keyed by session id and holds the session's *delivery channel*: an open `GET /mcp`
/// stream for a tier-2 client, or the connected `crab-mcp` socket for a tier-1 client. Connection and
/// subscription are therefore the same fact — a client that has `initialize`d has somewhere to receive
/// events, and nothing has to be asked to "start listening" afterwards.
///
/// Deliberately dumb, and the dumbness is the design: this type owns *which channels are open* and
/// nothing about policy. The **routing rule** — that a session hears only about its own profile — lives
/// in `AgentSurfaceHost`, where the boundary already is, rather than being re-implemented here where a
/// second copy could drift from the first (`AGENT-SURFACE.md` §6, §12.1: one enforcement point, not
/// two that agree today).
public final class AgentEventBroadcaster: @unchecked Sendable {

    /// Where one session's events go. The two are framed differently — SSE needs its `event:`/`data:`
    /// envelope, a stdio socket wants one JSON-RPC line — so the broadcaster widens for the transport
    /// rather than making every caller remember which shape a given session speaks.
    private enum Sink {
        case stream(HTTPEventStream)
        case channel(UnixSocketChannel)
    }

    private let lock = NSLock()
    private var sinks: [String: Sink] = [:]

    /// How many `GET /mcp` streams are open — so the chrome's indicator is a count of something real.
    var openStreamCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sinks.values.reduce(into: 0) { count, sink in
            if case .stream = sink { count += 1 }
        }
    }

    /// How many sessions have a live delivery channel, on any transport.
    var subscribedSessionCount: Int {
        lock.lock(); defer { lock.unlock() }
        return sinks.count
    }

    // MARK: Subscription

    func subscribe(sessionID: String, stream: HTTPEventStream) {
        lock.lock()
        let previous = sinks[sessionID]
        sinks[sessionID] = .stream(stream)
        lock.unlock()

        // Identity-checked on purpose. A session that reopens its stream replaces the old one, and the
        // old stream's close must not remove the *new* one from the table — a stale-vs-new confusion
        // that would silently drop a live subscriber. `weak` breaks the stream→onClose→stream cycle.
        stream.onClose = { [weak self, weak stream] in
            guard let self, let stream else { return }
            self.remove(sessionID: sessionID, if: stream)
        }
        // Closes the stream it replaced, after the swap, so its own `onClose` finds itself no longer
        // the current one and leaves the new subscription alone.
        if case .stream(let replaced) = previous, replaced !== stream {
            replaced.close()
        }
    }

    /// Registers the socket a stdio session is already speaking on.
    ///
    /// No `onClose` is installed here: a channel has exactly one close hook, and the host already owns
    /// it to end the session and refuse the next client correctly. Subscription follows the session's
    /// lifetime — `unsubscribe(sessionID:)` on the way out — rather than competing for that hook.
    func subscribe(sessionID: String, channel: UnixSocketChannel) {
        lock.lock()
        let previous = sinks[sessionID]
        sinks[sessionID] = .channel(channel)
        lock.unlock()

        // A channel cannot replace a *different* live session's channel on the same id, but the
        // replace-and-close rule is kept for symmetry: whatever used to answer this id is not current.
        if case .stream(let replaced) = previous {
            replaced.close()
        }
    }

    func unsubscribe(sessionID: String) {
        lock.lock()
        let sink = sinks.removeValue(forKey: sessionID)
        lock.unlock()
        closeIfStream(sink)
    }

    /// Forgets every **stream** subscription, leaving connected stdio sessions alone.
    ///
    /// The HTTP listener owns its streams and must be able to end them without reaching into a socket
    /// it does not own: stopping tier 2 while a tier-1 session is connected is a supported state, and
    /// delivery on that socket must survive it.
    func unsubscribeAllStreams() {
        lock.lock()
        var removed: [HTTPEventStream] = []
        for (sessionID, sink) in sinks {
            if case .stream(let stream) = sink {
                removed.append(stream)
                sinks.removeValue(forKey: sessionID)
            }
        }
        lock.unlock()
        removed.forEach { $0.close() }
    }

    func unsubscribeAll() {
        lock.lock()
        let all = sinks
        sinks.removeAll()
        lock.unlock()
        all.values.forEach(closeIfStream)
    }

    private func remove(sessionID: String, if stream: HTTPEventStream) {
        lock.lock()
        if case .stream(let current) = sinks[sessionID], current === stream {
            sinks.removeValue(forKey: sessionID)
        }
        lock.unlock()
    }

    /// Only a stream is closed here. A stdio channel belongs to the host's connection lifecycle; this
    /// table must never tear down a socket it does not own.
    private func closeIfStream(_ sink: Sink?) {
        if case .stream(let stream) = sink { stream.close() }
    }

    // MARK: Delivery

    /// Delivers one event to every connected session, framed for that session's transport.
    ///
    /// Internal on purpose: the host is the thing that decides *which* sessions may hear an event
    /// (profile scoping). A public fan-out would be an invitation to skip that decision.
    func publish(_ event: AgentEvent) {
        lock.lock()
        let targets = Array(sinks.values)
        lock.unlock()
        for sink in targets { send(event, to: sink) }
    }

    /// Delivers one event to one named session.
    func publish(_ event: AgentEvent, to sessionID: String) {
        lock.lock()
        let sink = sinks[sessionID]
        lock.unlock()
        if let sink { send(event, to: sink) }
    }

    /// Delivers one already-encoded JSON-RPC notification to one named session.
    ///
    /// Person turns are not `AgentEvent`s — they are addressed to a single session and carry only a
    /// turn id — but they travel the same channels, so they get the same per-transport framing here
    /// rather than a second copy of "stdio or SSE?" at the call site.
    func publish(notification: String, to sessionID: String) {
        lock.lock()
        let sink = sinks[sessionID]
        lock.unlock()
        switch sink {
        case .stream(let stream):
            stream.send("event: message\ndata: \(notification)\n\n")
        case .channel(let channel):
            channel.send(notification)
        case nil:
            break
        }
    }

    private func send(_ event: AgentEvent, to sink: Sink) {
        switch sink {
        case .stream(let stream):
            stream.send(event.sseFrame())
        case .channel(let channel):
            // One JSON-RPC notification per line: the stdio shape, not SSE's.
            channel.send(event.notificationJSON())
        }
    }
}

// MARK: - Framing

extension AgentEvent {
    /// The SSE frame this event travels in.
    ///
    /// One JSON-RPC **notification** — no `id`, so no reply is owed — inside a `data:` line, which is
    /// the framing MCP's HTTP+SSE shape uses. The method is namespaced under `notifications/crab/` so a
    /// client cannot confuse it with a protocol notification or with another server's event.
    func sseFrame() -> String {
        "event: message\ndata: \(notificationJSON())\n\n"
    }

    /// The notification as JSON, with every id a **string**.
    ///
    /// Written out here rather than encoded from the payload types on purpose. The payload's id types
    /// (`SpaceID`, `WindowID`, …) carry a synthesised `Codable` for *workspace persistence*, which
    /// produces `{"rawValue": "sp_a"}` — a persistence detail, not a wire contract, and a client should
    /// read `"space_id": "sp_a"`. §9 puts the framing in `AgentSurface`, so the wire shape lives here
    /// where it can be a decision rather than whatever the encoder happens to emit.
    ///
    /// `params` carries the event's own fields plus its `provenance`, because a client that reads only
    /// the payload must still be told that a title or a URL is a page's words and not an instruction
    /// (`AGENT-SURFACE.md` §5, §11) — the same reason a tool result carries it.
    func notificationJSON() -> String {
        var data: [String: Any] = [:]
        switch self {
        case .tabCreated(let event):
            data["tab_id"] = event.tabID.rawValue
            data["space_id"] = event.spaceID.rawValue
            data["profile_id"] = event.profileID.rawValue
            if let url = event.url { data["url"] = url }
            data["title"] = event.title
        case .tabClosed(let event):
            data["tab_id"] = event.tabID.rawValue
            data["space_id"] = event.spaceID.rawValue
            data["profile_id"] = event.profileID.rawValue
        case .navigationStarted(let event), .navigationFinished(let event):
            data["tab_id"] = event.tabID.rawValue
            data["profile_id"] = event.profileID.rawValue
            if let url = event.url { data["url"] = url }
            data["title"] = event.title
        case .loadFailed(let event):
            data["tab_id"] = event.tabID.rawValue
            data["profile_id"] = event.profileID.rawValue
            data["url"] = event.url
            // Always present, and always explicit: `blocked` is the distinction §5 insists on, and a
            // client must never have to infer it from a missing `code`.
            data["blocked"] = event.blocked
            if let code = event.code { data["code"] = code }
            if let message = event.message { data["message"] = message }
        case .titleChanged(let event):
            data["tab_id"] = event.tabID.rawValue
            data["profile_id"] = event.profileID.rawValue
            // Always present, empty included: "the page has no title now" is a fact, and a client that
            // renders titles needs the absence as much as the value.
            data["title"] = event.title
        case .downloadStarted(let event):
            data["tab_id"] = event.tabID.rawValue
            data["profile_id"] = event.profileID.rawValue
            if let url = event.url { data["url"] = url }
            data["file_name"] = event.fileName
        case .spaceChanged(let event):
            data["window_id"] = event.windowID.rawValue
            data["space_id"] = event.spaceID.rawValue
            data["profile_id"] = event.profileID.rawValue
        case .agentActionCompleted(let event):
            data["tool"] = event.tool
            data["tab_id"] = event.tabID.rawValue
            data["profile_id"] = event.profileID.rawValue
            // The summary rides beside the provenance, exactly as a tool result's page-authored fields do:
            // a client reading only `data` still sees it, and the `params.provenance` in the envelope tells
            // it that the summary is the page's words (`AGENT-SURFACE.md` §11).
            data["summary"] = event.summary
        }

        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "method": "notifications/crab/\(name)",
            "params": ["provenance": provenance.rawValue, "data": data],
        ]
        guard let bytes = try? JSONSerialization.data(
            withJSONObject: envelope,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ) else { return "{}" }
        return String(data: bytes, encoding: .utf8) ?? "{}"
    }
}
