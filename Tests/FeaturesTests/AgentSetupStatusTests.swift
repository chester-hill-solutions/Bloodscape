import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import Features

@MainActor
@Suite("Agent setup progress is scoped to observed connection evidence")
struct AgentSetupStatusTests {
    private let date = Date(timeIntervalSince1970: 1_000)
    private func open(_ model: AgentReadinessModel, id: String = "agent-a", name: String = "Agent") {
        model.sessionOpened(.init(id: id, name: name, profileID: .mint(), startedAt: date))
    }
    private func setup(_ model: AgentReadinessModel, id: String? = "agent-a", at date: Date? = nil,
                       existing: Bool = false) -> AgentSetupStatus {
        AgentSetupStatus.project(sessionID: id, readiness: model.status(sessionID: id, now: date ?? self.date),
                                 hasExistingConversation: existing)
    }

    @Test("no selection cannot inherit another connection's completed setup")
    func noSelectionIgnoresCompletedEvidence() {
        let model = AgentReadinessModel(now: { date })
        open(model); model.didPoll(sessionID: "agent-a"); model.didAnswer(sessionID: "agent-a")
        let status = AgentSetupStatus.project(sessionID: nil, readiness: model.status(sessionID: "agent-a", now: date),
                                              hasExistingConversation: true)
        #expect(status.phase == .connect && status.action == .copyConfiguration)
        #expect(!status.steps.contains { $0.state == .complete })
    }

    @Test("observations for a different selected session cannot verify its setup")
    func selectedSessionMismatch() {
        let model = AgentReadinessModel(now: { date })
        open(model); open(model, id: "agent-b")
        model.didPoll(sessionID: "agent-a"); model.didAnswer(sessionID: "agent-a")
        let status = AgentSetupStatus.project(sessionID: "agent-b", readiness: model.status(sessionID: "agent-a", now: date),
                                              hasExistingConversation: true)
        #expect(status.phase == .connect)
        #expect(status.steps.map(\.state) == [.current, .pending, .pending])
        #expect(setup(model, id: "agent-b").phase == .firstReply)
    }

    @Test("a connection completes delivery with nothing for the person to send the agent")
    func connectionCompletesDelivery() {
        let model = AgentReadinessModel(now: { date })
        open(model, name: "Listening — first reply verified")
        let status = setup(model)
        #expect(status.phase == .firstReply && status.action == .prepareQuestion)
        #expect(status.steps.map(\.state) == [.complete, .complete, .current])
        #expect(status.steps.map(\.id) == [.connection, .delivery, .reply])
        #expect(!status.steps.contains { $0.title.lowercased().contains("pickup") })
    }

    @Test("a pull records history and does not change the setup phase")
    func pullIsHistoryOnly() {
        let model = AgentReadinessModel(now: { date })
        open(model); model.didPoll(sessionID: "agent-a")
        let fresh = setup(model)
        #expect(fresh.phase == .firstReply && fresh.action == .prepareQuestion)
        #expect(fresh.actionLabel == "Prepare first question")
        #expect(setup(model, existing: true).action == .continueConversation)
        let later = setup(model, at: date.addingTimeInterval(3_600))
        #expect(later.phase == .firstReply, "an old pull cannot demote a live connection")
    }

    @Test("an accepted reply verifies delivery whether or not a pull was ever observed")
    func verifiedDoesNotPromiseContinuingReadiness() {
        let model = AgentReadinessModel(now: { date })
        open(model); model.didPoll(sessionID: "agent-a"); model.didAnswer(sessionID: "agent-a")
        let verified = setup(model, existing: true)
        #expect(verified.phase == .verified && verified.action == .continueConversation)
        #expect(verified.steps.allSatisfy { $0.state == .complete })
        #expect(verified.title.contains("this connection"))

        let replyOnly = AgentReadinessModel(now: { date })
        open(replyOnly); replyOnly.didAnswer(sessionID: "agent-a")
        let noPull = setup(replyOnly)
        #expect(noPull.phase == .verified && noPull.action == .prepareQuestion)
        #expect(noPull.steps.allSatisfy { $0.state == .complete })
    }

    @Test("a disconnected historical answer cannot leave any readiness step complete")
    func disconnectedHistoryIsNotReadiness() {
        let model = AgentReadinessModel(now: { date })
        open(model); model.didPoll(sessionID: "agent-a"); model.didAnswer(sessionID: "agent-a")
        model.sessionClosed(id: "agent-a")
        #expect(model.status(sessionID: "agent-a", now: date).hasAnswered)
        let status = setup(model, existing: true)
        #expect(status.phase == .disconnected && status.action == .copyConfiguration)
        #expect(!status.steps.contains { $0.state == .complete })
        open(model)
        #expect(setup(model).phase == .firstReply)
    }

    @Test("labels and booleans without observed timestamps cannot complete the reply step")
    func missingEvidenceFailsClosed() {
        let snapshot = AgentReadinessSnapshot(sessionID: "agent-a", label: "Verified", detail: "Listening",
            isConnected: true, isListening: true, hasAnswered: true, lastPollAt: nil, lastAnswerAt: nil)
        let status = AgentSetupStatus.project(sessionID: "agent-a", readiness: snapshot, hasExistingConversation: false)
        #expect(status.phase == .firstReply && status.steps[2].state == .current)
    }
}
