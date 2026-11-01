import Foundation

/// What the chrome needs from the agent surface, expressed where the chrome can see it.
///
/// The dependency runs **this** way on purpose. `AGENT-SURFACE.md` §9 makes `AgentSurface` a leaf
/// that nothing depends on — "the surface depends on the state model, nothing more" — so the window
/// cannot name `AgentSurfaceHost`. The obvious alternative, letting the feature module import the
/// surface module, would invert that and drag a tool-serving type into the window's dependency
/// graph, at which point the leaf property is gone and no check would notice.
///
/// A protocol in `BaseKit` is the seam. The surface conforms to it; the chrome holds it; neither
/// learns about the other. `BaseKit` is the right home because both sides already depend on it, so
/// this adds no edge to the graph that was not there.
public protocol AgentSurfaceControlling: AnyObject, Sendable {
    /// The current tier-2 state, for an indicator that is a fact rather than a guess.
    var agentHTTPStatus: AgentHTTPStatusSnapshot { get }

    /// The current CDP attachment state. Measured from the kernel TCP table; `detection` is
    /// `unavailable` rather than a false zero when it cannot be read.
    var cdpStatus: CDPAttachmentSnapshot { get }

    /// Called whenever that state changes — up, down, a token minted or revoked, a session opened or
    /// closed. Set by whoever renders it.
    var onStatusChange: (@Sendable () -> Void)? { get set }

    /// Brings the listener up. Idempotent.
    func startAgentHTTP()

    /// The kill switch: ends every live session, stops accepting, and revokes the token. Returns how
    /// many sessions were ended.
    @discardableResult
    func stopAgentHTTP() -> Int

    /// Ends every live session without stopping the listener.
    @discardableResult
    func disconnectAllAgentClients() -> Int

    /// Ends one stdio client by its transport session id, leaving the others attached. `false` means
    /// no such client was connected.
    @discardableResult
    func disconnectAgentClient(sessionID: String) -> Bool

    /// Records a person-initiated share, removal or navigation invalidation of a page snapshot.
    /// Implementations must keep the ids and the action, never the page text.
    func recordPageContextEvent(
        pageSessionID: PageSessionID,
        sourceTabID: SidebarItemID,
        action: PageContextAuditAction,
        allowed: Bool
    )
}

/// A snapshot of the tier-2 listener's state.
///
/// A value, deliberately: the UI copies it, so it cannot render a half-updated view of a listener
/// that is being switched off underneath it.
public struct AgentHTTPStatusSnapshot: Sendable, Equatable {
    /// Whether the listener is *meant* to be running. Distinct from `isListening`, because a bind
    /// can fail — and "you asked for it and it did not come up" is a state the user must be able to
    /// tell from "it is off".
    public var isEnabled: Bool
    public var isListening: Bool
    /// The bound port, or `0`.
    public var port: Int
    public var sessionCount: Int
    /// The token, for the single reveal. `nil` when there is nothing to show.
    public var tokenHex: String?

    public init(isEnabled: Bool, isListening: Bool, port: Int, sessionCount: Int, tokenHex: String?) {
        self.isEnabled = isEnabled
        self.isListening = isListening
        self.port = port
        self.sessionCount = sessionCount
        self.tokenHex = tokenHex
    }

    /// What the indicator says is happening, in one place, so the status bar and the settings panel
    /// cannot describe the same listener differently.
    public var stateDescription: String {
        guard isEnabled else { return "Agent access off" }
        if isListening {
            return sessionCount == 0
                ? "Agent access on 127.0.0.1:\(port)"
                : "Agent access on 127.0.0.1:\(port) — \(sessionCount) connected"
        }
        return "Agent access could not start"
    }
}
