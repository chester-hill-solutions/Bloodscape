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

    /// Closes every tab matching `filter` in the caller's own agent space, up to `limit`.
    ///
    /// The bulk form of `agentCloseTab` (`FIELD-NOTES-12.md` §8): a job that opened a dozen heavy
    /// tabs can close them in one call instead of one `close_tab` per tab. Each close goes through
    /// the same `closePane` path a single close takes, so the last-pane rule, archiving and the
    /// `restore_last_closed` stack apply per tab. A tab the person kept (`kept`) or took back
    /// (`claimedByPerson`) is never bulk-closed, and a tab owned by another session is skipped
    /// rather than failing the batch. The matching + authority judgement happens in the owning
    /// controller, because only it can see live titles, addresses and authority together.
    func agentCloseTabs(filter: AgentTabCloseFilter, limit: Int) throws -> AgentClosedTabs

    /// Sets pinned state explicitly.
    ///
    /// **Idempotent, unlike the menu's Pin/Unpin toggle** — and the asymmetry is deliberate. A person
    /// can see which way a toggle will go; an agent cannot, so a tool that flipped a state it could
    /// not read would make the same call mean two different things across two runs.
    func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws

    /// Moves a tab to a tier. One edit, one undo entry.
    func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws

    /// Reloads a tab, optionally bypassing the cache.
    ///
    /// The same engine verb the person's ⌘R and ⇧⌘R use. The result reports what the engine was asked
    /// to do and the state observed immediately after — not that the reload finished.
    func agentReload(itemID: SidebarItemID, ignoringCache: Bool) throws -> AgentNavigationCommand

    /// Stops a tab's current load. A no-op load is answered, not refused.
    func agentStopLoading(itemID: SidebarItemID) throws -> AgentNavigationCommand

    /// Steps back in the tab's own history.
    func agentGoBack(itemID: SidebarItemID) throws -> AgentNavigationCommand

    /// Steps forward in the tab's own history.
    func agentGoForward(itemID: SidebarItemID) throws -> AgentNavigationCommand

    /// Sets a tab's zoom **explicitly** (0 = 100%), rather than stepping it.
    ///
    /// Explicit because a step is a toggle an agent cannot see the state of: the same call would mean a
    /// different zoom on the next run. The level is bound to the range the person's own zoom commands
    /// can reach, and the result carries the factor the engine actually reports.
    func agentSetZoom(itemID: SidebarItemID, level: Double) throws -> AgentZoomResult

    /// Sets how wide the pane showing this tab renders its page: the preset, plus an optional
    /// custom width that overrides the preset for rendering (`nil` = the preset governs).
    ///
    /// Only a tab in the agent's **own space** may be resized: pane geometry is the person's
    /// arrangement, and sharing a page does not delegate it. Explicit rather than a cycle, for the
    /// same reason `pin_tab` takes a boolean. A custom width arrives already bounded to the
    /// 320…2400 the tool's schema advertises — the range is the catalogue's decision, refused at
    /// both argument gates before this seam runs, so the seam stores what it is given.
    func agentSetPaneWidth(
        itemID: SidebarItemID,
        width: PaneWidthMode,
        customWidth: Double?
    ) throws -> AgentPaneWidthResult

    /// Restores the most recent tab **this session closed**, into the agent's own space.
    ///
    /// Scoped to the session's own closes: the archive/undo path a person uses is not a way for an agent
    /// to resurrect the tab the user just closed. Agent tabs close without an archive entry (their
    /// space is private), so this is an in-memory stack, like the session attribution it belongs beside.
    func agentRestoreLastClosed() throws -> AgentRestoredTab

    /// Opens a second pane beside `itemID` — the menu's **Duplicate Tab**, addressed by tab.
    ///
    /// The duplicate stays in the source tab's own space, so an agent in its own space builds its own
    /// split and a person's geometry is never rearranged. `url` replaces the duplicated address when
    /// supplied, which is the whole point: one pane keeps the film, the new one opens the research.
    ///
    /// Returns the **new** tab and the pane showing it, because a caller that has to diff the sidebar
    /// to find what it just created will eventually act on the wrong row.
    func agentOpenSplit(itemID: SidebarItemID, url: URL?) throws -> AgentSplitResult

    /// Closes the pane showing `itemID`, through the person's own close path: the tab is archived, and
    /// the last-pane rule still applies to the space on screen.
    func agentCloseSplit(itemID: SidebarItemID) throws -> AgentClosedSplit

    /// A transport ended. Detach it from its page sessions and drop its tab attribution, but **leave
    /// the tabs themselves**: they belong to the page session, not to the connection that opened them.
    ///
    /// This is the H5 reclaim change. A tab opened by one `crab exec` remains readable by the next;
    /// closing it is the person's action (which archives it) or an explicit page-session close.
    func agentDetachSession(sessionID: String)
}

