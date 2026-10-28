import BaseKit
import EngineBridge
@testable import Features
import Foundation
import Testing

@Suite("Current task status follows selected conversation evidence")
struct PersonTaskStatusTests {
    private func context(isPrivate: Bool = false) -> PersonTurnContext {
        .init(kind: .selection, tabID: .mint(), documentVersion: 1, url: "https://captured.example/page",
              text: "Captured source", isPrivate: isPrivate)
    }

    private func turn(_ state: PersonTurn.State, id: String = "request", conversation: String = "selected",
                      isPrivate: Bool = false, answer: String? = nil) -> PersonTurn {
        .init(id: id, conversationID: conversation, sessionID: "agent", question: "Explain this excerpt",
              context: context(isPrivate: isPrivate), state: state, answer: answer)
    }

    private func status(_ turns: [PersonTurn] = [], question: String = "", session: String? = "agent",
                        connected: Set<String> = ["agent"], consent: Bool = false, revision: Bool = false,
                        kept: Set<String> = [], hasContext: Bool = true) -> PersonTaskStatus {
        .project(conversationID: "selected", turns: turns, question: question,
                 context: hasContext ? context() : nil, sessionID: session, connectedSessionIDs: connected,
                 requiresConsent: true, hasConsent: consent, isRevision: revision, keptAnswerIDs: kept)
    }

    @Test("another conversation's reply or queued request cannot change the selected task")
    func foreignConversationDoesNotLeakIntoStatus() {
        let result = status([turn(.answered, conversation: "other", answer: "Background answer"),
                             turn(.pending, id: "foreign", conversation: "other")])
        #expect(result.kind == .needsYou && result.action == .writeQuestion)
    }

    @Test("a sent request shows delivery as a fact rather than inferring agent activity")
    func pendingIsNotWorking() {
        let result = status([turn(.pending)])
        #expect(result.kind == .sent)
        #expect(result.action == .cancel("request"))
        #expect(result.detail.contains("delivered") && result.detail.contains("Waiting"))
    }

    @Test("received requests show the delivery fact and explicitly leave current activity unconfirmed")
    func receivedIsEvidenceOfPickupOnly() {
        let result = status([turn(.received)])
        #expect(result.kind == .waitingForReply && result.action == .cancel("request"))
        #expect(result.detail.contains("received this request") && result.detail.contains("not confirmed"))
    }

    @Test("disconnected, expired and cancelled requests require a person-reviewed retry")
    func terminalRequestsNeedPersonAction() {
        for state in [PersonTurn.State.disconnected, .expired, .cancelled] {
            let result = status([turn(state)], connected: [])
            #expect(result.kind == .needsYou && result.action == .retry("request"))
        }
    }

    @Test("an unfinished instruction takes precedence over an earlier answer")
    func currentDraftRemainsTheNextTask() {
        let result = status([turn(.answered, answer: "Earlier reply")], question: "A correction")
        #expect(result.kind == .needsYou && result.action == .reviewContext)
        #expect(status([turn(.answered, answer: "Earlier reply")], question: "   ").action == .writeQuestion)
    }

