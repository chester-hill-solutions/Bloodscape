import BaseKit
import Foundation

/// Fans one already-framed event out to every open `GET /mcp` stream.
///
/// Deliberately dumb, and the dumbness is the design: this type owns *which streams are open* and
/// nothing about policy. The **routing rule** — that a session hears only about its own profile — lives
/// in `AgentSurfaceHost`, where the boundary already is, rather than being re-implemented here where a
/// second copy could drift from the first (`AGENT-SURFACE.md` §6, §12.1: one enforcement point, not
/// two that agree today).
public final class AgentEventBroadcaster: @unchecked Sendable {

    private let lock = NSLock()
    private var streams: [String: HTTPEventStream] = [:]

    /// How many streams are open — so the chrome's indicator is a count of something real.
    var openStreamCount: Int {
        lock.lock(); defer { lock.unlock() }
        return streams.count
    }

    func subscribe(sessionID: String, stream: HTTPEventStream) {
        lock.lock()
        let previous = streams[sessionID]
        streams[sessionID] = stream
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
        previous?.close()
    }

    func unsubscribe(sessionID: String) {
        lock.lock()
        let stream = streams.removeValue(forKey: sessionID)
        lock.unlock()
        stream?.close()
    }

    func unsubscribeAll() {
        lock.lock()
        let all = streams
        streams.removeAll()
        lock.unlock()
        all.values.forEach { $0.close() }
    }

    /// Delivers one framed payload to every open stream. A stream that has died is dropped by its own
    /// close path; nothing here has to notice.
    public func publish(_ frame: String) {
        lock.lock()
        let targets = Array(streams.values)
        lock.unlock()
        for stream in targets { stream.send(frame) }
    }

    private func remove(sessionID: String, if stream: HTTPEventStream) {
        lock.lock()
        if streams[sessionID] === stream { streams.removeValue(forKey: sessionID) }
        lock.unlock()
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
