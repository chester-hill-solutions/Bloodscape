import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

@MainActor
@Suite("A live agent connection is a subscription, not a pickup window")
struct AgentReadinessModelTests {
    private let start = Date(timeIntervalSince1970: 1_000)
    private func session(_ id: String = "agent-a") -> AgentSessionInfo {
        AgentSessionInfo(id: id, name: "Listening; already tested", profileID: .mint(), startedAt: start)
    }

    @Test("a live connection is listening, and its name grants nothing else")
    func connectionIsTheSubscription() {
        let model = AgentReadinessModel(now: { start })
        model.sessionOpened(session())
        let status = model.status(sessionID: "agent-a", now: start)
        #expect(status.label == "Listening")
        #expect(status.isConnected && status.isListening && !status.hasAnswered)
        #expect(status.lastPollAt == nil && status.lastAnswerAt == nil)
    }

    @Test("a pull records history; it is not what made the agent reachable")
    func pullIsHistoryNotPermission() {
        let model = AgentReadinessModel(now: { start })
        model.sessionOpened(session())
        model.didPoll(sessionID: "agent-a")
        let pulled = model.status(sessionID: "agent-a", now: start.addingTimeInterval(3_600))
        #expect(pulled.isListening && pulled.lastPollAt == start,
                "a pull older than any window cannot make a live connection stop listening")
    }

    @Test("disconnecting ends listening; a pull cannot resurrect it")
    func disconnectEndsListening() {
        let model = AgentReadinessModel(now: { start })
        model.sessionOpened(session())
        model.didPoll(sessionID: "agent-a")
        model.sessionClosed(id: "agent-a")
        model.didPoll(sessionID: "agent-a")
        let closed = model.status(sessionID: "agent-a", now: start)
        #expect(closed.label == "Disconnected" && !closed.isListening)
    }

    @Test("an answer is history on a connection, not a listening claim of its own")
    func answerDoesNotOutliveTheConnection() {
        var date = start
        let model = AgentReadinessModel(now: { date })
        model.sessionOpened(session())
        date = date.addingTimeInterval(31)
        model.didAnswer(sessionID: "agent-a")
        let answered = model.status(sessionID: "agent-a", now: date)
        #expect(answered.label == "Listening" && answered.isListening && answered.hasAnswered)
        #expect(answered.lastAnswerAt == date)
        model.sessionClosed(id: "agent-a")
        #expect(!model.status(sessionID: "agent-a", now: date).isListening)
    }

    @Test("unknown or disconnected sessions cannot manufacture pickup or answer history")
    func disconnectedEventsAreIgnored() {
        let model = AgentReadinessModel(now: { start })
        model.didPoll(sessionID: "unknown")
        model.didAnswer(sessionID: "unknown")
        #expect(!model.status(sessionID: "unknown", now: start).isConnected)
        model.sessionOpened(session())
        model.sessionClosed(id: "agent-a")
        model.didPoll(sessionID: "agent-a")
        model.didAnswer(sessionID: "agent-a")
        let closed = model.status(sessionID: "agent-a", now: start)
        #expect(closed.label == "Disconnected" && !closed.isListening && !closed.hasAnswered)
        #expect(closed.lastPollAt == nil && closed.lastAnswerAt == nil)
    }

    @Test("disconnect preserves reply history while reconnect starts a new connection's evidence")
    func reconnectCannotInheritHistory() {
        let model = AgentReadinessModel(now: { start })
        model.sessionOpened(session())
        model.didPoll(sessionID: "agent-a")
        model.didAnswer(sessionID: "agent-a")
        model.sessionClosed(id: "agent-a")
        let closed = model.status(sessionID: "agent-a", now: start)
        #expect(!closed.isListening && closed.hasAnswered && closed.lastAnswerAt == start)
        model.sessionOpened(session())
        let reopened = model.status(sessionID: "agent-a", now: start)
        #expect(reopened.label == "Listening" && reopened.isListening)
        #expect(reopened.lastPollAt == nil && !reopened.hasAnswered)
    }

    @Test("duplicate open notifications preserve the live connection's observations")
    func duplicateOpenDoesNotEraseObservedPickup() {
        let model = AgentReadinessModel(now: { start })
        model.sessionOpened(session())
        model.didPoll(sessionID: "agent-a")
        model.didAnswer(sessionID: "agent-a")
        model.sessionOpened(session())
        let status = model.status(sessionID: "agent-a", now: start)
        #expect(status.isListening && status.hasAnswered)
    }

    @Test("future timestamps are clamped for display and never reported as present history")
    func futureDatesAreClamped() {
        var date = start.addingTimeInterval(3_600)
        let model = AgentReadinessModel(now: { date })
        model.sessionOpened(session())
        model.didPoll(sessionID: "agent-a")
        model.didAnswer(sessionID: "agent-a")
        let rolledBack = model.status(sessionID: "agent-a", now: start)
        #expect(rolledBack.lastPollAt == start && rolledBack.lastAnswerAt == start)
        #expect(rolledBack.isListening && rolledBack.hasAnswered,
                "a clock rollback cannot unmake a live connection")
    }

    @Test("a missing recipient has no connection or delivery claim")
    func noRecipient() {
        let model = AgentReadinessModel(now: { start })
        let status = model.status(sessionID: nil, now: start)
        #expect(status.label == "No agent selected")
        #expect(!status.isConnected && !status.isListening && !status.hasAnswered)
        #expect(status.lastPollAt == nil && status.lastAnswerAt == nil)
    }
}
