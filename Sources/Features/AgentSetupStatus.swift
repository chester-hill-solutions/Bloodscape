import Foundation

/// Setup progress derives only from observations belonging to the selected live connection.
/// Completion checks request/reply delivery, not an answer's accuracy or continued agent attention.
///
/// Delivery is a property of the connection, so there is no "ask the agent to pick up requests" step:
/// once a session is live the browser holds its channel and will deliver a queued request there. What
/// remains to verify is the answer coming back.
public struct AgentSetupStatus: Sendable, Equatable {
    public enum Phase: String, Sendable, Hashable { case connect, firstReply, verified, disconnected }
    public enum Action: String, Sendable, Hashable { case copyConfiguration, prepareQuestion, continueConversation }
    public struct Step: Identifiable, Sendable, Equatable {
        public enum ID: String, Sendable, Hashable { case connection, delivery, reply }
        public enum State: String, Sendable, Hashable { case complete, current, pending }
        public let id: ID
        public let title: String
        public let state: State
    }

    public let phase: Phase
    public let title: String
    public let detail: String
    public let steps: [Step]
    public let action: Action
    public let actionLabel: String

    public static func project(sessionID: String?, readiness: AgentReadinessSnapshot,
                               hasExistingConversation: Bool) -> Self {
        guard let sessionID, !sessionID.isEmpty, readiness.sessionID == sessionID else {
            return Self(phase: .connect, title: "Connect and choose your agent",
                detail: "Choose your app below, add its browser setup, then select the connection that appears above.",
                steps: progress(.current, .pending, .pending), action: .copyConfiguration,
                actionLabel: "Copy MCP configuration")
        }
        guard readiness.isConnected else {
            return Self(phase: .disconnected, title: "The selected agent disconnected",
                detail: hasExistingConversation ? "Your conversation stays here. Select a live connection before sending another request."
                                                : "Connect your agent again, then choose its live connection.",
                steps: progress(.current, .pending, .pending), action: .copyConfiguration,
                actionLabel: "Copy MCP configuration")
        }
        let acceptedReply = readiness.hasAnswered && readiness.lastAnswerAt?.timeIntervalSince1970.isFinite == true
        if acceptedReply {
            let pulledBefore = readiness.lastPollAt?.timeIntervalSince1970.isFinite == true
            let detail = pulledBefore
                ? "The browser accepted a reply from this connection, and this client has pulled requests before. New answers still depend on your agent."
                : "The browser accepted a reply from this connection. New answers still depend on your agent."
            return Self(phase: .verified, title: "Reply delivery checked on this connection", detail: detail,
                steps: progress(.complete, .complete, .complete),
                action: hasExistingConversation ? .continueConversation : .prepareQuestion,
                actionLabel: hasExistingConversation ? "Continue conversation" : "Prepare a question")
        }
        return Self(phase: .firstReply, title: "Check the first reply",
            detail: hasExistingConversation ? "Requests are delivered over this connection. Review your conversation and wait for its first accepted reply."
                                            : "Prepare a page question, review its captured context and consent, then confirm that a reply reaches the browser.",
            steps: progress(.complete, .complete, .current),
            action: hasExistingConversation ? .continueConversation : .prepareQuestion,
            actionLabel: hasExistingConversation ? "Review conversation" : "Prepare first question")
    }

    private static func progress(_ connection: Step.State, _ delivery: Step.State, _ reply: Step.State) -> [Step] {
        [.init(id: .connection, title: "Connection", state: connection),
         .init(id: .delivery, title: "Request delivery", state: delivery),
         .init(id: .reply, title: "First reply", state: reply)]
    }
}
