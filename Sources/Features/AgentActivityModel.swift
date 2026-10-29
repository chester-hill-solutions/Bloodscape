import BaseKit
import Foundation
import Observation

/// The app's live picture of what agents are doing, and how they ask the person for things.
///
/// `BaseKit/AgentActivity.swift` declares the contract and the values; this is the product's
/// implementation of it. It is a separate `@Observable` object rather than more stored properties on
/// `BrowserController` for one reason: everything a connected session produces — the session list, the
/// in-flight call, the ordered log, the status the agent declared, the requests it is blocked on — is
/// one cohesive surface, and keeping it in one object is what lets the controller stay the *window's*
/// driver. The controller conforms to `AgentActivityReporting` by forwarding here (the extension at the
/// bottom of this file), so the composition root still hands the surface one reporter: the controller.
@MainActor
@Observable
public final class AgentActivityModel: AgentActivityReporting {

    /// Connected sessions, oldest first, so "who is connected" is one array rather than a set to sort.
    public private(set) var sessions: [AgentSessionInfo] = []

    /// Names a session announced while it was connected, retained after it leaves.
    ///
    /// A disconnected session can still own closed-tab undo rows. Dropping the name would make those
    /// rows unattributable, so the label outlives the connection even though the live session does not.
    public private(set) var knownSessionNames: [String: String] = [:]

    /// The call each session is running **right now**, keyed by session id.
    ///
    /// One per session, because a session runs one tool call at a time — the surface blocks on each —
    /// so a dictionary is the honest shape and an array would invite a session to appear twice.
    public private(set) var inFlight: [String: AgentInFlightAction] = [:]

    /// Completed calls, oldest first. See ``logLimit`` for why it is bounded.
    public private(set) var log: [AgentActivityEntry] = []

    /// What each session *says* it is doing (the `report_activity` tool), keyed by session id.
    ///
    /// Kept apart from ``log`` deliberately: the log is what the app **observed** the agent do, while
    /// this is agent-authored and must read as a claim rather than as a fact (`AgentStatusUpdate`).
    public private(set) var statuses: [String: AgentStatusUpdate] = [:]

    /// Requests the person has not answered yet, oldest first.
    public private(set) var pendingRequests: [AgentRequest] = []

    /// Whether the person has opened the session bar.
    ///
    /// How many blocking asks are waiting on the person — the only always-on attention signal.
    ///
    /// **Content-free by construction**: a number, never a prompt, title, URL or activity line. Those
    /// stay inside the bar, which the person opens. A pending request increments this and lights the
    /// status-bar dot; it does not open the bar, and the request card is waiting when the person does.
    public var agentAttentionCount: Int { pendingRequests.count }

    /// The status-bar indicator's accessibility label: a count or "Agent connected", nothing else.
    ///
    /// It is derived here, rather than assembled in the view, so a test can prove the always-on strip
    /// cannot carry a session name, a page title, a request prompt or an activity line (D2, D19).
    public var agentAttentionLabel: String {
        if agentAttentionCount == 1 { return "1 agent request waiting" }
        if agentAttentionCount > 1 { return "\(agentAttentionCount) agent requests waiting" }
        return "Agent connected"
    }

    /// The parked reply for each request, keyed by request id.
    ///
    /// This is the whole mechanism of ``agentRequests(_:)``: the continuation is stored here and resumed
    /// exactly once — by ``answer(_:with:)``, ``dismiss(_:)`` or a session close. Nothing blocks the main
    /// actor: parking a continuation *suspends* the calling task and yields the actor, so the UI stays
    /// live while the agent waits for a person.
    private var continuations: [UUID: CheckedContinuation<AgentRequestReply, Never>] = [:]

    /// How many completed calls the log keeps.
    ///
    /// **Bounded on purpose.** The activity list is a *view*, not a store — `AGENT-SURFACE.md` §8's
    /// durable record is the append-only audit log on disk — so this only has to be long enough for a
    /// person to review a run. Two hundred is more than a bar ever shows at once and small enough that a
    /// long-lived browser's memory cannot grow with the number of calls an agent makes.
    public static let logLimit = 200

    public init() {}

    // MARK: Observation (AgentActivityReporting)