    @Test("setup, recipient selection and disconnected revisions offer their specific next action")
    func missingRecipientAndRevisionRecovery() {
        #expect(status(question: "Question", connected: []).action == .connect)
        #expect(status(question: "Question", session: nil).action == .chooseAgent)
        #expect(status(question: "A passage instruction", session: "old", connected: ["new"], revision: true)
            .action == .newQuestion)
        #expect(status(hasContext: false).action == .choosePage)
    }

    @Test("sending becomes the next action only after explicit context consent")
    func consentIsNotBypassedByStatus() {
        #expect(status(question: "Question").action == .reviewContext)
        #expect(status(question: "Question", consent: true).action == .sendRequest)
        #expect(status(question: "", consent: true).action == .writeQuestion)
    }

    @Test("canonical request order wins over an older answer that arrived more recently")
    func lateOlderAnswerDoesNotHideNewerPendingRequest() {
        var older = turn(.answered, id: "older", answer: "Arrived late")
        var newer = turn(.pending, id: "newer")
        older.createdAt = Date(timeIntervalSince1970: 1)
        older.updatedAt = Date(timeIntervalSince1970: 100)
        newer.createdAt = Date(timeIntervalSince1970: 2)
        newer.updatedAt = Date(timeIntervalSince1970: 2)
        #expect(status([older, newer]).kind == .sent)
    }

    @Test("answers remain reviewable offline and kept replies do not imply an approval decision")
    func answerAndWorkReviewAreSeparate() {
        let answer = turn(.answered, answer: "Agent claim")
        let received = status([answer], connected: [])
        #expect(received.kind == .replyReceived && received.action == .reviewReply("request"))
        let kept = status([answer], connected: [], kept: [answer.id])
        #expect(kept.kind == .kept && kept.action == .reviewSavedWork)
        #expect(kept.detail.contains("see the decision"))
        let privateAnswer = turn(.answered, isPrivate: true, answer: "Private claim")
        let temporary = status([privateAnswer], kept: [privateAnswer.id])
        #expect(temporary.kind == .kept && temporary.detail.contains("temporary"))
        #expect(temporary.actionLabel == "Review work")
    }

    @Test("missing answer text cannot produce a ready-to-review state")
    func absentReplyIsNotReady() {
        #expect(status([turn(.answered)]).kind == .needsYou)
        #expect(status([turn(.answered)]).action == .newQuestion)
    }

    @Test("oversized Unicode questions and captured context do not claim to be sendable")
    func sendingBoundsRemainVisible() {
        #expect(status(question: String(repeating: "🦀", count: 1_025), consent: true).action == .writeQuestion)
        var oversized = context()
        oversized.text = String(repeating: "x", count: 8_193)
        let result = PersonTaskStatus.project(conversationID: "selected", turns: [], question: "Question",
            context: oversized, sessionID: "agent", connectedSessionIDs: ["agent"], requiresConsent: true,
            hasConsent: true, isRevision: false, keptAnswerIDs: [])
        #expect(result.kind == .needsYou && result.action == .choosePage)
    }

    private func savedSummary(_ id: String, time: TimeInterval, isPrivate: Bool = false) -> PersonConversationSummary {
        .init(id: id, title: id, sourceURL: "https://captured.example/" + id, isPrivate: isPrivate,
              pendingCount: 0, unreadCount: 0, hasDraft: true, updatedAt: Date(timeIntervalSince1970: time))
    }

    @Test("blank startup offers the most recently updated saved conversation without selecting it")
    func explicitSavedConversationResume() {
        let summaries = [savedSummary("old", time: 1), savedSummary("latest", time: 10),
                         savedSummary("unsaved", time: 20), savedSummary("private", time: 30, isPrivate: true)]
        let result = PersonTaskStatus.project(conversationID: "blank", turns: [], question: "", context: nil,
            sessionID: nil, connectedSessionIDs: [], requiresConsent: false, hasConsent: false,
            isRevision: false, keptAnswerIDs: [], savedConversations: summaries,
            savedConversationIDs: ["old", "latest", "private"])
        #expect(result.kind == .needsYou && result.action == .resumeSavedConversation("latest"))
        #expect(result.detail.contains("reconnect explicitly"))
    }

    @Test("saved history cannot displace a current draft and an empty archive still asks for context")
    func resumeDoesNotOverridePersonIntent() {
        let active = PersonTaskStatus.project(conversationID: "selected", turns: [], question: "My current draft",
            context: context(), sessionID: "agent", connectedSessionIDs: ["agent"], requiresConsent: true,
            hasConsent: false, isRevision: false, keptAnswerIDs: [],
            savedConversations: [savedSummary("saved", time: 10)], savedConversationIDs: ["saved"])
        #expect(active.action == .reviewContext)
        #expect(status(hasContext: false).action == .choosePage)
    }

    @Test("a stale revision requires reviewing the latest selected reply before sending or reconnecting")
    func staleRevisionNeverClaimsReadiness() {
        let replies = [turn(.answered, id: "original", answer: "Earlier answer"),
                       turn(.answered, id: "latest", answer: "Newer answer"),
                       turn(.answered, id: "foreign", conversation: "other", answer: "Another conversation")]
        let connections: [Set<String>] = [["agent"], []]
        for connected in connections {
            let result = PersonTaskStatus.project(conversationID: "selected", turns: replies,
                question: "Keep this precise correction", context: context(), sessionID: "agent",
                connectedSessionIDs: connected, requiresConsent: true, hasConsent: true,
                isRevision: true, isRevisionCurrent: false, keptAnswerIDs: [])
            #expect(result.kind == .needsYou && result.action == .reviewReply("latest"))
            #expect(result.actionLabel == "Review latest reply" && result.detail.contains("instruction is retained"))
        }
    }
}
