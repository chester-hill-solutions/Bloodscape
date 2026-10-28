import BaseKit
import Foundation

/// A read-only projection of the selected conversation. Delivery evidence never implies that an
/// agent is thinking, that an answer is correct, or that local saving completed an external task.
public struct PersonTaskStatus: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case needsYou, sent, waitingForReply, replyReceived, kept }
    public enum Action: Equatable, Sendable {
        case connect, chooseAgent, writeQuestion, reviewContext, sendRequest, choosePage, newQuestion
        case cancel(String), retry(String), reviewReply(String), reviewSavedWork
        case resumeSavedConversation(String)
    }
    public let kind: Kind
    public let title: String
    public let detail: String
    public let action: Action
    public let actionLabel: String

    public static func project(conversationID: String, turns: [PersonTurn], question: String,
                               context: PersonTurnContext?, sessionID: String?, connectedSessionIDs: Set<String>,
                               requiresConsent: Bool, hasConsent: Bool, isRevision: Bool,
                               isRevisionCurrent: Bool = true, keptAnswerIDs: Set<String>,
                               savedConversations: [PersonConversationSummary] = [],
                               savedConversationIDs: Set<String> = []) -> Self {
        let questionBytes = question.utf8.count
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = turns.filter { $0.conversationID == conversationID }
        if context == nil, questionBytes == 0, !isRevision, selected.isEmpty,
           let saved = savedConversations.filter({ savedConversationIDs.contains($0.id) && !$0.isPrivate })
            .max(by: { $0.updatedAt == $1.updatedAt ? $0.id > $1.id : $0.updatedAt < $1.updatedAt }) {
            return Self(kind: .needsYou, title: "Resume a saved conversation",
                        detail: "“" + saved.title + "” is saved on this Mac. Review its capture and reconnect explicitly before sending.",
                        action: .resumeSavedConversation(saved.id), actionLabel: "Resume saved conversation")
        }
        func draft() -> Self {
            if isRevision && !isRevisionCurrent {
                if let latest = selected.last(where: { $0.state == .answered }) {
                    return Self(kind: .needsYou, title: "Needs you",
                                detail: "A newer reply exists. Your revision instruction is retained. Review the latest reply, then clear this draft when you are ready to choose a new target.",
                                action: .reviewReply(latest.id), actionLabel: "Review latest reply")
                }
                return Self(kind: .needsYou, title: "Needs you",
                            detail: "The revision target is unavailable. Your instruction is retained; clear the draft when you are ready to choose a new target.",
                            action: .writeQuestion, actionLabel: "Review draft")
            }
            guard let context else {
                return Self(kind: .needsYou, title: "Needs you", detail: "Choose an excerpt from the page to start.",
                            action: .choosePage, actionLabel: "Choose page context")
            }
            guard context.text.utf8.count <= 8_192, context.url.utf8.count <= 8_192,
                  (context.elementHandle?.utf8.count ?? 0) <= 512, (context.role?.utf8.count ?? 0) <= 128 else {
                return Self(kind: .needsYou, title: "Needs you", detail: "The captured context exceeds sending limits. Choose a shorter excerpt or page address.",
                            action: .choosePage, actionLabel: "Choose page context")
            }
            if isRevision && !connectedSessionIDs.contains(sessionID ?? "") {
                return Self(kind: .needsYou, title: "Needs you", detail: "The original agent is unavailable. Keep this revision and start a new question for another agent.",
                            action: .newQuestion, actionLabel: "New question")
            }
            guard !connectedSessionIDs.isEmpty else {
                return Self(kind: .needsYou, title: "Needs you", detail: "Connect an agent to continue. Your captured source and draft stay here.",
                            action: .connect, actionLabel: "Connect agent")
            }
            guard let sessionID, connectedSessionIDs.contains(sessionID) else {
                return Self(kind: .needsYou, title: "Needs you", detail: "Choose a connected agent before sending this captured source.",
                            action: .chooseAgent, actionLabel: "Choose agent")
            }
            guard !question.isEmpty, questionBytes <= 4_096 else {
                return Self(kind: .needsYou, title: "Needs you",
                            detail: question.isEmpty ? "Write a question or correction about the captured excerpt." : "Shorten the question to 4,096 UTF-8 bytes before sending.",
                            action: .writeQuestion, actionLabel: question.isEmpty ? "Write question" : "Edit question")
            }
            guard !requiresConsent || hasConsent else {
                return Self(kind: .needsYou, title: "Needs you", detail: "Review the excerpt and confirm sending it and its address to this agent.",
                            action: .reviewContext, actionLabel: "Review context")
            }
            return Self(kind: .needsYou, title: "Ready to send", detail: "Your request is ready. Use Send request below when you are ready.",
                        action: .sendRequest, actionLabel: "Send request")
        }
        // An unfinished instruction is the person's current intent, even when an older reply exists.
        if questionBytes > 0 || isRevision { return draft() }
        guard let latest = selected.last else { return draft() }
        switch latest.state {
        case .pending:
            return Self(kind: .sent, title: "Request sent",
                        detail: "The browser delivered this request over the agent's connection. Waiting for the agent to read it.",
                        action: .cancel(latest.id), actionLabel: "Cancel request")
        case .received:
            return Self(kind: .waitingForReply, title: "Waiting for reply",
                        detail: "The agent received this request. No answer has arrived; current activity is not confirmed.",
                        action: .cancel(latest.id), actionLabel: "Cancel request")
        case .disconnected, .expired, .cancelled:
            let detail: String
            switch latest.state {
            case .disconnected: detail = "The agent disconnected. Review a retry and reconnect explicitly; nothing will resend automatically."
            case .expired: detail = "The request timed out without an answer. Review a retry before sending again."
            default: detail = "The request was cancelled. Review a retry if you want to continue."
            }
            return Self(kind: .needsYou, title: "Needs you", detail: detail,
                        action: .retry(latest.id), actionLabel: "Review retry")
        case .answered:
            guard let answer = latest.answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return Self(kind: .needsYou, title: "Needs you", detail: "This reply has no answer text. Start a new question to continue.",
                            action: .newQuestion, actionLabel: "New question")
            }
            if keptAnswerIDs.contains(latest.id) {
                return Self(kind: .kept, title: "Answer kept",
                            detail: latest.context.isPrivate ? "The reply is kept in this session's work review. Private work stays temporary."
                                : "The reply is in saved work. Open its review record to see the decision.",
                            action: .reviewSavedWork, actionLabel: latest.context.isPrivate ? "Review work" : "Review saved work")
            }
            return Self(kind: .replyReceived, title: "Reply received", detail: "Review the agent's reply and its captured sources.",
                        action: .reviewReply(latest.id), actionLabel: "Review reply")
        }
    }
}
