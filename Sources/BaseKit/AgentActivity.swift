import EngineBridge
import Foundation

// The app's picture of what agents are doing, and how they ask the person for things.
//
// ### Why these types live in `BaseKit`
//
// The direction of the dependency is the whole design. `AGENT-SURFACE.md` §9 makes `AgentSurface`
// **removable** — nothing depends on it — so the app cannot import the surface to learn what an
// agent is doing. The surface therefore *reports into* the app through `AgentActivityReporting`,
// which is declared here, in the module both sides already depend on. `AgentSurface` calls it; the
// product implements it. This is the same inversion the engine seam uses, one layer up.
//
// ### What a person can see, and what an agent can ask
//
// Two halves sit on this contract, and they are deliberately separate values:
//
// - **Observation.** `AgentInFlightAction` is *right now*; `AgentActivityEntry` is *what happened*,
//   in order; `AgentStatusUpdate` is the agent's own words about what it is doing. Together they are
//   the §8 "running activity list" the docs say is owed — "the missing piece is a *surface*, not a
//   store".
// - **Action.** `AgentRequest` is the blocking ask: a question or a permission, which the person
//   answers in the browser and which resolves the agent's paused tool call. This is also the
//   implementation the policy engine's `requireConfirmation` branch has been waiting for, so an
//   approval here is what mints a `SessionGrant` capability.

// MARK: - Observation

/// What became of a tool call, in the vocabulary the audit log already uses.
///
/// Three cases and no fourth: a call was `allowed` and ran, `denied` by policy, or `failed` while
/// running. "Pending" is not here because a call that is still running is not an entry yet — it is
/// an ``AgentInFlightAction``.
public enum AgentActivityOutcome: String, Sendable, Equatable, Codable {
    case allowed
    case denied
    case failed
}

/// One **completed** tool call, as the activity list shows it.
///
/// Everything here is browser state except the tool name, which is the agent's own vocabulary. The
/// target ids are our opaque `SidebarItemID`s, so selecting an entry can reveal the tab it named
/// without the app ever holding a URL or a title from the call.
public struct AgentActivityEntry: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let at: Date
    /// The tool the agent called, e.g. `"click"` — the agent's vocabulary, not a page's.
    public let tool: String
    /// The tabs the call named, for "where" and for revealing it. Empty for calls that name none.
    public let targetItemIDs: [SidebarItemID]
    /// The session the call belonged to.
    public let sessionID: String
    public let outcome: AgentActivityOutcome

    public init(
        id: UUID = UUID(),
        at: Date,
        tool: String,
        targetItemIDs: [SidebarItemID] = [],
        sessionID: String,
        outcome: AgentActivityOutcome
    ) {
        self.id = id
        self.at = at
        self.tool = tool
        self.targetItemIDs = targetItemIDs
        self.sessionID = sessionID
        self.outcome = outcome
    }
}

/// A tool call that is running **right now**.
///
/// This is the thing the app had no representation of at all: a `click` that blocks the agent is, to
/// the app, silence. It is what turns "the agent is connected" into "the agent is clicking Sign in on
/// this tab", which is the difference the session bar exists to show.
public struct AgentInFlightAction: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let tool: String
    public let targetItemIDs: [SidebarItemID]
    public let sessionID: String
    public let startedAt: Date

    public init(
        id: UUID = UUID(),
        tool: String,
        targetItemIDs: [SidebarItemID] = [],
        sessionID: String,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.tool = tool
        self.targetItemIDs = targetItemIDs
        self.sessionID = sessionID
        self.startedAt = startedAt
    }
}

/// An agent's self-declared status — what the `report_activity` tool carries.
///
/// Distinct from an activity *entry*: the entry is what the app observed the agent do, this is what
/// the agent says it is doing. A UI should show both and not confuse them, because the second is
/// agent-authored and must read as a claim rather than as an observation.
public struct AgentStatusUpdate: Sendable, Equatable {
    public let sessionID: String
    public let text: String
    public let at: Date

    public init(sessionID: String, text: String, at: Date = Date()) {
        self.sessionID = sessionID
        self.text = text
        self.at = at
    }
}

/// A connected agent, so the UI can name the session rather than showing a bare id.
public struct AgentSessionInfo: Identifiable, Sendable, Equatable {
    public let id: String
    /// The client's own name, when the transport learned it (`initialize`'s `clientInfo.name`), else
    /// a neutral fallback the surface chose. Never a page-authored string.
    public var name: String
    public var profileID: EngineProfileID
    public var startedAt: Date

