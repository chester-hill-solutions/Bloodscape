import BaseKit

/// One value per tab: who may act on it, and why.
///
/// The audit (`#8`) found five sources — `agentTabSessions`, `personControlledAgentTabs`,
/// `keptAgentTabs`, `agentTabHandbackNotes` and `cooperation.sharedTabs` — whose interaction was
/// defined nowhere, and four readers that already disagreed about the same tab. This type is the
/// one answer. `BrowserController.tabAuthority(for:)` is the only reader; transitions are the
/// controller's, each with a name.
///
/// A **lent** tab is derived from `CooperationModel.sharedTabs` rather than copied here: that record
/// also carries the origin, generation and fresh-read state that policy validates, and duplicating it
/// would recreate the disagreement this type removes. Everything else is stored in one dictionary.
public struct TabAuthority: Equatable, Sendable {

    public enum State: Equatable, Sendable {
        /// The person's own tab. An agent may read it only if it is lent.
        case personal
        /// The agent's space, but no transport owns it yet. A write claims it; it is the page's tab,
        /// not the shell command's, which is why detach leaves it here.
        case unclaimed
        /// A tab this session opened or claimed by writing. `agentReclaimTabs` closes these on an
        /// explicit end; `agentDetachSession` turns them into ``unclaimed``.
        case agentOwned(sessionID: String)
        /// The person took an agent-space tab back. It survives the session ending and is denied to
        /// the agent until it is handed back.
        case claimedByPerson(sessionID: String?)
        /// The person kept this tab. It survives the session ending, and the agent no longer owns it.
        case kept(sessionID: String?)
        /// The person lent their own tab to a session. The payload mirrors `CooperationModel.SharedTab`.
        case lent(sessionID: String, control: Control, origin: String, needsFreshRead: Bool, handbackNote: String)
    }

    /// Mirrors `CooperationModel.Control` without importing the actor-isolated model.
    public enum Control: String, Equatable, Sendable { case agent, person }

    /// The person's note to deliver on the next handback, for the states that are not lent (a lent
    /// tab keeps its note on the share, where `get_cooperation` already reads it).
    public struct HandbackNote: Equatable, Sendable {
        public var sessionID: String?
        public var text: String

        public init(sessionID: String?, text: String) {
            self.sessionID = sessionID
            self.text = text
        }
    }

    public var state: State
    public var handbackNote: HandbackNote?

    public init(state: State, handbackNote: HandbackNote? = nil) {
        self.state = state
        self.handbackNote = handbackNote
    }

    /// The transport session named by the state, for the states that name one.
    public var sessionID: String? {
        switch state {
        case .agentOwned(let sessionID): sessionID
        case .claimedByPerson(let sessionID): sessionID
        case .kept(let sessionID): sessionID
        case .lent(let sessionID, _, _, _, _): sessionID
        case .personal, .unclaimed: nil
        }
    }

    /// The transport session actually controlling this tab right now, or nil when nobody is.
    public var controllingSessionID: String? {
        switch state {
        case .agentOwned(let sessionID): sessionID
        case .lent(let sessionID, .agent, _, _, _): sessionID
        case .personal, .unclaimed, .claimedByPerson, .kept, .lent(_, .person, _, _, _): nil
        }
    }

    /// Whether the agent is denied here because the person holds it.
    public var isPersonHeld: Bool {
        switch state {
        case .claimedByPerson, .kept: true
        case .lent(_, .person, _, _, _): true
        case .personal, .unclaimed, .agentOwned, .lent(_, .agent, _, _, _): false
        }
    }

    /// Whether the agent currently holds it (whether or not the person lent it).
    public var isAgentHeld: Bool {
        switch state {
        case .agentOwned: true
        case .lent(_, .agent, _, _, _): true
        case .personal, .unclaimed, .claimedByPerson, .kept, .lent(_, .person, _, _, _): false
        }
    }

    /// Whether this tab survives the session that opened it ending.
    public var survivesSessionEnd: Bool {
        switch state {
        case .claimedByPerson, .kept: true
        case .personal, .unclaimed, .agentOwned, .lent: false
        }
    }

    /// The note `get_cooperation` should report, from whichever half holds it.
    public var reportedHandbackNote: String? {
        if case .lent(_, _, _, _, let note) = state, !note.isEmpty { return note }
        return handbackNote?.text
    }
}