    public func agentDidOpenSession(_ session: AgentSessionInfo) {
        // Replace rather than append when the id is already known, so a re-announced session (a
        // reconnecting client) does not appear twice in the bar.
        knownSessionNames[session.id] = session.name
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.append(session)
        }
    }

    public func agentDidCloseSession(id: String) {
        sessions.removeAll { $0.id == id }
        inFlight[id] = nil
        statuses[id] = nil
        // A request the closing session is blocked on can never be answered now, so the agent is told
        // "no answer is coming" rather than left waiting forever — `cancelled` is a real reply for
        // exactly this case. The ids are collected first because `resolve` mutates ``pendingRequests``.
        for requestID in pendingRequests.filter({ $0.sessionID == id }).map(\.id) {
            resolve(requestID, reply: .cancelled)
        }
    }

    public func agentDidBegin(_ action: AgentInFlightAction) {
        inFlight[action.sessionID] = action
    }

    public func agentDidEnd(_ entry: AgentActivityEntry) {
        inFlight[entry.sessionID] = nil
        append(entry)
    }

    public func agentDidReportStatus(_ status: AgentStatusUpdate) {
        statuses[status.sessionID] = status
    }

    public func agentDidLoadHistory(_ entries: [AgentActivityEntry]) {
        guard !entries.isEmpty else { return }
        // Merge rather than replace: history is replayed at connect, and a session that has already been
        // running produces entries before the replay arrives. De-duplication is by id so a replayed entry
        // we already logged is not shown twice, and the sort restores the log's one ordering.
        var seen = Set(log.map(\.id))
        var merged = entries.filter { seen.insert($0.id).inserted } + log
        merged.sort { $0.at < $1.at }
        log = Self.bounded(merged)
    }

    public func agentRequests(_ request: AgentRequest) async -> AgentRequestReply {
        await withCheckedContinuation { continuation in
            pendingRequests.append(request)
            continuations[request.id] = continuation
        }
    }

    // MARK: Action

    /// Answers a request: resumes the parked ``agentRequests(_:)`` call with `reply`.
    ///
    /// Returns whether a reply was actually delivered, so a caller that raced a session close learns it
    /// was too late instead of believing it answered. The continuation is **removed before it is resumed**,
    /// which is what makes a second answer a no-op rather than a crash.
    @discardableResult
    public func answer(_ request: AgentRequest, with reply: AgentRequestReply) -> Bool {
        resolve(request.id, reply: reply)
    }

    /// Dismisses a request: the person declined to answer, which the agent receives as `.cancelled`.
    public func dismiss(_ request: AgentRequest) {
        resolve(request.id, reply: .cancelled)
    }

    @discardableResult
    private func resolve(_ requestID: UUID, reply: AgentRequestReply) -> Bool {
        guard let continuation = continuations.removeValue(forKey: requestID) else { return false }
        pendingRequests.removeAll { $0.id == requestID }
        continuation.resume(returning: reply)
        return true
    }

    private func append(_ entry: AgentActivityEntry) {
        log = Self.bounded(log + [entry])
    }

    private static func bounded(_ entries: [AgentActivityEntry]) -> [AgentActivityEntry] {
        entries.count <= logLimit ? entries : Array(entries.suffix(logLimit))
    }

    // MARK: Convenience for the UI

    /// The most recent in-flight call, or `nil` when no session is acting.
    ///
    /// "Most recent" by `startedAt`, because one call per session is held and the bar shows the one that
    /// is happening now.
    public var mostRecentInFlight: AgentInFlightAction? {
        inFlight.values.max { $0.startedAt < $1.startedAt }
    }

    /// The agent's most recent self-declared status, or `nil`.
    public var latestStatus: AgentStatusUpdate? {
        statuses.values.max { $0.at < $1.at }
    }

    /// Whether any session is acting on `itemID` right now — the "where is it working" question.
    public func isActing(on itemID: SidebarItemID) -> Bool {
        inFlight.values.contains { $0.targetItemIDs.contains(itemID) }
    }
}

// MARK: - BrowserController: the reporter the composition root holds

/// The controller **is** the reporter the agent surface is handed, and it forwards to its model.
///
/// Forwarding rather than exposing `agentActivity` as the reporter keeps one identity in one place: the
/// composition root wires `activityReporter = controller`, and the model stays an implementation detail
/// of the product side of the seam — which is what `AGENT-SURFACE.md` §9's inversion asks for, a thing
/// the product implements rather than an object the surface reaches for.
extension BrowserController: AgentActivityReporting {
    public func agentDidOpenSession(_ session: AgentSessionInfo) {
        agentActivity.agentDidOpenSession(session)
        agentReadiness.sessionOpened(session)
    }

    public func agentDidCloseSession(id: String) {
        agentActivity.agentDidCloseSession(id: id)
        personTurns.disconnect(sessionID: id)
        agentReadiness.sessionClosed(id: id)
    }