    public init(id: String, name: String, profileID: EngineProfileID, startedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.profileID = profileID
        self.startedAt = startedAt
    }
}

// MARK: - Action

/// Whether a request is a question or a permission.
///
/// Two cases because the two answer *differently*: a question is answered with text (or one of its
/// own options), a permission with yes/no, and a yes has a lasting effect — it mints a capability
/// for the session. Collapsing them would make the "yes" ambiguous.
public enum AgentRequestKind: String, Sendable, Equatable, Codable {
    case question
    case permission
}

/// Something the agent is asking the person, which **blocks the tool call** until it is answered.
///
/// This is the same shape `wait_for_navigation` already uses — a tool that holds its connection open
/// and returns evidence — turned around to face the person. The agent's process is paused on it, so
/// the answer is delivered as an ordinary tool result and no polling is needed on either side.
public struct AgentRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let kind: AgentRequestKind
    /// The question, or the reason for a permission. Agent-authored; shown, never executed.
    public let prompt: String
    /// Choices for a question; empty means free text. One of these is returned as the answer.
    public let options: [String]
    /// For a permission request: the ``SessionGrant/Capability`` wire name being asked for.
    public let capability: String?
    /// Why the agent says it needs the capability — shown beside the approve/deny controls.
    public let reason: String?
    public let sessionID: String
    /// The page chat this request belongs to, when the transport had selected one. Optional because
    /// a general question (and every request from a backend without page sessions) has no page.
    public let pageSessionID: PageSessionID?
    /// The tab whose thread this request belongs to. `nil` for a page-less request.
    public let tabID: SidebarItemID?
    public let at: Date

    public init(
        id: UUID = UUID(),
        kind: AgentRequestKind,
        prompt: String,
        options: [String] = [],
        capability: String? = nil,
        reason: String? = nil,
        sessionID: String,
        pageSessionID: PageSessionID? = nil,
        tabID: SidebarItemID? = nil,
        at: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.prompt = prompt
        self.options = options
        self.capability = capability
        self.reason = reason
        self.sessionID = sessionID
        self.pageSessionID = pageSessionID
        self.tabID = tabID
        self.at = at
    }
}

/// The person's answer to an ``AgentRequest``.
///
/// `cancelled` is a real case and not an error: the session can disconnect, or the person can
/// dismiss the card, and in both the agent has to be told "no answer is coming" rather than left
/// waiting forever. The surface maps it to a tool result that says so.
public enum AgentRequestReply: Sendable, Equatable {
    case answer(String)
    case approved
    case denied
    case cancelled
}

// MARK: - The seam

/// The seam from the agent surface into the app's activity model.
///
/// `@MainActor` because every implementation of it is product state. The surface calls these from
/// its own thread and hops, exactly as its blocking reads already do, so an implementation may treat
/// them as ordinary main-actor code.
///
/// Methods with a default no-op body are **optional** to call: a surface that does not know a
/// session's name, or does not replay history, still satisfies the protocol, and the UI degrades to
/// showing less rather than failing.
@MainActor
public protocol AgentActivityReporting: AnyObject {
    /// An agent session connected.
    func agentDidOpenSession(_ session: AgentSessionInfo)

    /// A session disconnected. Its in-flight action and any pending requests are dropped.
    func agentDidCloseSession(id: String)

    /// A tool call began — the "right now" signal.
    func agentDidBegin(_ action: AgentInFlightAction)

    /// A tool call ended, allowed, denied, or failed.
    func agentDidEnd(_ entry: AgentActivityEntry)

    /// The agent declared what it is doing.
    func agentDidReportStatus(_ status: AgentStatusUpdate)

    /// A request that **blocks until the person answers**. Implementations must not block the main
    /// actor: they park the continuation, publish the card, and resume it when the person acts.
    func agentRequests(_ request: AgentRequest) async -> AgentRequestReply

    /// Recent history replayed at connect, from the durable audit log, so a surface opened mid-life
    /// is not empty. Optional.
    func agentDidLoadHistory(_ entries: [AgentActivityEntry])
}

extension AgentActivityReporting {
    public func agentDidOpenSession(_ session: AgentSessionInfo) {}
    public func agentDidCloseSession(id: String) {}
    public func agentDidLoadHistory(_ entries: [AgentActivityEntry]) {}
}
