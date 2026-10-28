import BaseKit
import Foundation
import Observation

/// App-observed evidence about one connection, separate from the client's advertised identity.
public struct AgentReadinessSnapshot: Sendable, Equatable {
    public let sessionID: String?
    public let label: String
    public let detail: String
    public let isConnected: Bool
    public let isListening: Bool
    public let hasAnswered: Bool
    public let lastPollAt: Date?
    public let lastAnswerAt: Date?
}

/// Records the connection and the replies accepted on it.
///
/// **A live connection is a subscription.** The browser holds a delivery channel for every session it
/// has opened — the `crab-mcp` socket for a stdio session, the `GET /mcp` stream for an HTTP one — so a
/// session does not become able to receive requests by polling, and the person is never asked to go
/// back to the agent and tell it to listen. `lastPollAt` therefore records *history* (this client has
/// pulled a turn before), not permission to be considered listening.
///
/// It still never starts an agent, retries a turn, presents UI, or changes focus. A connected client
/// that ignores notifications can miss a request; what the browser can honestly say is that it
/// delivered over the connection, not that the agent attended to it.
@MainActor @Observable
public final class AgentReadinessModel {
    /// How long a queued request waits before the conversation offers the person a recovery path.
    /// It is a *waiting* threshold, not a listening one: nothing here gates delivery.
    public static let waitingWindow: TimeInterval = 30

    private struct Evidence {
        var isConnected = true
        var hasAnswered = false
        var lastPollAt: Date?
        var lastAnswerAt: Date?
    }

    @ObservationIgnored private let clock: @MainActor () -> Date
    private var evidence: [String: Evidence] = [:]

    public init(now: @escaping @MainActor () -> Date = { Date() }) { clock = now }

    public func sessionOpened(_ session: AgentSessionInfo) {
        // Duplicate notifications for a live connection preserve its observations. Reusing a closed
        // session ID is a new connection and must build its own evidence again.
        if evidence[session.id]?.isConnected != true { evidence[session.id] = Evidence() }
    }

    public func sessionClosed(id: String) {
        guard evidence[id] != nil else { return }
        evidence[id]?.isConnected = false
    }

    /// Call only after a successful request pull, including an empty result.
    public func didPoll(sessionID: String) {
        guard evidence[sessionID]?.isConnected == true else { return }
        evidence[sessionID]?.lastPollAt = clock()
    }

    /// Call only after the addressed session's reply has been accepted.
    public func didAnswer(sessionID: String) {
        guard evidence[sessionID]?.isConnected == true else { return }
        evidence[sessionID]?.hasAnswered = true
        evidence[sessionID]?.lastAnswerAt = clock()
    }

    public func status(sessionID: String?, now: Date? = nil) -> AgentReadinessSnapshot {
        let now = now ?? clock()
        guard let sessionID else {
            return AgentReadinessSnapshot(sessionID: nil, label: "No agent selected", detail: "Choose a connected agent to send a request.",
                                          isConnected: false, isListening: false, hasAnswered: false,
                                          lastPollAt: nil, lastAnswerAt: nil)
        }
        guard let entry = evidence[sessionID] else {
            return AgentReadinessSnapshot(sessionID: sessionID, label: "Disconnected", detail: "This agent is not connected.",
                                          isConnected: false, isListening: false, hasAnswered: false,
                                          lastPollAt: nil, lastAnswerAt: nil)
        }
        func bounded(_ date: Date?) -> Date? {
            guard let date, date.timeIntervalSince1970.isFinite else { return nil }
            return min(date, now)
        }
        let lastPoll = bounded(entry.lastPollAt)
        let lastAnswer = bounded(entry.lastAnswerAt)
        // Future-dated history is not evidence of present readiness after a clock rollback. Another
        // successful pull records the current clock; displayed history never reports a future date.
        let label: String
        let detail: String
        if !entry.isConnected {
            label = "Disconnected"
            detail = entry.hasAnswered ? "This agent disconnected. Its earlier replies remain in the conversation."
                                      : "This agent disconnected before an answer was observed."
        } else {
            label = "Listening"
            if entry.hasAnswered {
                detail = "This agent is connected and has answered before. A new reply is not guaranteed."
            } else if lastPoll != nil {
                detail = "This agent is connected and has pulled requests before. The browser delivers over its connection."
            } else {
                detail = "This agent is connected. The browser delivers requests over its connection."
            }
        }
        return AgentReadinessSnapshot(sessionID: sessionID, label: label, detail: detail,
                                      isConnected: entry.isConnected, isListening: entry.isConnected,
                                      hasAnswered: entry.hasAnswered, lastPollAt: lastPoll, lastAnswerAt: lastAnswer)
    }
}