    public func agentDidBegin(_ action: AgentInFlightAction) {
        agentActivity.agentDidBegin(action)
    }

    public func agentDidEnd(_ entry: AgentActivityEntry) {
        agentActivity.agentDidEnd(entry)
    }

    public func agentDidReportStatus(_ status: AgentStatusUpdate) {
        agentActivity.agentDidReportStatus(status)
    }

    public func agentDidLoadHistory(_ entries: [AgentActivityEntry]) {
        agentActivity.agentDidLoadHistory(entries)
    }

    public func agentRequests(_ request: AgentRequest) async -> AgentRequestReply {
        await agentActivity.agentRequests(request)
    }
}

// MARK: - The session bar's vocabulary

extension BrowserController {

    /// Answers a pending request — what a request card's Approve / Deny / Send calls.
    @discardableResult
    public func answer(_ request: AgentRequest, with reply: AgentRequestReply) -> Bool {
        agentActivity.answer(request, with: reply)
    }

    /// Dismisses a pending request, telling the agent that no answer is coming.
    public func dismiss(_ request: AgentRequest) {
        agentActivity.dismiss(request)
    }

    /// Whether the agent is acting on `itemID` right now.
    public func isAgentActive(itemID: SidebarItemID) -> Bool {
        agentActivity.isActing(on: itemID)
    }

    /// The one-line answer to "what is the agent doing?", for the session bar.
    ///
    /// The in-flight call wins when there is one, because that is *observed* and happening now; when
    /// nothing is in flight the agent's own last statement is shown, which is the only thing left to
    /// report. `nil` when there is neither, so the bar can say "idle" rather than invent a claim.
    public var currentActivityLine: String? {
        if let action = agentActivity.mostRecentInFlight {
            return activityDescription(for: action)
        }
        return agentActivity.latestStatus?.text
    }

    /// A present-tense description of an in-flight call, naming the tab it targets when there is one.
    public func activityDescription(for action: AgentInFlightAction) -> String {
        let target = action.targetItemIDs.first
            .flatMap { item($0) }
            .map { displayTitle(for: $0) }
        return Self.activityPhrase(tool: action.tool, target: target)
    }

    /// Whether the session bar has anything to show: a connected session or an unanswered request.
    ///
    /// A signal other surfaces can read. It does **not** gate rendering: the agent surface is
    /// person-opened (`BrowserController.isAgentWorkPresented`), so a connected session or a pending
    /// ask cannot put it on screen by itself.
    public var hasAgentSessionBarContent: Bool {
        !agentActivity.sessions.isEmpty || !agentActivity.pendingRequests.isEmpty
    }

    /// How many blocking asks are waiting — the content-free count the status-bar dot carries.
    public var agentAttentionCount: Int {
        agentActivity.agentAttentionCount + personTurns.unreadAnswerIDs.count
    }

    /// The status-bar dot's label: a count or "Agent connected", and nothing else.
    public var agentAttentionLabel: String {
        if personTurns.unreadAnswerIDs.isEmpty { return agentActivity.agentAttentionLabel }
        return "\(agentAttentionCount) agent items waiting"
    }

    /// Whether the always-on indicator should be drawn: a connected session or an unanswered ask.
    public var hasAgentAttention: Bool {
        !agentActivity.sessions.isEmpty || agentAttentionCount > 0
    }

    /// Turns a tool's wire name and a tab title into something a person reads.
    ///
    /// The tool names are the agent's vocabulary (`click`, `type_text`), so this is the one place they
    /// are translated for a person — the strip the mockup draws reads "clicking on 'Getting Started'", not
    /// "click". An unknown tool falls through to its name with underscores spaced, which is more honest
    /// than hiding a call this build has no verb for.
    static func activityPhrase(tool: String, target: String?) -> String {
        let verb: String
        switch tool {
        case "click": verb = "Clicking on"
        case "type_text": verb = "Typing into"
        case "navigate": verb = "Navigating to"
        case "open_tab": verb = "Opening"
        case "close_tab", "archive_tab": verb = "Closing"
        case "reload": verb = "Reloading"
        case "get_page_text", "read_page": verb = "Reading"
        case "screenshot": verb = "Looking at"
        case "pin_tab": verb = "Pinning"
        case "move_tab": verb = "Moving"
        case "scroll": verb = "Scrolling"
        case "press_key": verb = "Pressing a key in"
        case "agent_cursor": verb = "Pointing at"
        default: verb = tool.replacingOccurrences(of: "_", with: " ").capitalized
        }
        guard let target, !target.isEmpty else { return verb }
        return "\(verb) “\(target)”"
    }
}