/// A pane the agent just opened, named by both identities a caller needs.
public struct AgentSplitResult: Sendable, Equatable {
    /// The new tab.
    public var itemID: SidebarItemID
    /// The pane displaying it. Present unless the model created a tab with no pane, which is refused.
    public var paneID: PaneID
    /// The tab the split was made from.
    public var sourceItemID: SidebarItemID
    /// The address the new tab is loading, when it has one.
    public var url: String?

    public init(itemID: SidebarItemID, paneID: PaneID, sourceItemID: SidebarItemID, url: String?) {
        self.itemID = itemID
        self.paneID = paneID
        self.sourceItemID = sourceItemID
        self.url = url
    }
}

/// A pane the agent closed, and the tab it was showing.
public struct AgentClosedSplit: Sendable, Equatable {
    public var itemID: SidebarItemID
    public var paneID: PaneID

    public init(itemID: SidebarItemID, paneID: PaneID) {
        self.itemID = itemID
        self.paneID = paneID
    }
}

/// Which tabs `agentCloseTabs` closes: every set field must match (AND).
///
/// At least one field is non-nil — enforced by the catalogue, not here — so a bare `close_tabs`
/// with no filter cannot empty the agent's space by accident. Matching is against the tab's
/// live address and title where a browser exists, falling back to the model's stored values,
/// exactly as `get_tab` reports them.
public struct AgentTabCloseFilter: Sendable, Equatable {
    /// Only tabs whose address starts with this string.
    public var urlPrefix: String?
    /// Only tabs whose title contains this string (case-insensitive).
    public var titleContains: String?
    /// Only tabs in this space. The agent's own space is the usual value; a person's space is
    /// refused by the controller's `isInAgentSpace` rule, exactly as `agentCloseTab` refuses it.
    public var spaceID: SpaceID?

    public init(urlPrefix: String? = nil, titleContains: String? = nil, spaceID: SpaceID? = nil) {
        self.urlPrefix = urlPrefix
        self.titleContains = titleContains
        self.spaceID = spaceID
    }

    public var isEmpty: Bool {
        urlPrefix == nil && titleContains == nil && spaceID == nil
    }
}

/// The result of a bulk close: what closed, and what matched but was deliberately left alone.
///
/// `skipped` is not an error — it names the tabs the filter matched but the authority rules
/// protected (kept, claimed by the person, owned by another session, the on-screen pane, or the
/// last pane of the space on screen). Reporting the ids rather than a count is what lets a
/// caller retry exactly those instead of ignoring the difference.
public struct AgentClosedTabs: Sendable, Equatable {
    /// Tabs actually closed, in the order they were closed (top of the `restore_last_closed` stack last).
    public var closed: [SidebarItemID]
    /// Tabs the filter matched but the batch left alone, and why not.
    public var skipped: [SidebarItemID]

    public init(closed: [SidebarItemID] = [], skipped: [SidebarItemID] = []) {
        self.closed = closed
        self.skipped = skipped
    }
}

public extension AgentActionPerforming {
    /// Default: a backend that can close one tab can close many, by closing them one at a time.
    /// A test double that only records `agentCloseTab` inherits the bulk behaviour rather than
    /// having to implement it; a throwing single close fails the batch the same way it fails the
    /// single call. Controllers override this so matching and authority are judged in one place.
    func agentCloseTabs(filter: AgentTabCloseFilter, limit: Int) throws -> AgentClosedTabs {
        throw AgentActionError.closeTabsUnsupported
    }

    /// Default: this backend cannot rearrange panes. A test double that only needs the tab verbs says
    /// so rather than implementing a lie.
    func agentOpenSplit(itemID: SidebarItemID, url: URL?) throws -> AgentSplitResult {
        throw AgentActionError.splitUnsupported
    }

    func agentCloseSplit(itemID: SidebarItemID) throws -> AgentClosedSplit {
        throw AgentActionError.splitUnsupported
    }

    /// Default: a backend without page sessions has no attachments to drop. It is a no-op rather
    /// than a refusal because the transport is already gone and there is nothing left to answer.
    func agentDetachSession(sessionID: String) {}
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
    /// The item exists but has no page (an easel, a note, a document).
    case notAPage(SidebarItemID)
    /// The zoom level was not a finite number.
    case invalidZoom(Double)
    /// `restore_last_closed` with nothing this session closed.
    case nothingToRestore
    /// The model refused to re-place the restored item.
    case restoreFailed
    /// This backend cannot split or close panes (the default on the seam's test doubles).
    case splitUnsupported
    /// This backend cannot close tabs in bulk (the default on the seam's test doubles).
    case closeTabsUnsupported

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
        case .notAPage(let id):
            "Item \(id) has no page, so there is nothing to load, zoom or resize."
        case .invalidZoom(let level):
            "Zoom level \(level) is not a finite number."
        case .nothingToRestore:
            "This session has not closed a tab it can restore."
        case .restoreFailed:
            "The tab could not be placed back into this session's space."
        case .splitUnsupported:
            "This browser cannot split or close panes."
        case .closeTabsUnsupported:
            "This browser cannot close tabs in bulk. Close them with close_tab instead."
        }
    }
}
