import Foundation

/// What the agent surface needs in order to **change** the browser, expressed where the surface can
/// see it.
///
/// The same seam as `AgentSurfaceControlling`, and for the same reason: `AGENT-SURFACE.md` §9 makes
/// `AgentSurface` a leaf, so it cannot name `BrowserController`, and letting `Features` into the
/// surface's dependency graph would put a tool-serving module inside the window.
///
/// **Every method here is the operation the menu already performs** (§2, "one registry, many
/// surfaces"). The conformance calls the controller's own mutation methods, so an agent's `close_tab`
/// and a human's ⌘W go down one code path — which is what makes undo, persistence and the
/// last-pane rule apply to both without being reimplemented. A second mutation path is how the two
/// drift apart, and the drift shows up as an agent that can do something the menu cannot.
///
/// `@MainActor` because the model is main-actor state: a caller on another queue hops to the main
/// actor, exactly as the read-only tools already do to read state.
@MainActor
public protocol AgentActionPerforming: AnyObject {

    /// Opens a tab, optionally at a URL and in a chosen space, and returns the new item's id so the
    /// caller can act on it.
    ///
    /// `spaceID` defaults to the active space. It is an explicit parameter because the tool advertises
    /// `space_id`, and an advertised argument the implementation ignores is the exact class of lie this
    /// codebase keeps finding — `OpenTabEdit` already carried a space, so honouring it was cheaper than
    /// removing it.
    ///
    /// There is deliberately **no tier argument**: opening into Favourites or Pinned is what
    /// `agentMoveTab` is for, and two ways to set a tier is how they drift.
    @discardableResult
    func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID

    /// Records that `sessionID` opened `itemID`, so the tab can be **reclaimed** when that session
    /// ends (`AGENT-SURFACE.md` §8).
    ///
    /// The attribution is in-memory in the product, and that is the correct lifetime: a session does
    /// not survive a relaunch, so an id persisted across one would name a session that can never
    /// return. Reclaiming is therefore a lifecycle step for the *connection*, not a property of the
    /// tab.
    func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String)

    /// Closes every tab `sessionID` opened — through the same close path a person uses, so the tab is
    /// archived and the close is undoable rather than destroyed.
    ///
    /// This is the §8 "reclaim": an agent that opened a dozen tabs must not leave them as strays on
    /// the person's screen after it disconnects. A tab a person deliberately kept can be restored from
    /// the archive; nothing is silently lost.
    func agentReclaimTabs(sessionID: String)

    /// Navigates an existing item to a URL.
    func agentNavigate(itemID: SidebarItemID, to url: URL) throws

    /// Closes a tab by **archiving** it, which is reversible — and that is the reason an agent's
    /// close needs no confirmation prompt: §12's L3 is for the irreversible, and this is not.
    func agentCloseTab(itemID: SidebarItemID) throws

    /// Sets pinned state explicitly.
    ///
    /// **Idempotent, unlike the menu's Pin/Unpin toggle** — and the asymmetry is deliberate. A person
    /// can see which way a toggle will go; an agent cannot, so a tool that flipped a state it could
    /// not read would make the same call mean two different things across two runs.
    func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws

    /// Moves a tab to a tier. One edit, one undo entry.
    func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws
}

/// Why an action could not be performed.
///
/// Typed, and separate from `ToolCallError` (which lives in `AgentSurface`), because this is the
/// vocabulary of the *model* — the surface maps it to whatever it tells a caller.
public enum AgentActionError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSuchItem(SidebarItemID)
    /// A tab exists in the model but is open in no pane of its own space, so there is nothing to close.
    ///
    /// This is now a genuinely odd state rather than the common one: the close path resolves a tab's
    /// pane in the **tab's own space**, so an agent's tabs (which live in a space nothing displays) are
    /// closable. It remains as the honest answer for an item the model holds without a pane — saying so
    /// beats a silent no-op that looks like success.
    case notOpenInPane(SidebarItemID)
    /// The product rule from `Workspace.canClosePane`: a window keeps something to show.
    case lastTab
    case noActiveSpace
    case noSuchSpace(SpaceID)
    /// The workspace has no agent space, so there is nowhere of the agent's own to open a tab.
    case noAgentSpace
    /// A `space_id` naming a space outside the agent's own profile. Refused rather than honoured — see
    /// `BrowserController.agentOpenTab`: a tab in the user's space would be a tab in the user's profile.
    case foreignSpace(SpaceID)
    /// A tab (or other item) that lives in **someone else's** space — in practice, the user's.
    ///
    /// `act:tabs(own)`'s `(own)` is the safety property the grant is named for, and until this case
    /// existed nothing enforced it: every verb but `open_tab` checked only that the item *existed*,
    /// so a session could navigate, archive, pin, move or read a tab in the user's logged-in profile.
    /// `open_tab` was the one verb that got this right, which is exactly why the hole survived — the
    /// verb an auditor reads first was the correct one. See `SECURITY-REVIEW.md` SR-2.
    case foreignItem(SidebarItemID)
    case openFailed
    case moveFailed

    public var description: String {
        switch self {
        case .noSuchItem(let id):
            "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .notOpenInPane(let id):
            "Tab \(id) is open in no pane of its own space, so there is nothing to close."
        case .lastTab:
            "The last tab in the space on screen cannot be closed — the window would have nothing to show. A space the window is not showing may be emptied."
        case .noActiveSpace:
            "There is no active space to open a tab in."
        case .noSuchSpace(let id):
            "No space with id \(id). Call list_spaces to see the ids that exist."
        case .noAgentSpace:
            "This browser has no agent space, so the agent has nowhere of its own to open a tab. Prompt the user to restart it — the space is created at launch."
        case .foreignSpace(let id):
            "Space \(id) belongs to a profile this session is not bound to, so a tab cannot be opened there. Omit space_id to use the agent's own space."
        case .foreignItem(let id):
            "Tab \(id) is not in this session's own space, so it cannot be acted on. This session may only act on tabs it opened (its capability is 'act:tabs(own)'); call list_tabs to see them."
        case .openFailed:
            "The tab could not be opened."
        case .moveFailed:
            "The tab could not be moved."
        }
    }
}
