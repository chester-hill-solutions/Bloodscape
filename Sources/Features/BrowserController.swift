import AppKit
import BaseKit
import Carbon.HIToolbox
import EngineBridge
import Foundation
import Observation
import TerminalKit
import UI
import UniformTypeIdentifiers

/// Who caused a write to the address bar.
///
/// The omnibox is the person's field, not a read-out. There are three writers — the person moving
/// through the model, an agent driving a tab, and the engine reporting a navigation it started — and
/// only the first may ever change it. Naming the origin at each call site makes that a property of
/// the signature rather than a comment someone has to remember (`INTERACTION-SURFACE-PLAN.md` G8).
public enum OmniboxOrigin: Sendable {
    /// A person action: a row click, a pane focus, a space switch, or typing an address.
    case person
    /// An agent verb. Never writes: the person's bar is not the agent's status line.
    case agent
    /// The engine's own navigation tick. Writes only for a person-owned tab, and only when the field
    /// is not being edited.
    case engine
}

/// Drives one window: owns the persisted `Workspace`, creates engine tabs for it, and executes
/// commands.
///
/// Two things changed from the M2 model:
///
///   1. **The engine is injected**, not reached through the global `Engine`. That global made
///      the previous model untestable — its `init` trapped without a backend — so the layout
///      logic could only be verified by hand. It is now a constructor argument.
///   2. **The domain model is the source of truth.** Tabs are `SidebarItem`s in a `Space`, and
///      panes point at them. Previously the model kept its own pane list and `Workspace` was
///      unused, which would have made M1 dead code.
///
/// Live engine state (title, loading, history) is kept separately, keyed by item, because it is
/// *observed* rather than *owned* — it comes from the engine and must never be persisted.
@MainActor
@Observable
public final class BrowserController {

    /// Engine-reported state for one item. Never persisted: it describes a running browser.
    public struct LiveTabState: Equatable, Sendable {
        public var title = ""
        public var url: URL?
        public var isLoading = false
        public var progress: Double = 0
        public var canGoBack = false
        public var canGoForward = false
        public var zoom: Double = 0
        public var faviconURL: URL?
        public var failure: EngineLoadFailure?
        /// When the last page read timed out. A tab whose renderer is wedged can still report
        /// `isLoading == false` and `progress == 1`; this is the fact that says the page did not
        /// answer a read, so `get_tab` can be honest instead of looking healthy (`FIELD-NOTES-9.md` §5).
        public var lastPageReadTimedOutAt: Date?

        public init() {}
    }

    public private(set) var workspace: Workspace {
        get { document.workspace }
        set {
            guard document.workspace != newValue else { return }
            document.workspace = newValue
            reconcilePaneFocus()
        }
    }

    /// The one workspace every window's controller reads and writes. Shared by reference so a tab
    /// added in one window exists in the other and one save path owns the document.
    @ObservationIgnored public let document: WorkspaceDocument
    // Presentation only: the arranged tree remains the source of truth, including while hidden.
    private var focusedPaneSpaceID: SpaceID?
    public let windowID: WindowID
    public let registry: CommandRegistry = CommandCatalog.registry

    /// The AppKit window this controller draws into.
    ///
    /// Weak because the window owns the view hierarchy; the controller must not keep it alive.
    /// `WindowAccessor` sets it when the view lands in a window, and every window-level command
    /// addresses *this* window rather than `NSApp.keyWindow` — a panel or the status item can be
    /// key while the person invokes a command, and toggling that window is a different act.
    @ObservationIgnored public private(set) weak var hostWindow: NSWindow?
    /// Set by the window registry. The red close button on a SwiftUI window does not call
    /// `cmd.closeWindow`, so the controller reports the AppKit close and the registry decides
    /// whether it was the last window.
    @ObservationIgnored public var hostWindowCloseRequest: (() -> Void)?
    @ObservationIgnored private var hostWindowCloseObserver: NSObjectProtocol?
    private var isClosingHostWindow = false

    /// Supplied by the window registry. `cmd.newWindow` calls this; a single-window test leaves it
    /// nil, and the command is then a visible no-op rather than a second controller nobody owns.
    @ObservationIgnored public var windowCreator: (() -> Void)?
    /// The compact, throwaway sibling of ``windowCreator``. Separate rather than a `WindowMode`
    /// parameter because the registry is what decides how a window is born (size, whether it is
    /// persisted, whether it gets an agent space), and the controller should not learn that policy.
    @ObservationIgnored public var littleWindowCreator: (() -> Void)?

    public func attachHostWindow(_ window: NSWindow?) {
        // A view can briefly report `nil` while AppKit re-hosts it — including during a full-screen
        // transition. Keep the last window: it is weak, so a window that really goes away releases
        // itself, and a transition must not erase the command's target halfway through.
        guard let window, hostWindow !== window else { return }
        if let hostWindowCloseObserver {
            NotificationCenter.default.removeObserver(hostWindowCloseObserver)
        }
        hostWindow = window
        hostWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosingHostWindow else { return }
                self.hostWindowCloseRequest?()
            }
        }
    }

    public private(set) var personEditorIntentGeneration: UInt64 = 0
    public var isPalettePresented = false { didSet { if oldValue != isPalettePresented { personEditorIntentGeneration &+= 1 } } }
    /// The find bar's visibility. A separate overlay flag like the others, and added **first** to
    /// ``dismissTopmostOverlay()`` because it is drawn above every other overlay — see there.
    public var isFindPresented = false { didSet { if oldValue != isFindPresented { personEditorIntentGeneration &+= 1 } } }
    public var isSidebarVisible = true
    /// Whether the omnibox bar is showing. Its own flag rather than a fold of the sidebar's,
    /// because the two are independent surfaces and a person may want either without the other.
    public var isToolbarVisible = true

    /// Whether the person has opened the sidebar's AGENT group.
    ///
    /// **Default `false`, and only a person action changes it.** The group used to render every agent
    /// tab's title the moment the agent opened one — chrome, and page text, the person never asked to
    /// see (`INTERACTION-SURFACE-PLAN.md` D1/D2). The always-visible part is now a content-free count;
    /// the rows sit behind this disclosure. Session-scoped like ``isSidebarVisible``, so it does not
    /// persist and a relaunch starts collapsed again.
    public var isAgentSectionExpanded = false

    /// Whether the terminal dock is showing (`TERMINAL-PANEL.md`).
    ///
    /// Session-scoped on purpose: the shell is a child process we own, so whether it is on screen is
    /// not workspace state and does not persist — the same cheap path `isSidebarVisible` took, and
    /// the reason this needed no schema change. **Person-only**: no agent tool sets it, and the
    /// dock's shell is not reachable from the agent surface.
    public var isTerminalPresented = false { didSet { if oldValue != isTerminalPresented { personEditorIntentGeneration &+= 1 } } }
    /// Bumped when a command asks the sidebar to scroll to the active row.
    ///
    /// A counter rather than a stored item id, and for the same reason ``omniboxFocusRequest`` is
    /// one: the active tab is *already* the active tab, so nothing about the state changes when you
    /// ask to reveal it. Only a fresh request can move the sidebar, and only a counter can tell a
    /// second reveal apart from the first.
    public private(set) var revealRequestToken = 0
    public var isHistoryPresented = false { didSet { if oldValue != isHistoryPresented { personEditorIntentGeneration &+= 1 } } }
    public var isDownloadsPresented = false { didSet { if oldValue != isDownloadsPresented { personEditorIntentGeneration &+= 1 } } }
    /// The archive overlay: closed tabs, newest first, with restore and clear.
    public var isArchivePresented = false {
        didSet {
            // A confirmation belongs to the surface that raised it; closing the archive must not
            // leave it armed for the next open.
            if !isArchivePresented { isClearArchiveConfirmationPresented = false }
            if oldValue != isArchivePresented { personEditorIntentGeneration &+= 1 }
        }
    }
    public var archiveQuery = ""
    public var isClearArchiveConfirmationPresented = false
    /// The cheat-sheet's visibility — an overlay flag like the rest, so it opens and closes on the
    /// same paths (`perform`, `dismissTopmostOverlay`, the Escape monitor) rather than a fourth way.
    public var isShortcutsPresented = false { didSet { if oldValue != isShortcutsPresented { personEditorIntentGeneration &+= 1 } } }
    public var historyQuery = ""
    /// The Bookmarks panel and its query. A person-owned library, like History: the agent surface
    /// reads a profile-scoped form of the store, never this view state.
    public var isBookmarksPresented = false { didSet { if oldValue != isBookmarksPresented { personEditorIntentGeneration &+= 1 } } }
    public var bookmarksQuery = ""
    /// The panel that shows what connected agents told us about the product. Local-only data: the
    /// tool writes it here, and nobody sends it anywhere without the person copying it out.
    public var isAgentFeedbackPresented = false { didSet { if oldValue != isAgentFeedbackPresented { personEditorIntentGeneration &+= 1 } } }
    public var agentFeedbackQuery = ""
    /// The import overlay and its dry run. `importProfiles` is scanned once when the overlay opens;
    /// `importPreview` is the plan the person is looking at, never the thing already written.
    public var isImportPresented = false { didSet { if oldValue != isImportPresented { personEditorIntentGeneration &+= 1 } } }
    public private(set) var importProfiles: [BrowserImportProfile] = []
    public private(set) var selectedImportProfileID: String?
    public private(set) var importPreview: BrowserImportPreview?
    public private(set) var importResult: BrowserImportResult?
    public private(set) var importError: String?
    /// The profile switcher overlay and its new-profile draft. Each profile gets its own engine
    /// request context, so switching is a change of identity, not a rename of the current space.
    public var isProfileSwitcherPresented = false { didSet { if oldValue != isProfileSwitcherPresented { personEditorIntentGeneration &+= 1 } } }
    public var profileDraftName = ""
    public private(set) var profileError: String?
    /// Space management and folder naming. Renames are explicit drafts so an empty or duplicate
    /// title is refused before the model is touched.
    public var isSpaceManagerPresented = false { didSet { if oldValue != isSpaceManagerPresented { personEditorIntentGeneration &+= 1 } } }
    public var spaceRenameDraft = ""
    public private(set) var renamingSpaceID: SpaceID?
    public private(set) var spaceManagerError: String?
    public var isFolderRenamePresented = false { didSet { if oldValue != isFolderRenamePresented { personEditorIntentGeneration &+= 1 } } }
    public var folderRenameDraft = ""
    public private(set) var renamingFolderID: FolderID?
    public var statusMessage: String?
    public private(set) var workspaceRecoveryMessage: String?
    public private(set) var workspaceRecoveryURL: URL?
    public private(set) var workspaceSaveError: String?
    public var omniboxText = ""

    /// The last value *this controller* wrote into ``omniboxText``.
    ///
    /// The bar and this property diverge the moment the person types: every keystroke goes to
    /// `omniboxText` and nothing here. Comparing the two is therefore the whole dirty check — when they
    /// differ, the field holds half-typed text and no automatic writer may overwrite it
    /// (`INTERACTION-SURFACE-PLAN.md` G8). Initialised with the same value as the bar in ``init`` so a
    /// fresh window is not mistaken for an edited one.
    public private(set) var lastProgrammaticOmniboxWrite = ""

    /// What the find bar is searching for.
    ///
    /// Held in the controller rather than in the view because ⌘G must be able to search the *same*
    /// query the bar holds while the field is not focused — and because ``submitFind(forward:)`` is
    /// where the "no query" answer is decided, and that answer has to be reachable from the model.
    public var findQuery = ""

    /// Bumped when something asks the find bar's field to take focus.
    ///
    /// A counter for exactly the reason ``omniboxFocusRequest`` is one: a `Bool` makes the second ⌘F a
    /// no-op, so pressing it after clicking into the page would move nothing.
    public private(set) var findFocusRequest = 0

    /// The request the find bar has actually honoured. Mirrored here, like
    /// ``appliedOmniboxFocusRequest``, because the bar appears *with* the value already bumped when ⌘F
    /// reveals it — `onChange` cannot fire for a view that was not in the tree, so `onAppear` is what
    /// catches that case, and this is what lets it tell a fresh request from a stale one.
    public var appliedFindFocusRequest = 0

    /// Bumped when something asks the address bar to take focus.
    ///
    /// A counter rather than a `Bool`, because a `Bool` makes the second ⌘L a no-op: focus,
    /// click into the page, press ⌘L again, and the value never left `true`, so nothing changes.
    public private(set) var omniboxFocusRequest = 0

    /// The request the view has actually honoured.
    ///
    /// Mirrored here, like ``isOmniboxEditing``, for one case the counter alone cannot cover: when
    /// the toolbar is hidden the bar is not in the view tree, so the request that revealed it is
    /// never observed by an `onChange` — the bar appears with the value already bumped. Recording
    /// what was handled lets the bar's `onAppear` tell a fresh request from a stale one, so ⌘L on a
    /// hidden toolbar focuses the bar it just revealed instead of silently doing nothing.
    public var appliedOmniboxFocusRequest = 0

    /// Settings are a computed view over the shared settings box.
    ///
    /// The setter is the single place a change becomes its side effects — the box recompiles the
    /// blocklist and persists — so a field added later cannot forget to take effect, and a change
    /// made in one window is the change every window sees. The Settings view binds to this property
    /// directly; write-back through the setter is what makes a bound sub-field take effect.
    public var settings: BrowserSettings {
        get { settingsStore.settings }
        set {
            do {
                try settingsStore.update(newValue)
            } catch {
                // Never silent — a preference that does not persist is worse than one that fails loudly.
                note("Could not save settings: \(error)")
            }
        }
    }

    public var isSettingsPresented = false { didSet { if oldValue != isSettingsPresented { personEditorIntentGeneration &+= 1 } } }

    // MARK: The agent surface (tier 2)

    /// Handed over by the composition root, and owned there — `CrabMain` outlives the controller and
    /// the surface must outlive the window.
    ///
    /// `weak`, and that is not tidiness: the host already reaches the controller through its state
    /// provider, so a strong reference back would be a retain *cycle* rather than a second owner.
    /// The surface going away while the window stays open is the state `agentStatus` describes.
    public weak var agentSurface: (any AgentSurfaceControlling)?
    /// The local inbox seam implemented by the same surface when present. Kept separate from the
    /// broader controls protocol so feature tests and future notice publishers can remain focused.
    @ObservationIgnored weak var agentHandoffSender: (any AgentHandoffSending)?

    /// The last state the surface reported, as a value, so the UI cannot render a listener that is
    /// being switched off underneath it.
    public private(set) var agentStatus = AgentHTTPStatusSnapshot(
        isEnabled: false, isListening: false, port: 0, sessionCount: 0, tokenHex: nil
    )

    /// The last measured CDP attachment state. CDP is the unmediated path, so the UI needs to know
    /// whether it is on and whether a client is actually attached.
    public private(set) var cdpStatus = CDPAttachmentSnapshot.off

    /// The four-state honesty summary, for the cooperation panel.
    public var cdpFallbackState: CDPFallbackState {
        cdpStatus.fallbackState(mcpSessionCount: agentStatus.sessionCount)
    }

    public var cdpWarning: String? {
        cdpStatus.warning(mcpSessionCount: agentStatus.sessionCount)
    }

    /// The token, held only until the person acknowledges it.
    ///
    /// "Shown once" is a promise about *the browser*, not about a dialog: the token is never written
    /// anywhere, so this copy is the only one that will ever exist, and dismissing it makes it
    /// unrecoverable on purpose.
    public private(set) var revealedAgentToken: String?

    public func attachAgentSurface(_ surface: any AgentSurfaceControlling) {
        agentSurface = surface
        agentHandoffSender = surface as? any AgentHandoffSending
        // The surface reports from its own queues; the UI is main-actor state.
        surface.onStatusChange = { [weak self] in
            Task { @MainActor in self?.refreshAgentStatus() }
        }
        refreshAgentStatus()
    }

    /// Pulls the surface's state across. Called on every reported change *and* after every action
    /// here, so the indicator cannot lag behind a state this controller just caused.
    public func refreshAgentStatus() {
        guard let surface = agentSurface else { return }
        let next = surface.agentHTTPStatus
        // The reveal is one-way. A token that has gone away does not come back, and one that has
        // arrived is shown exactly once.
        if next.tokenHex == nil {
            revealedAgentToken = nil
        } else if revealedAgentToken == nil {
            revealedAgentToken = next.tokenHex
        }
        agentStatus = next
        cdpStatus = surface.cdpStatus
    }

    /// Re-reads the kernel's CDP attachment table. Called by the cooperation panel on a timer while
    /// CDP is on; the app's own capture path opens no TCP connection, so any count is external.
    public func refreshCDPAttachments() {
        guard let surface = agentSurface else {
            cdpStatus = .off
            return
        }
        cdpStatus = surface.cdpStatus
    }

    /// Turns the tier-2 listener on or off, persisting the choice.
    ///
    /// The setting is written **first** and the listener is the attempt. If the bind fails, the
    /// person's choice is still recorded and the failure is visible — rather than the switch
    /// appearing to flip itself back, which is what makes a port's state impossible to reason about.
    public func setAgentHTTPEnabled(_ enabled: Bool) {
        var next = settings
        next.agentHTTPEnabled = enabled
        settings = next
        if enabled {
            agentSurface?.startAgentHTTP()
        } else {
            agentSurface?.stopAgentHTTP()
            revealedAgentToken = nil
        }
        refreshAgentStatus()
    }

    /// The kill switch's button. Returns how many sessions were ended, so the UI can say "nothing was
    /// connected" instead of implying it disconnected something.
    @discardableResult
    public func disconnectAgentClients() -> Int {
        cooperation.pause()
        for tab in tabsByItem.values { tab.endProgrammaticInput() }
        let ended = agentSurface?.disconnectAllAgentClients() ?? 0
        refreshAgentStatus()
        return ended
    }

    /// Ends **one** agent session, leaving the others attached. The session's cooperation, page
    /// attachments and programmatic input end through the host's normal session teardown; the other
    /// agents are untouched.
    @discardableResult
    public func disconnectAgentClient(sessionID: String) -> Bool {
        let disconnected = agentSurface?.disconnectAgentClient(sessionID: sessionID) ?? false
        if disconnected {
            cooperationMessage = "Disconnected \(agentSessionName(for: sessionID))."
            refreshAgentStatus()
        }
        return disconnected
    }

    public func dismissAgentToken() {
        revealedAgentToken = nil
    }

    // MARK: The agent activity surface (§8)

    /// What connected agents are doing right now, and what they are asking the person.
    ///
    /// Held as its own `@Observable` model (`AgentActivityModel.swift`) rather than as more stored
    /// properties here, because the session bar is one cohesive surface — sessions, the in-flight call,
    /// the ordered log, the pending requests — and keeping it together is what lets this controller stay
    /// the window's driver. The controller implements `AgentActivityReporting` by **forwarding** there,
    /// so the composition root walks the seam by handing the surface *this* object, not the model.
    public let agentActivity: AgentActivityModel
    public let personTurns: PersonTurnModel

    /// The redacted support export and the opt-in local crash store. Nil in tests and headless
    /// builds, where there is no support directory to write to.
    public let diagnostics: DiagnosticsService?
    public internal(set) var diagnosticsExportMessage: String?
    public internal(set) var diagnosticsExportURL: URL?
    public var isExportingDiagnostics = false

    /// The durable per-page chats. The router is runtime state; the store persists non-private
    /// sessions. Selecting a tab selects that tab's thread, so the Agent work panel is per-page
    /// without a second chat surface.
    ///
    /// It is a computed view over ``sharedPageSessions`` so every window reads and writes one value;
    /// a per-window copy let one window's whole-file save delete a page chat the other had just made.
    public internal(set) var pageSessionRouter: PageSessionRouter {
        get { sharedPageSessions.router }
        set { sharedPageSessions.replace(newValue) }
    }
    /// The last failure while reading or writing the page-session archive, so a failed save is
    /// visible rather than a silent loss of chats.
    public internal(set) var pageSessionError: String?
    let pageSessionStore: PageSessionStore?
    @ObservationIgnored var personContextRequestGeneration: UInt64 = 0
    public let agentReadiness = AgentReadinessModel()
    public var agentSetupClient: AgentSetupClient? {
        didSet { if oldValue != agentSetupClient { personEditorIntentGeneration &+= 1 } }
    }
    public let workObservations = WorkObservationModel()
    public var isQuickSwitchPresented = false { didSet { if oldValue != isQuickSwitchPresented { personEditorIntentGeneration &+= 1 } } }
    public var quickSwitchQuery = ""
    public private(set) var keptPersonAnswerIDs: Set<String> = []
    public let cooperation = CooperationModel()
    public var isCooperationPresented = false { didSet { if oldValue != isCooperationPresented { personEditorIntentGeneration &+= 1 } } }
    /// The session whose activity the Agent work panel is focused on, or `nil` for every session.
    ///
    /// A person action sets this: clicking a connected agent in the sidebar. It is deliberately not
    /// persisted, and clearing it is what the panel's "Show all" does.
    public var agentActivityFocusSessionID: String?
    /// Whether the Agent section's setup form is open. Session-scoped: the first-run card opens it
    /// once, and a connection collapses it because the surface is then about work.
    public var isAgentSetupExpanded = false
    public var isWorkInboxPresented = false { didSet { if oldValue != isWorkInboxPresented { personEditorIntentGeneration &+= 1 } } }

    /// The bounded run the work panel shows, if any. Nil until the first task; replaced by the next one.
    /// `BrowserTaskTrace` lives in `BrowserTaskPage.swift` with the rest of the driver's surface.
    public internal(set) var browserTaskTrace: BrowserTaskTrace?
    public internal(set) var workReviewRequest: UInt64 = 0
    public var isUpdatePresented = false { didSet { if oldValue != isUpdatePresented { personEditorIntentGeneration &+= 1 } } }
    public var isCheckingUpdates = false
    /// True while an update is downloading, verifying or installing. The panel disables its buttons
    /// on this rather than on a progress fraction: the steps are short and named, and a fake
    /// percentage would be worse than a sentence.
    public var isInstallingUpdate = false
    public var updateStatus = "Check for an available release."
    public var availableRelease: BrowserRelease?
    /// Test seam: replaces "launch the new copy and quit". A unit test must never terminate its runner.
    @ObservationIgnored public var relaunchApplication: ((URL) -> Void)?
    public var cooperationMessage: String?
    public private(set) var pendingSitePermissions: [SitePermissionNotice] = []
    /// Bumped when an engine tab's pending native surfaces change. The value is not interesting; it
    /// exists so SwiftUI re-renders a surface list that lives on the engine side of the seam.
    public private(set) var nativeSurfaceRevision = 0
    /// The one ownership value per tab (`#8`). `personal` is the absence of an entry; a lent tab is
    /// derived from `cooperation.sharedTabs`, which owns the origin and fresh-read state.
    private var tabAuthorities: [SidebarItemID: TabAuthority] = [:]

    /// Session id → the space that session's tabs land in, per window (§8: named sessions).
    ///
    /// Volatile, like tab authority: a session does not survive relaunch, so a persisted mapping
    /// would name a session that can never return. The **name** is what persists (the space's
    /// title), which is what makes a session's tabs legible in the sidebar.
    private var agentSessionSpaces: [String: SpaceID] = [:]

    /// The **one** reader of a tab's ownership (`#8`).
    ///
    /// Stored states win over the lent view: `keepAgentTab` and `takeOverTab` mark an agent-space tab
    /// locally, and a lent tab normally has no local entry at all because `shareTab` clears it. A
    /// lent record is derived from `cooperation.sharedTabs` so its origin, control and fresh-read
    /// state have exactly one owner.
    public func tabAuthority(for itemID: SidebarItemID) -> TabAuthority {
        if let stored = tabAuthorities[itemID] { return stored }
        if let shared = cooperation.sharedTabs[itemID] {
            return TabAuthority(state: .lent(
                sessionID: shared.sessionID,
                control: shared.control == .agent ? .agent : .person,
                origin: shared.origin,
                needsFreshRead: shared.needsFreshRead,
                handbackNote: shared.handbackNote
            ))
        }
        if isInAgentSpace(itemID) {
            return TabAuthority(state: workspace.retainedAgentTabIDs.contains(itemID) ? .kept(sessionID: nil) : .unclaimed)
        }
        return TabAuthority(state: .personal)
    }

    private func setAuthority(
        _ state: TabAuthority.State, note: TabAuthority.HandbackNote? = nil,
        for itemID: SidebarItemID
    ) {
        if case .personal = state {
            tabAuthorities[itemID] = nil
        } else {
            tabAuthorities[itemID] = TabAuthority(state: state, handbackNote: note)
        }
        let wasRetained = workspace.retainedAgentTabIDs.contains(itemID)
        let retained = isInAgentSpace(itemID) && TabAuthority(state: state).survivesSessionEnd
        if retained { workspace.retainedAgentTabIDs.insert(itemID) }
        else { workspace.retainedAgentTabIDs.remove(itemID) }
        if wasRetained != retained { persist() }
    }

    private func clearAuthority(for itemID: SidebarItemID) {
        tabAuthorities[itemID] = nil
        if workspace.retainedAgentTabIDs.remove(itemID) != nil { persist() }
    }

    /// Whether an agent currently controls this tab in a way that permits acting.
    private func agentControlsTab(_ itemID: SidebarItemID) -> Bool {
        switch tabAuthority(for: itemID).state {
        case .agentOwned: true
        case .unclaimed: isInAgentSpace(itemID)
        case .lent(_, .agent, _, _, _): true
        case .personal, .claimedByPerson, .kept, .lent(_, .person, _, _, _): false
        }
    }

    /// The tab whose handover the person has asked for and not yet confirmed.
    ///
    /// **Handing control back is deliberate.** An agent driving a tab used to lose it on the first
    /// interaction — a click to read the page, a keystroke in a field — which made "the agent is working
    /// here" indistinguishable from "the agent stopped working". Now the first click in a driven tab only
    /// arms this and draws `TakeoverPrompt` over the page; the second click transfers control; Escape
    /// cancels. A keystroke transfers nothing at all.
    public private(set) var pendingTakeoverItemID: SidebarItemID?
    private var privateSitePermissions: [String: Bool] = [:]

    /// The shared stores behind ``history`` and ``downloads``.
    ///
    /// Public because a multi-window test (and the composition root) must be able to prove that two
    /// controllers really share one source rather than two equal copies.
    public let historyStore: SharedHistory
    public let downloadsStore: SharedDownloads
    /// The one bookmark list for every window — same sharing rule as ``historyStore``.
    public let bookmarksStore: SharedBookmarks
    /// The one agent-feedback log for every window — same sharing rule as ``historyStore``.
    public let feedbackStore: SharedFeedback

    /// The one page-session router and one saved-conversation archive for every window.
    ///
    /// The first controller is built by the composition root before the registry exists, so the
    /// registry adopts these two from it in `register(_:)` and hands them to every later window.
    public let sharedPageSessions: SharedPageSessions
    public let sharedConversations: SharedConversations

    /// The person's bookmark list. A computed view over ``bookmarksStore`` so every window writes
    /// to, and observes, one value.
    public private(set) var bookmarks: BookmarkStore {
        get { bookmarksStore.store }
        set { bookmarksStore.replace(newValue) }
    }

    /// Reports agents filed about the product. A computed view over ``feedbackStore``.
    public private(set) var feedback: AgentFeedbackStore {
        get { feedbackStore.store }
        set { feedbackStore.replace(newValue) }
    }

    /// The person's visit log. A computed view over ``historyStore`` so every window writes to, and
    /// observes, one value; the private setter is what lets `history.record(…)` write back without
    /// widening the public API.
    public private(set) var history: HistoryStore {
        get { historyStore.store }
        set { historyStore.replace(newValue) }
    }

    /// The person's download list — the same sharing rule as ``history``.
    public private(set) var downloads: DownloadStore {
        get { downloadsStore.store }
        set { downloadsStore.replace(newValue) }
    }

    /// Where browser-level changes are announced (`AGENT-SURFACE.md` §5).
    ///
    /// A settable seam rather than an `init` parameter, because the composition root builds the
    /// controller *before* the surface that consumes events (the surface needs the controller for its
    /// tools). Nil is the normal state of a build with no agent surface, and every report is a no-op
    /// then — the surface is removable (§9), so this must not be a required dependency.
    public var eventReporter: (any AgentEventReporting)?

    /// Guards against recording the same page repeatedly while a load settles.
    private var lastRecordedURLByItem: [SidebarItemID: URL] = [:]

    /// Announces a change, if anything is listening. One funnel, so an event is never built for a
    /// reporter that does not exist and a new event site cannot forget the nil check.
    private func report(_ event: AgentEvent) {
        eventReporter?.agentEvent(event)
    }

    /// Reports only to the session already named by this successful state transition. This notice
    /// carries no authority; the recipient rereads get_cooperation for current policy state.
    private func reportHandoff(to sessionID: String?, tabID: SidebarItemID,
                               kind: AgentHandoff.Kind) {
        guard let sessionID,
              agentActivity.sessions.contains(where: { $0.id == sessionID }),
              let sender = agentHandoffSender else { return }
        sender.handoffOccurred(AgentHandoff(targetSessionID: sessionID, tabID: tabID, kind: kind))
    }

    // MARK: The agent cursor (§8)

    /// Where the agent last acted, for the pane overlay that makes its actions visible.
    ///
    /// **The cursor is implicit, and this is the decision.** §8 asks for an agent's actions to be visible
    /// and says the cursor is "also drawn implicitly by `click` and `type_text`", so an acting verb that
    /// knows the point it acted on records it here and the pane draws a ring; visibility is therefore
    /// present from the first acting tool rather than something a harness has to remember to request. An
    /// explicit `agent_cursor` **tool** is deliberately **not** built this wave: a verb whose only effect
    /// is to draw a ring has nothing an agent could observe, so it would be a tool with no return — and
    /// the implicit draw already delivers the one requirement §8 states. If the explicit tool is added
    /// later it should be additive to this, not a replacement for it.
    public struct AgentCursorState: Sendable, Equatable {
        public var itemID: SidebarItemID
        /// The point in the page's own coordinate space — the same space a click is aimed in.
        public var point: EnginePoint
        /// The tool that acted, so an overlay could word itself if it ever needed to.
        public var tool: String

        public init(itemID: SidebarItemID, point: EnginePoint, tool: String) {
            self.itemID = itemID
            self.point = point
            self.tool = tool
        }
    }

    /// The last agent action — the ring a pane draws, and the state it is drawn from.
    ///
    /// **It does not expire on a clock.** An earlier version cleared it after 1.1 s, and a person watching
    /// six clicks in a row missed every one of them: a marker that is gone before somebody looks does not
    /// make an agent's activity *visible*, which is the whole of §8. But it is **confined** (D7): the ring
    /// is drawn only while the item's space is the active space, so it can never appear on a page the person
    /// did not summon. Leaving the agent space, selecting a row, clicking in a pane, or a navigation that
    /// replaces the DOM all clear it — see ``clearAgentCursor()`` and ``agentLastActedItemID``, which is the
    /// signal that *does* persist.
    public private(set) var agentCursor: AgentCursorState?

    /// The item the agent last acted on — the sidebar's persistent mark, and the whole of the durable
    /// signal that an agent did something here.
    ///
    /// Deliberately separate from ``agentCursor``. The ring is transient by decision D7 (confined to the
    /// active agent space, cleared by any person interaction), but "the agent did something in this tab"
    /// must survive the person looking away — otherwise the only trace of background work vanishes exactly
    /// when the person leaves. It is cleared only when the DOM it referred to is gone (a load starting).
    public private(set) var agentLastActedItemID: SidebarItemID?

    /// The ring's position for a pane, or `nil` when the ring must not be drawn.
    ///
    /// A pure question about state, with **no clock in it**: the ring persists until something changes the
    /// state — another action moves it, a person interacts, or a navigation clears it — so there is no timer
    /// to leak, no sleep to take, and a test asks exactly the question the view asks.
    ///
    /// Two conditions, and the second is the no-ambush rule (D7): the cursor must name this item **and**
    /// the item's space must be the active one. An agent working in its own space while the person reads
    /// elsewhere leaves no mark on the page the person is looking at.
    public func agentCursorPoint(for itemID: SidebarItemID) -> EnginePoint? {
        guard let cursor = agentCursor, cursor.itemID == itemID else { return nil }
        // `let` on the space id, so an item in no space and no active space cannot compare `nil == nil`
        // and draw a ring on nothing.
        guard let spaceID = workspace.spaceContaining(item: itemID)?.id,
              spaceID == activeSpace?.id
        else { return nil }
        return cursor.point
    }

    /// Records where an agent just acted, for the ring and for the sidebar's persistent mark.
    ///
    /// Called only by verbs that know a point (`click`, `type_text`). `pin_tab` and `move_tab` do not call
    /// it: they change the model, not a place on a page, so there is nothing to draw a ring on — the
    /// sidebar's own treatment is what makes them visible.
    private func showAgentCursor(itemID: SidebarItemID, point: EnginePoint, tool: String) {
        agentCursor = AgentCursorState(itemID: itemID, point: point, tool: tool)
        agentLastActedItemID = itemID
    }

    /// Forgets the ring, because a person did something — switched space, selected a row, clicked in a pane.
    ///
    /// It deliberately **leaves ``agentLastActedItemID`` alone**: the ring is what a person summons by being
    /// in the agent's space, while the sidebar mark is the record that the agent worked here at all. Clearing
    /// both would punish the person for looking away from a background agent.
    public func clearAgentCursor() {
        agentCursor = nil
    }

    // MARK: The page selection (shortcuts)

    /// A person's current text selection on a page, and where it is.
    ///
    /// Unlike the agent cursor, this is **not ours**: it is what the person selected, reported by the
    /// page. The product turns it into non-AI actions (copy, search, open) — there is no model call,
    /// which is the whole point of the direction this app is built in.
    public struct SelectionState: Sendable, Equatable {
        public var itemID: SidebarItemID
        public var text: String
        /// The selection's viewport rectangle, which is the pane's coordinate space.
        public var box: EngineElementHandles.Box

        public init(itemID: SidebarItemID, text: String, box: EngineElementHandles.Box) {
            self.itemID = itemID
            self.text = text
            self.box = box
        }
    }

    /// The live selection, or `nil`. Cleared when the page reports none (a click, a scroll) and when
    /// the page it belonged to navigates away.
    public private(set) var selection: SelectionState?

    /// Forgets the selection — the action bar's dismiss, and what a navigation does.
    public func clearSelection() {
        selection = nil
    }

    /// Copies the selection to the pasteboard.
    public func copySelection() {
        guard let selection else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(selection.text, forType: .string)
        let count = selection.text.count
        note("Copied \(count) character\(count == 1 ? "" : "s")")
        self.selection = nil
    }

    /// Searches for the selection in the configured engine, in a new tab.
    public func searchSelection() {
        guard let selection,
              let url = SelectionAction.searchURL(for: selection.text, engine: settings.searchEngine)
        else { return }
        self.selection = nil
        openTab(url: url)
        note("Searching for “\(Self.summarise(selection.text))”")
    }

    /// Opens the selection as an address, when it is one.
    public func openSelectedURL() {
        guard let selection, let url = SelectionAction.url(from: selection.text) else { return }
        self.selection = nil
        openTab(url: url)
        note("Opened \(url.host() ?? url.absoluteString)")
    }

    /// A short, single-line form of the selection for a status message.
    private static func summarise(_ text: String) -> String {
        let collapsed = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed.count > 40 ? String(collapsed.prefix(40)) + "…" : collapsed
    }

    /// Announces an acting verb that succeeded (§8), routed by the tab's profile like every other event.
    ///
    /// Fail closed: a tab whose profile cannot be resolved produces no event, rather than one aimed at a
    /// guessed profile — the same rule the other reports follow.
    private func reportAgentAction(tool: String, itemID: SidebarItemID, summary: String) {
        guard let host = profileHosting(itemID) else { return }
        report(.agentActionCompleted(AgentActionCompletedEvent(
            tool: tool,
            tabID: itemID,
            profileID: host.profile,
            summary: summary
        )))
    }

    /// The profile a change happened in, which is what routes the notification (§6). `nil` where the
    /// space cannot be resolved means the event is dropped rather than sent to the wrong profile —
    /// fail closed, the same rule the tools follow.
    private func profileHosting(_ itemID: SidebarItemID) -> (profile: EngineProfileID, space: SpaceID)? {
        guard let space = workspace.spaceContaining(item: itemID) else { return nil }
        return (space.profileID, space.id)
    }

    /// History matches for the current query, most relevant first.
    public var historyResults: [HistoryEntry] {
        history.search(historyQuery, limit: 60)
    }

    /// Archived tabs, newest first, filtered by the archive's own query. Titles and URLs are
    /// page-authored; the view labels them as such and the agent surface never reads this list.
    public var archiveResults: [ArchivedItem] {
        let query = archiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let ordered = workspace.archive.sorted { $0.archivedAt > $1.archivedAt }
        guard !query.isEmpty else { return ordered }
        return ordered.filter { archived in
            displayTitle(for: archived.item).localizedCaseInsensitiveContains(query)
                || (archived.item.url?.absoluteString.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    public func openHistoryEntry(_ entry: HistoryEntry) {
        isHistoryPresented = false
        navigateActive(to: entry.url)
    }

    /// Bookmarks matching the current query, newest first.
    public var bookmarkResults: [Bookmark] {
        bookmarks.search(bookmarksQuery, limit: 200)
    }

    /// Whether the page the active pane is showing is already saved.
    public var isActivePageBookmarked: Bool {
        guard let url = activeItem?.url else { return false }
        return bookmarks.contains(url)
    }

    /// Saves or unsaves the active page — what ⌘D and the star do.
    ///
    /// The title comes from the live page when it has one, because that is what the person will
    /// recognise in the list; the address is the identity. A tab is never moved or closed: unlike the
    /// Favourites tier, a bookmark outlives the tab (HANDOVER §F).
    public func toggleBookmarkForActiveTab() {
        guard let item = activeItem, let url = item.url, BookmarkStore.isBookmarkable(url) else {
            note("Nothing to bookmark")
            return
        }
        if bookmarks.contains(url) {
            bookmarks.remove(url: url)
            persistBookmarks()
            note("Bookmark removed")
        } else {
            let title = displayTitle(for: item)
            bookmarks.add(url, title: title, profileID: workspace.spaceContaining(item: item.id)?.profileID)
            persistBookmarks()
            note("Bookmarked")
        }
    }

    /// Removes one bookmark by URL from the panel.
    public func removeBookmark(_ bookmark: Bookmark) {
        guard bookmarks.remove(id: bookmark.id) else { return }
        persistBookmarks()
        note("Bookmark removed")
    }

    /// Opens a bookmark in the active pane and closes the panel.
    public func openBookmark(_ bookmark: Bookmark) {
        isBookmarksPresented = false
        navigateActive(to: bookmark.url)
    }

    private func persistBookmarks() {
        do {
            try bookmarks.save()
        } catch {
            note("Could not save bookmarks: \(error)")
        }
    }

    /// Agent feedback matching the panel's query, newest first.
    public var agentFeedbackResults: [AgentFeedback] {
        feedback.search(agentFeedbackQuery, limit: 200)
    }

    /// Drops one report. The file is rewritten so a dismissal survives a relaunch.
    public func removeAgentFeedback(_ entry: AgentFeedback) {
        guard feedback.remove(id: entry.id) else { return }
        persistFeedback()
    }

    public func clearAgentFeedback() {
        feedback.removeAll()
        persistFeedback()
        note("Agent feedback cleared")
    }

    private func persistFeedback() {
        do {
            try feedback.save()
        } catch {
            note("Could not save agent feedback: \(error)")
        }
    }

    public func clearHistory() {
        history.removeAll()
        do {
            try history.save()
            note("History cleared")
        } catch {
            note("Could not clear history: \(error)")
        }
    }

    // MARK: Import from another browser

    /// Scans the known browser roots and opens the dry-run panel. Nothing is written here.
    public func beginBrowserImport() {
        importResult = nil
        importError = nil
        importProfiles = BrowserImportReader.profiles()
        if let first = importProfiles.first {
            selectedImportProfileID = first.id
            refreshBrowserImportPreview()
        } else {
            selectedImportProfileID = nil
            importPreview = nil
            importError = "No Chrome, Chromium, Brave or Edge profile with bookmarks or history was found."
        }
        isImportPresented = true
    }

    public func selectImportProfile(_ id: String) {
        selectedImportProfileID = id
        importResult = nil
        refreshBrowserImportPreview()
    }

    /// Recomputes the dry run against the current workspace and history. Called when the profile
    /// changes and before an import, so the counts a person sees are the counts the write uses.
    public func refreshBrowserImportPreview() {
        guard let id = selectedImportProfileID,
              let profile = importProfiles.first(where: { $0.id == id }) else {
            importPreview = nil
            return
        }
        importPreview = BrowserImportReader.preview(
            profile: profile, workspace: workspace, history: history
        )
    }

    /// Applies exactly the preview: only new URLs, never an overwrite of an existing bookmark or
    /// history entry. The counts reported back include the duplicates that were skipped.
    public func applyBrowserImport() {
        guard let preview = importPreview else { return }
        applyBrowserImport(preview)
    }

    /// Applies one already-computed preview. Extracted so a test can exercise the write path
    /// without scanning the person's real browser profiles.
    public func applyBrowserImport(_ preview: BrowserImportPreview) {
        importError = nil

        var spaceID: SpaceID?
        var importedBookmarks = 0
        if !preview.newBookmarks.isEmpty {
            guard let newSpace = workspace.addSpace(
                title: "Imported Bookmarks",
                profileID: defaultProfileID,
                to: windowID
            ) else {
                importError = "Could not create a space for the imported bookmarks."
                return
            }
            spaceID = newSpace
            workspace.updateSpace(newSpace) { space in
                for bookmark in preview.newBookmarks {
                    let item = SidebarItem(
                        content: .tab(TabContent(url: bookmark.url)),
                        customTitle: bookmark.title.isEmpty ? nil : bookmark.title
                    )
                    space.append(item, to: .topApp)
                }
            }
            importedBookmarks = preview.newBookmarks.count
        }

        var importedHistory = 0
        for entry in preview.newHistory {
            if history.record(
                entry.url,
                title: entry.title,
                profileID: defaultProfileID,
                at: entry.visitedAt
            ) {
                importedHistory += 1
            }
        }
        if importedHistory > 0 {
            do {
                try history.save()
            } catch {
                importError = "History was imported but could not be saved: \(error)"
            }
        }

        persist()
        importResult = BrowserImportResult(
            importedBookmarks: importedBookmarks,
            importedHistory: importedHistory,
            skippedBookmarks: preview.duplicateBookmarkCount,
            skippedHistory: preview.duplicateHistoryCount,
            spaceID: spaceID
        )
        if let spaceID {
            select(space: spaceID)
        }
        note("Imported \(importedBookmarks) bookmark(s) and \(importedHistory) history row(s)")
    }

    /// Drops every archived entry. The view confirms first; the command opens the archive with the
    /// confirmation raised, so a stray menu click cannot erase the archive silently.
    public func clearArchive() {
        let count = workspace.archive.count
        guard count > 0 else { note("Archive is empty"); return }
        workspace.archive.removeAll()
        persist()
        note("Cleared \(count) archived tab\(count == 1 ? "" : "s")")
    }

    private let engine: any EngineApplication
    private let store: WorkspaceStore?
    /// The shared settings value and its compiled blocklist. Shared for the same reason history is:
    /// a change made in one window must be the change every window sees. Public so a multi-window test
    /// can prove the two controllers share one source rather than two equal copies.
    public let settingsStore: SharedSettings
    private let defaultProfileID: EngineProfileID

    private let undoStack = UndoStack()

    /// Tabs whose browser lives in the background host rather than in a pane.
    /// The offscreen window that hosts those browsers. See `ensureBackgroundHost()`.
    private var backgroundHostWindow: NSWindow?
    private var backgroundHost: NSView?
    private var tabsByItem: [SidebarItemID: any EngineTab] = [:]
    /// The frame that owns each element handle, recorded when a frame-scoped element read returns it.
    /// A click uses this to re-enter the same document; a top-frame handle has no entry and needs none.
    private var handleFrames: [String: String] = [:]
    private var itemByTab: [EngineTabID: SidebarItemID] = [:]


    /// Tabs this session closed, most recent last — the material for `restore_last_closed`.
    ///
    /// Keyed by session so one agent session cannot restore another's close. Not `workspace.archive`:
    /// an agent's space is private, and a private close deliberately writes no archive entry (the
    /// archive is persisted, and the space exists to forget). So the undo material is in memory,
    /// bounded, and lost with the process — which is exactly the lifetime of the session it belongs to.
    private var agentClosedTabs: [String: [SidebarItem]] = [:]
    private static let agentClosedTabsLimit = 50

    /// The current call's session, or the empty key for a direct call outside one (tests).
    private var agentClosedTabsKey: String { AgentOperationContext.current?.sessionID ?? "" }
    private var liveState: [SidebarItemID: LiveTabState] = [:]

    /// ⌘K's ordering hint: what the person actually invokes. Never authority — relevance decides
    /// what a query returns — and never a source of truth, so its store swallows write failures.
    public private(set) var commandUsage: CommandUsage
    private let commandUsageStore: CommandUsageStore?

    public init(
        engine: any EngineApplication,
        document: WorkspaceDocument,
        windowID: WindowID,
        store: WorkspaceStore? = nil,
        history: HistoryStore? = nil,
        downloads: DownloadStore? = nil,
        settings: SettingsStore? = nil,
        conversationStore: ConversationStore? = nil,
        commandUsageStore: CommandUsageStore? = nil,
        pageSessionStore: PageSessionStore? = nil,
        diagnostics: DiagnosticsService? = nil,
        agentActivity: AgentActivityModel? = nil,
        sharedHistory: SharedHistory? = nil,
        sharedDownloads: SharedDownloads? = nil,
        sharedSettings: SharedSettings? = nil,
        sharedPageSessions: SharedPageSessions? = nil,
        sharedConversations: SharedConversations? = nil,
        bookmarks: BookmarkStore? = nil,
        sharedBookmarks: SharedBookmarks? = nil,
        feedback: AgentFeedbackStore? = nil,
        sharedFeedback: SharedFeedback? = nil
    ) {
        self.engine = engine
        self.document = document
        self.windowID = windowID
        self.store = store
        // The shared boxes are the single owner. A controller built alone gets a private box, which
        // is the single-window behaviour tests already had; the composition root passes one box per
        // concern to every controller so a change in one window is the change the others see.
        self.settingsStore = sharedSettings ?? SharedSettings(store: settings)
        self.historyStore = sharedHistory
            ?? SharedHistory(history ?? HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")))
        self.bookmarksStore = sharedBookmarks
            ?? SharedBookmarks(bookmarks ?? BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null")))
        self.feedbackStore = sharedFeedback
            ?? SharedFeedback(feedback ?? AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null")))
        self.downloadsStore = sharedDownloads
            ?? SharedDownloads(downloads ?? DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")))
        // One model across every window: there is one agent surface, so there is one session
        // registry, one activity log and one pending-question list. A per-window copy would let a
        // session registered by the surface be invisible to the window that owns its tab.
        self.agentActivity = agentActivity ?? AgentActivityModel()
        let pageSessions = sharedPageSessions ?? {
            if let pageSessionStore, let archive = try? pageSessionStore.load() {
                return SharedPageSessions(PageSessionRouter(sessions: archive.sessions))
            }
            return SharedPageSessions(PageSessionRouter())
        }()
        self.sharedPageSessions = pageSessions
        let savedConversations = sharedConversations ?? SharedConversations(store: conversationStore)
        self.sharedConversations = savedConversations
        self.personTurns = PersonTurnModel(conversations: savedConversations)
        self.pageSessionStore = pageSessionStore
        self.diagnostics = diagnostics
        self.commandUsageStore = commandUsageStore
        self.commandUsage = commandUsageStore?.load() ?? .empty
        self.defaultProfileID = document.workspace.defaultProfileID
            ?? engine.makeProfile(name: "Default", incognito: false)
        // Both, from one value: the bar starts showing the window's tab, and that write is *ours*, so a
        // later automatic refresh is allowed to replace it. Setting only `omniboxText` would make the
        // bar look permanently dirty and freeze every automatic update (G8).
        let initialOmnibox = Omnibox.displayString(for: document.workspace.window(windowID)?.activeItem.flatMap(\.url))
        self.omniboxText = initialOmnibox
        self.lastProgrammaticOmniboxWrite = initialOmnibox
    }

    /// Single-window call sites and tests keep the value-shaped initializer; it creates the one
    /// document that controller will own. Multi-window composition passes a shared `document`.
    public convenience init(
        engine: any EngineApplication,
        workspace: Workspace,
        windowID: WindowID,
        store: WorkspaceStore? = nil,
        history: HistoryStore? = nil,
        downloads: DownloadStore? = nil,
        settings: SettingsStore? = nil,
        conversationStore: ConversationStore? = nil,
        commandUsageStore: CommandUsageStore? = nil,
        pageSessionStore: PageSessionStore? = nil,
        diagnostics: DiagnosticsService? = nil,
        agentActivity: AgentActivityModel? = nil,
        sharedHistory: SharedHistory? = nil,
        sharedDownloads: SharedDownloads? = nil,
        sharedSettings: SharedSettings? = nil,
        sharedPageSessions: SharedPageSessions? = nil,
        sharedConversations: SharedConversations? = nil,
        bookmarks: BookmarkStore? = nil,
        sharedBookmarks: SharedBookmarks? = nil,
        feedback: AgentFeedbackStore? = nil,
        sharedFeedback: SharedFeedback? = nil
    ) {
        self.init(
            engine: engine, document: WorkspaceDocument(workspace), windowID: windowID,
            store: store, history: history, downloads: downloads, settings: settings,
            conversationStore: conversationStore, commandUsageStore: commandUsageStore,
            pageSessionStore: pageSessionStore, diagnostics: diagnostics, agentActivity: agentActivity,
            sharedHistory: sharedHistory, sharedDownloads: sharedDownloads,
            sharedSettings: sharedSettings, sharedPageSessions: sharedPageSessions,
            sharedConversations: sharedConversations,
            bookmarks: bookmarks, sharedBookmarks: sharedBookmarks,
            feedback: feedback, sharedFeedback: sharedFeedback
        )
    }

    // MARK: The omnibox write path

    /// The single write path for the address bar — every automatic writer goes through here.
    ///
    /// Three rules, in order:
    ///
    ///   1. **An agent never writes.** An agent navigation on the visible agent tab used to rewrite the
    ///      person's bar, which told them the page had changed when their page had not (G8).
    ///   2. **The engine never writes for an agent-owned tab.** The engine tick is an agent-caused write
    ///      by another name: the agent's navigation started the load that produces it. Refusing only the
    ///      verb and not the tick would let the same rewrite in one frame later.
    ///   3. **A dirty field is never clobbered.** `omniboxText != lastProgrammaticOmniboxWrite` means the
    ///      person is typing, so the automatic refresh yields — see ``lastProgrammaticOmniboxWrite``.
    ///
    /// The person's explicit revert is *not* routed here, because it is meant to overwrite typing;
    /// ``revertOmnibox()`` writes both properties directly.
    private func syncOmnibox(itemID: SidebarItemID?, origin: OmniboxOrigin) {
        if origin == .agent { return }

        if origin == .engine,
           let itemID,
           isInAgentSpace(itemID) {
            return
        }

        guard omniboxText == lastProgrammaticOmniboxWrite else { return }

        omniboxText = Omnibox.displayString(for: itemID.flatMap { item($0)?.url })
        lastProgrammaticOmniboxWrite = omniboxText
    }

    // MARK: Derived state

    public var window: Window? { workspace.window(windowID) }

    public var activeSpace: Space? { window?.activeSpace }

    /// The panes on screen — the **active space's** panes.
    ///
    /// Read through the window, which reads through the space, so "which panes are showing" and
    /// "which space is active" cannot disagree. This is the line that makes switching spaces swap
    /// the content rather than only the sidebar.
    public var panes: [ContentPane] { window?.panes ?? [] }

    public var activePane: ContentPane? { window?.activePane }

    /// How the active space lays its panes out.
    ///
    /// The renderer reads this rather than reaching into the space itself, so "what arrangement is
    /// on screen" has one answer and falls back to `.row` for the same reason `activeSpace` may be
    /// nil: a window with no space still has to draw the empty state, and the empty state is a row.
    public var paneArrangement: PaneArrangement { activeSpace?.effectivePaneLayout?.arrangement ?? activeSpace?.arrangement ?? .row }

    public var paneLayout: PaneLayout? { activeSpace?.effectivePaneLayout }

    public var expandedPaneID: PaneID? {
        guard focusedPaneSpaceID == activeSpace?.id, focusedPaneSpaceID != nil,
              let pane = activePane, panes.contains(where: { $0.id == pane.id }) else { return nil }
        return pane.id
    }

    public var isPaneFocusMode: Bool { expandedPaneID != nil }

    private func reconcilePaneFocus() {
        if focusedPaneSpaceID != activeSpace?.id || panes.count < 2 { focusedPaneSpaceID = nil }
    }

    @discardableResult
    public func togglePaneFocus(paneID: PaneID? = nil) -> Bool {
        guard let space = activeSpace, let target = paneID ?? activePane?.id,
              space.content.contains(where: { $0.id == target }) else { return false }
        if expandedPaneID == target { return restorePaneLayout() }
        guard space.content.count > 1 else { return false }
        PaneDragSession.shared.finish()
        if activePane?.id != target { activate(pane: target) }
        focusedPaneSpaceID = space.id
        clearSelection()
        clearAgentCursor()
        personEditorIntentGeneration &+= 1
        return true
    }

    @discardableResult
    public func restorePaneLayout() -> Bool {
        guard focusedPaneSpaceID != nil else { return false }
        PaneDragSession.shared.finish()
        focusedPaneSpaceID = nil
        clearSelection()
        clearAgentCursor()
        personEditorIntentGeneration &+= 1
        return true
    }

    @discardableResult
    public func equalizePanes() -> Bool {
        guard let space = activeSpace, space.content.count > 1 else { return false }
        let changed = performPaneLayoutAction(.equalize, in: space.id)
        // Even an already balanced layout should be revealed when the person asks to arrange it.
        let restored = restorePaneLayout()
        return changed || restored
    }

    public func item(_ itemID: SidebarItemID) -> SidebarItem? { workspace.item(itemID) }

    public func live(_ itemID: SidebarItemID) -> LiveTabState { liveState[itemID] ?? LiveTabState() }

    public var activeItem: SidebarItem? { activePane.flatMap { item($0.itemID) } }

    public var activeTab: (any EngineTab)? { activePane.flatMap { tabsByItem[$0.itemID] } }

    /// The title to show: a person's rename wins, then the live page title, then the address.
    ///
    /// A **blank** tab is the one special case: the engine reports its page as `about:blank`, which is
    /// an implementation detail rather than a title, so a tab with no address and no real title reads
    /// as "New Tab".
    public func displayTitle(for item: SidebarItem) -> String {
        if let custom = item.customTitle, !custom.isEmpty { return custom }
        let title = live(item.id).title
        if Self.isBlankAddress(item.url), title.isEmpty || title == "about:blank" {
            return "New Tab"
        }
        return title.isEmpty ? item.content.fallbackTitle : title
    }

    /// Whether an address is "no page yet" — absent, or the engine's own blank page.
    public static func isBlankAddress(_ url: URL?) -> Bool {
        guard let url else { return true }
        return url.scheme?.lowercased() == "about"
    }

    /// Whether a text field currently holds the keyboard focus — the omnibox, the find bar, the palette's
    /// search field: anything SwiftUI backs with an `NSTextField`.
    ///
    /// This was hardcoded `false`, which is why `cmd.undo`/`cmd.redo` now require `noEditableTextFocus` and
    /// yet quietly did the wrong thing until the value was real: the app's undo stole ⌘Z from a focused field.
    /// Measured rather than supposed — with the address bar focused and a non-empty undo stack, ⌘Z closed a
    /// tab instead of undoing the typing.
    ///
    /// A focused field editor *is* an `NSTextView`, which is exactly what a focused `NSTextField` installs. A
    /// page's own text input lives inside CEF's view and is not one, so typing into a *page* still leaves ⌘Z
    /// with the app — which is the intended split, not a loophole.
    ///
    /// `NSApp` is read rather than `NSApplication.shared` so that a test process which never created an
    /// application reports "not editing" instead of instantiating one.
    private var isEditingText: Bool {
        guard let app = NSApp else { return false }
        return app.keyWindow?.firstResponder is NSTextView
    }

    /// Whether the terminal dock holds the keyboard (`TERMINAL-PANEL.md` T2).
    ///
    /// Asked by **identifier**, not by type: the terminal is a SwiftTerm view and this file must not
    /// (and does not) import SwiftTerm — `TerminalKit` stamps `TerminalFocus.marker` on it and this
    /// reads that back. `NSApp` is read rather than `NSApplication.shared`, like ``isEditingText``, so
    /// a test process that never created an application reports "no" instead of instantiating one.
    private var isTerminalFocused: Bool {
        guard let responder = NSApp?.keyWindow?.firstResponder as? NSView else { return false }
        return responder.identifier?.rawValue == TerminalFocus.marker
    }

    public var commandContext: CommandContext {
        let state = activeItem.map { live($0.id) }
        return CommandContext(
            hasActiveTab: activeTab != nil,
            canGoBack: state?.canGoBack ?? false,
            canGoForward: state?.canGoForward ?? false,
            isLoading: state?.isLoading ?? false,
            archiveCount: workspace.archive.count,
            hasEditableTextFocus: isEditingText,
            hasTerminalFocus: isTerminalFocused,
            supportsSplitView: panes.count > 1,
            hasAgentDrivenTab: activeItem.map { isAgentDriven($0.id) } ?? false,
            canUndo: undoStack.canUndo,
            canRedo: undoStack.canRedo
        )
    }

    // MARK: Engine tab lifecycle

    /// Creates (or adopts) the engine browser for an item.
    ///
    /// Called from the pane's host view once it is in a window — CEF cannot create a browser
    /// before then. Returning an existing tab is deliberate: SwiftUI rebuilds the host view, and
    /// the host adopts the tab's view rather than creating a second browser for the same item.
    public func makeTab(for itemID: SidebarItemID, in container: NSView, bounds: CGRect) -> (any EngineTab)? {
        if let existing = tabsByItem[itemID] {
            return existing
        }
        return createTab(for: itemID, in: container, bounds: bounds)
    }

    /// Gives an item a live browser whether or not anything is displaying it.
    ///
    /// This is the entry point the agent surface needs: it makes *drive tab X* work for a tab that
    /// is not the active pane, and for one whose window is not even open. Such a tab gets its
    /// browser in the background host, because windowed CEF requires a parent view that is already
    /// in *a* window — and "no pane view" would otherwise mean "no browser", which means nothing to
    /// drive.
    ///
    /// A visible pane adopts the existing tab subtree. The browser and its live DOM survive
    /// the move, including unfinished forms prepared while the person used another space.
    ///
    /// Returns `nil` for an item that cannot have a browser at all — an easel, a document.
    @discardableResult
    public func ensureTab(for itemID: SidebarItemID) -> (any EngineTab)? {
        if let existing = tabsByItem[itemID] { return existing }
        let host = ensureBackgroundHost()
        return createTab(for: itemID, in: host, bounds: host.bounds)
    }

    /// The engine tab for an item, if one exists. Does not create anything.
    public func tab(for itemID: SidebarItemID) -> (any EngineTab)? { tabsByItem[itemID] }

    /// The item a live tab handle names, if this controller holds the browser.
    ///
    /// The inverse of ``tab(for:)``, and internal because only the window registry needs it: a
    /// `select_page_session` naming a `tb_…` handle must reach the controller that owns the browser,
    /// and that mapping is this controller's private `itemByTab`.
    func item(forEngineTab tabID: EngineTabID) -> SidebarItemID? { itemByTab[tabID] }

    private func createTab(
        for itemID: SidebarItemID,
        in container: NSView,
        bounds: CGRect
    ) -> (any EngineTab)? {
        guard case .tab(let content)? = workspace.item(itemID)?.content else { return nil }
        let url = content.url ?? URL(string: "about:blank")!

        // The **space's** profile, not the controller's default. The model has carried a profile per
        // space all along and nothing consulted it, so every tab — the agent's included — was created in
        // one context and per-profile isolation could not have worked however the profiles were made.
        let spaceProfile = workspace.spaceContaining(item: itemID)?.profileID ?? defaultProfileID
        let tab = engine.makeTab(
            in: container, bounds: bounds, profile: spaceProfile, initialURL: url
        )
        tab.delegate = self
        tabsByItem[itemID] = tab
        itemByTab[tab.id] = itemID
        var initialState = LiveTabState()
        initialState.isLoading = tab.state.isLoading
        initialState.url = tab.state.url
        initialState.title = tab.state.title
        liveState[itemID] = initialState
        setEngineTabID(tab.id, for: itemID)
        return tab
    }

    private func ensureBackgroundHost() -> NSView {
        if let backgroundHost { return backgroundHost }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 768),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.hasShadow = false
        window.collectionBehavior = [.auxiliary, .ignoresCycle]

        let host = NSView(frame: window.contentLayoutRect)
        host.autoresizingMask = [.width, .height]
        window.contentView = host

        backgroundHostWindow = window
        backgroundHost = host
        return host
    }

    private func setEngineTabID(_ tabID: EngineTabID?, for itemID: SidebarItemID) {
        guard let space = workspace.spaceContaining(item: itemID) else { return }
        workspace.updateSpace(space.id) { space in
            for tier in SidebarTier.allCases {
                var items = space.items(in: tier)
                guard let index = items.firstIndex(where: { $0.id == itemID }) else { continue }
                if case .tab(var content) = items[index].content {
                    content.engineTabID = tabID
                    items[index].content = .tab(content)
                    space.setItems(items, in: tier)
                }
            }
        }
    }

    // MARK: Navigation

    /// Shows an item in the active pane — what clicking a sidebar entry does.
    ///
    /// If another pane already shows it, that pane is activated instead of duplicating the item
    /// into a second pane: two panes rendering the same tab is almost never what someone means.
    public func select(item itemID: SidebarItemID, inPane paneID: PaneID? = nil) {
        guard let spaceID = activeSpace?.id, let target = paneID ?? activePane?.id else { return }

        // A person choosing a row is a person interacting with the pane it lands in, so the agent's ring
        // goes — the sidebar's last-acted mark is what survives this (D7).
        clearAgentCursor()

        if let existing = panes.first(where: { $0.itemID == itemID && $0.id != target }) {
            workspace.updateSpace(spaceID) { $0.activePaneID = existing.id }
            syncOmnibox(itemID: itemID, origin: .person)
            activatePageSession(for: itemID)
            return
        }

        // Written into the space, because the space owns the pane. Asking the window to do it would
        // be asking a different object to edit one it no longer holds.
        workspace.updateSpace(spaceID) { space in
            guard let index = space.content.firstIndex(where: { $0.id == target }) else { return }
            space.content[index].itemID = itemID
            space.activePaneID = target
        }
        syncOmnibox(itemID: itemID, origin: .person)
        activatePageSession(for: itemID)
    }

    public func activate(pane paneID: PaneID) {
        guard let spaceID = activeSpace?.id else { return }
        workspace.updateSpace(spaceID) { $0.activePaneID = paneID }
        syncOmnibox(itemID: activePane?.itemID, origin: .person)
        activatePageSession(for: activePane?.itemID)
    }

    /// Activates the pane a click at `point` (in **window** coordinates) landed in.
    ///
    /// Hit-tested against each pane's *engine* view rather than the SwiftUI wrapper, because that view
    /// is the thing occupying the pane — and the thing that swallows the click, which is why the
    /// `.onTapGesture` in the view never ran. See `ActivatePaneOnClick`.
    ///
    /// Returns early when the click is already in the active pane, so a normal click in the pane you
    /// are using does not churn the model — or rewrite the omnibox text — on every mouse-down.
    ///
    /// A click in a page also clears the agent's ring (D7): the ring is a mark the person summons by being
    /// in the agent's space, not a sticker that outlives their first touch of the page. That happens even
    /// when the clicked pane was already active, which is the single-pane case where there is nothing to
    /// activate — otherwise the ring would survive every click in the commonest layout.
    public func activatePane(at point: CGPoint, in window: NSWindow?) {
        guard let window else { return }
        // Modal chrome lies over the native page's rectangle. Its clicks are person UI actions,
        // not page input, so closing the sharing panel must not immediately undo the handoff.
        guard !isPalettePresented, !isQuickSwitchPresented,
              !isSettingsPresented, !isHistoryPresented, !isBookmarksPresented,
              !isAgentFeedbackPresented, !isDownloadsPresented,
              !isArchivePresented, !isShortcutsPresented, !isUpdatePresented else { return }

        for pane in panes {
            guard expandedPaneID == nil || expandedPaneID == pane.id,
                  let view = tabsByItem[pane.itemID]?.view, view.window === window,
                  !view.isHiddenOrHasHiddenAncestor else { continue }
            // `convert(_:to: nil)` yields window coordinates with the same bottom-left origin as
            // `NSEvent.locationInWindow`, so the two are directly comparable.
            guard view.convert(view.bounds, to: nil).contains(point) else { continue }
            if isAgentDriven(pane.itemID) {
                guard pendingTakeoverItemID == pane.itemID else {
                    // First click in a tab an agent is driving: show what the next click will do,
                    // and leave authority exactly where it is. See `pendingTakeoverItemID`.
                    requestTakeover(of: pane.itemID)
                    clearAgentCursor()
                    if panes.count > 1, pane.id != activePane?.id { activate(pane: pane.id) }
                    return
                }
                confirmTakeover()
            } else {
                cancelTakeover()
                personInteracted(with: pane.itemID)
            }
            clearAgentCursor()
            if panes.count > 1, pane.id != activePane?.id { activate(pane: pane.id) }
            return
        }
    }

    public func openTab(url: URL?, in tier: SidebarTier = .unpinned, spaceID requestedSpace: SpaceID? = nil) {
        // The space is a parameter, not always the active one, because the agent surface advertises
        // `space_id` and `OpenTabEdit` already took one — the only thing hardcoding the active space
        // was this line. An advertised argument the implementation ignored would be worse than not
        // offering it.
        guard let spaceID = requestedSpace ?? activeSpace?.id else { return }

        // A tab opened *without* an address lands on the configured new-tab page. A tab opened
        // *with* one is honoured as given — including the URL a page asked for on `target=_blank`.
        let target = url ?? settings.newTabURL

        // Captured before the edit so the created item can be identified after it — `openTab` returns
        // nothing because the UI does not need the id, while the event does.
        let existing = Set(workspace.space(spaceID)?.allItems.map(\.id) ?? [])

        guard undoStack.perform(OpenTabEdit(spaceID: spaceID, url: target, tier: tier), on: &workspace) else {
            note("Could not open a tab")
            return
        }
        persist()
        if let created = workspace.space(spaceID)?.allItems.first(where: { !existing.contains($0.id) }) {
            report(.tabCreated(TabCreatedEvent(
                tabID: created.id,
                spaceID: spaceID,
                profileID: workspace.space(spaceID)?.profileID ?? defaultProfileID,
                url: created.url?.absoluteString,
                title: created.title
            )))
        }
        guard let target else {
            note("New tab")
            return
        }
        note("Opened \(target.host() ?? target.absoluteString)")
    }

    /// Puts the cursor in the address bar, with the address selected. A **request**: the view owns focus,
    /// and this only tells it to look.
    ///
    /// Called by the New Tab command and by Focus Address Bar — and deliberately **not** by `openTab`,
    /// which is the bug this fixes twice over. `openTab` is the single path for every new tab, so putting
    /// the focus request inside it meant the cursor only landed in the address bar when the new tab had
    /// no address at all (set a new-tab URL and ⌘T stopped focusing, which is not what Chrome does), **and**
    /// it meant an agent's `open_tab` and a page's `target=_blank` stole the person's focus — the exact
    /// intrusion `AGENT-SURFACE.md` §8 exists to prevent. Focus belongs to the command that a *person*
    /// invoked.
    public func focusAddressBar() {
        personEditorIntentGeneration &+= 1
        // Show the toolbar first, because a focus request against a bar that is not in the view
        // tree is dropped: ⌘L on a hidden toolbar must never leave you looking at an unfocused bar,
        // which is indistinguishable from the key doing nothing.
        if !isToolbarVisible { isToolbarVisible = true }
        // Deliberately no `note`: focusing the address bar is not an event worth reporting, and writing
        // to the status bar here would overwrite whatever it last said.
        omniboxFocusRequest += 1
    }

    /// Asks the sidebar to scroll to the active row. A **request**: the view owns the scroll
    /// position and works out which row to show from ``activePane``; this only says *when* to
    /// scroll.
    public func revealActiveTab() {
        revealRequestToken += 1
    }

    /// Points a blank startup tab at the configured homepage.
    ///
    /// Only called on a *fresh* workspace, and only when the tab has no address of its own: a
    /// restored session must not be navigated away from the page the person left open. Done
    /// before the first pane's browser is created, so it starts on the homepage instead of
    /// visibly bouncing off a blank page.
    public func applyHomepageIfBlank() {
        guard let homepage = settings.homepage,
              let itemID = activePane?.itemID,
              item(itemID)?.url == nil
        else { return }
        setURL(homepage, for: itemID)
    }

    /// Points an item at a URL without changing what the person is looking at.
    ///
    /// Addressing by item rather than by "the active pane" *is* the requirement: an agent must be
    /// able to drive a tab that is not selected, in a window that is not frontmost, without pulling
    /// attention to it. The omnibox is therefore only rewritten when the target *is* the active
    /// pane — otherwise navigating a background tab would edit the address bar out from under
    /// whoever was reading it.
    ///
    /// A tab with no browser gets one, in the background host. That is deliberate rather than a
    /// side effect worth avoiding: "navigate tab X" is not an instruction anyone issues about a tab
    /// they did not intend to exist.
    ///
    /// `origin` decides whether the address bar follows. It defaults to ``OmniboxOrigin/person``
    /// because the common caller *is* the person (the omnibox, a link, a command); an agent verb passes
    /// ``OmniboxOrigin/agent`` so its navigation never rewrites the person's bar, even when the tab it
    /// drives happens to be the one on screen (G8).
    public func navigate(itemID: SidebarItemID, to url: URL, origin: OmniboxOrigin = .person) {
        // Record first, so the address is durable whichever happens next. The model is what a later
        // browser creation reads, and that is why this works regardless of ordering.
        setURL(url, for: itemID)

        if let tab = tabsByItem[itemID] {
            tab.load(url)
        } else {
            ensureTab(for: itemID)?.load(url)
        }

        if itemID == activePane?.itemID {
            syncOmnibox(itemID: itemID, origin: origin)
        }

        // The act loop's "I asked for this, now I wait" half. Emitted from *our* navigation intent
        // rather than from the engine's loading transition, so it means "this program asked for it";
        // a navigation the *page* started reports its finish but not its start, which is the honest
        // boundary of what this hook knows.
        if let host = profileHosting(itemID) {
            report(.navigationStarted(NavigationEvent(
                tabID: itemID, profileID: host.profile, url: url.absoluteString, title: ""
            )))
        }
    }

    public func navigateActive(to url: URL) {
        guard let itemID = activePane?.itemID else { return }
        navigate(itemID: itemID, to: url)
    }

    /// Reloads an item, giving it a browser if it has none — a reload is how an agent asks for a
    /// tab to be made real and loaded.
    public func reload(itemID: SidebarItemID, ignoringCache: Bool = false) {
        if let tab = tabsByItem[itemID] {
            tab.reload(ignoringCache: ignoringCache)
        } else {
            ensureTab(for: itemID)
        }
    }

    /// The person's own Go Back, addressed by item — what the error page and the toolbar both call.
    /// No agent authority is involved: this is the same `tab.goBack()` the menu performs.
    public func goBack(itemID: SidebarItemID) {
        tabsByItem[itemID]?.goBack()
    }

    /// Stops an item's load. Never creates a browser: there is nothing to stop in one that does not
    /// exist, and creating one purely to stop it would be absurd.
    public func stopLoading(itemID: SidebarItemID) {
        tabsByItem[itemID]?.stopLoading()
    }

    public func submitOmnibox() {
        // The engine choice is a pass-through, not a new heuristic: `Omnibox` already resolves
        // search-vs-URL and takes a template with a `%s` placeholder.
        guard let url = Omnibox.url(
            for: omniboxText,
            searchTemplate: settings.searchEngine.searchTemplate
        ) else { return }
        // Enter is the person **committing** the field, so it is no longer half-typed. Recording what
        // they submitted as the controller's last write is what lets the navigation below canonicalise
        // it and lets the next automatic refresh through; without it the submitted text would read as
        // dirty for the rest of the session and the bar would stop following tab switches (G8).
        lastProgrammaticOmniboxWrite = omniboxText
        navigateActive(to: url)
    }

    /// Puts the address bar back to the address the active tab is *actually* showing.
    ///
    /// Chrome does this when you click away from a half-typed address, and it is not cosmetic: without
    /// it the bar keeps your abandoned typing, so the next ⌘L reads as though the page changed — the
    /// field is lying about where you are, which is the one thing an address bar must never do. It is
    /// also what Escape means while the field has focus.
    ///
    /// This is the person's **explicit** revert, so it bypasses the dirty guard that
    /// ``syncOmnibox(itemID:origin:)`` enforces: overwriting half-typed text is the whole point here.
    /// Both properties are written, so the field is clean afterwards and automatic refreshes resume.
    public func revertOmnibox() {
        omniboxText = Omnibox.displayString(for: activeItem?.url)
        lastProgrammaticOmniboxWrite = omniboxText
    }

    /// Whether the address bar has focus, mirrored here by the view.
    ///
    /// Focus is a view concern — a `FocusState` cannot live in an observable model — but Escape has to be
    /// decided *before* the key reaches either the menu or the page, and only the model is reachable from
    /// an event monitor. So the view mirrors its focus here and the monitor reads it.
    public var isOmniboxEditing = false { didSet { if oldValue != isOmniboxEditing { personEditorIntentGeneration &+= 1 } } }

    /// Bumped when something *outside* the view wants the address bar to give up focus — the same
    /// ask-don't-own idiom as ``omniboxFocusRequest``, and for the same reason.
    public private(set) var omniboxBlurRequest = 0

    /// Ends address-bar editing: gives up focus, and puts the real address back.
    ///
    /// Escape means this while you are editing, and **it deliberately does not mean "stop loading"**
    /// then. That is why it is decided here rather than left to the menu's Escape key equivalent — a key
    /// equivalent is consumed before the responder chain, so `.onExitCommand` alone would stop the load
    /// and leave your abandoned typing in the field.
    public func endOmniboxEditing() {
        guard isOmniboxEditing else { return }
        isOmniboxEditing = false
        revertOmnibox()
        omniboxBlurRequest += 1
    }

    /// Marks the field as clean after the person's own code path wrote it (a chosen suggestion,
    /// a typed submission). Same rule as ``submitOmnibox``: the last write is the last thing the
    /// controller did, so the next automatic refresh is allowed to follow.
    public func markOmniboxClean(_ text: String) {
        lastProgrammaticOmniboxWrite = text
    }

    /// Asks the view to blur the field. Bumped rather than set, for the same ask-don't-own
    /// reason as ``omniboxFocusRequest``.
    public func requestOmniboxBlur() {
        omniboxBlurRequest += 1
    }

    // MARK: Find in page

    /// Opens the find bar and asks its field to take focus — what ⌘F performs.
    ///
    /// Focus is a request rather than a write, exactly as for the address bar: the view owns focus, and
    /// a second ⌘F while the bar is already open must still move the cursor into the field, so the
    /// counter is bumped unconditionally rather than guarded on `isFindPresented`.
    public func showFindBar() {
        personEditorIntentGeneration &+= 1
        isFindPresented = true
        findFocusRequest += 1
    }

    /// Runs the current query against the active tab, in the given direction — what ⌘G and ⇧⌘G perform.
    ///
    /// **⌘G must have something to search.** With the bar closed and no query there is nothing to move
    /// to, and silently doing nothing reads as an unresponsive key — so this says so in the status bar
    /// instead. When the bar *is* open the query may simply be empty because the person has not typed
    /// yet; a note on every keystroke would be noise, so that case stays quiet.
    public func submitFind(forward: Bool) {
        guard !findQuery.isEmpty else {
            if !isFindPresented { note("Press ⌘F to find in the page") }
            return
        }
        guard let tab = activeTab else {
            note("Nothing to search")
            return
        }
        tab.find(findQuery, forward: forward, matchCase: false)
    }

    /// Closes the find bar.
    ///
    /// Dismissal ends the engine's find session as **best effort**, by issuing an empty search — the
    /// kit exposes no `StopFinding`, so this is the closest verb available and *not* a promise that the
    /// highlight is cleared. Saying otherwise would be a comment claiming behaviour nothing here can
    /// observe; whether the highlight goes is unverified from this seam.
    public func dismissFind() {
        guard isFindPresented else { return }
        isFindPresented = false
        activeTab?.find("", forward: true, matchCase: false)
    }

    private func setURL(_ url: URL, for itemID: SidebarItemID) {
        // No-op when unchanged. `didUpdate` fires on every progress tick, so without this guard
        // every page load would rewrite the workspace file dozens of times.
        guard item(itemID)?.url != url else { return }
        guard let space = workspace.spaceContaining(item: itemID) else { return }
        workspace.updateSpace(space.id) { space in
            for tier in SidebarTier.allCases {
                var items = space.items(in: tier)
                guard let index = items.firstIndex(where: { $0.id == itemID }) else { continue }
                if case .tab(var content) = items[index].content {
                    content.url = url
                    items[index].content = .tab(content)
                    space.setItems(items, in: tier)
                }
            }
        }
        persist()
    }

    // MARK: Commands

    public func perform(_ id: CommandID) {
        perform(id, target: activePane?.itemID)
    }

    /// Executes a command against a specific item.
    ///
    /// The `target` is what makes a context menu honest. Before this overload, `pin`, `archive`
    /// and `copy` always meant *the active pane's item* — so right-clicking a background tab and
    /// choosing Pin would have pinned a different tab, which reads as the app ignoring you.
    /// Defaulting to the active item in the overload above keeps every existing call site correct.
    public func perform(_ id: CommandID, target: SidebarItemID?) {
        recordCommandUsage(id)
        personEditorIntentGeneration &+= 1
        let title = registry.command(id)?.title ?? id.rawValue

        switch id.rawValue {
        case "cmd.showCommandPalette":
            isPalettePresented = true
        case "cmd.newTab":
            openTab(url: nil)
            // The cursor in the address bar is the whole difference between "ready" and "is it broken?"
            // — every browser does it and its absence is felt immediately. It is asked for *here*, by
            // the command a person invoked, rather than inside `openTab` (see `focusAddressBar`).
            focusAddressBar()
        case "cmd.focusAddressBar":
            focusAddressBar()

        // Print is the engine's dialog; the controller only chooses the tab. Save is a PDF because
        // that is the artifact CEF can actually produce — a "webpage, complete" save is not on the
        // seam, and a command whose name promised one would be lying.
        case "cmd.print":
            guard let target, let tab = tabsByItem[target] else { break }
            tab.printPage()
            note("Opening print dialog…")

        case "cmd.savePageAs":
            guard let target, tabsByItem[target] != nil else { break }
            presentSavePagePanel(for: target)

        case "cmd.preferences":
            isSettingsPresented = true
        case "cmd.checkForUpdates":
            isUpdatePresented = true
            checkForUpdates()

        case "cmd.exportDiagnostics":
            Task { await exportDiagnostics() }

        // The cheat-sheet is opened as its own overlay rather than routed through the palette, and
        // its contents are generated (`CommandCatalog.shortcutSheet`) so this case only shows it —
        // there is nothing here to keep in step with the bindings.
        case "cmd.essentialKeyboardShortcuts":
            isShortcutsPresented = true

        // Find's three, one command each so the menu bar can claim ⌘F, ⌘G and ⇧⌘G as separate rows.
        // All three land on the controller's own verbs rather than the engine directly: ⌘G has to say
        // "nothing to search" when it has nothing, and that decision belongs where the query lives.
        case "cmd.find":
            showFindBar()
        case "cmd.findNext":
            submitFind(forward: true)
        case "cmd.findPrevious":
            submitFind(forward: false)

        // We deliberately do not put Quit in our own app menu (see `CommandMenuBar`), because SwiftUI
        // already provides it and ⌘Q works. But "we delegated it" is not "it does nothing": without a
        // case here, ⌘K would list Quit and claim it was not built.
        case "cmd.quit":
            NSApp.terminate(nil)

        case "cmd.closeWindow":
            _ = closeWindow()

        // Minimize was shadowing a *working* SwiftUI item with an inert one: SwiftUI's Window menu
        // already offers it (⌘M), and our File-menu declaration comes first, so ours won the key and
        // did nothing. Implementing it is the fix that keeps the registry authoritative, and it is
        // trivially reversible.
        case "cmd.minimize":
            NSApp.keyWindow?.miniaturize(nil)

        // Full screen is a **window** command, and the window is the one this controller draws into.
        // The old implementation targeted `NSApp.keyWindow`; a panel or the status item can be key
        // while the person presses ⌃⌘F, and a window command aimed at the wrong window is how the
        // measured `1 → 2 → 0` loss happened. `WindowAccessor` binds the target once, and the live
        // smoke (`FullScreenSmoke`) asserts the same window survives a round trip.
        case "cmd.toggleFullScreen":
            toggleFullScreen()

        // `cmd.closeWindow` is deliberately *not* implemented here — see ROADMAP (M3 gaps). It
        // claims ⌘W, it comes before SwiftUI's own Close, and closing the window would strand the
        // app with no window (⌘N is unimplemented too). Dead ⌘W is bad; a ⌘W that appears to quit
        // the browser is worse, and the real fix is a menu-group change, not a one-liner.

        // Every one of these now acts on the *target* item rather than on whatever pane happens to
        // be active. The overload above defaults the target to the active pane, so the menu bar and
        // the palette behave exactly as before; a context menu or the agent surface can name a
        // different tab, which is what makes driving a background tab possible at all.
        case "cmd.reload":
            guard let target else { break }
            reload(itemID: target, ignoringCache: false); note("Reloading")
        case "cmd.forceReload":
            guard let target else { break }
            reload(itemID: target, ignoringCache: true); note("Force reloading")
        case "cmd.stopLoading":
            guard let target else { break }
            stopLoading(itemID: target); note("Stopped")
        case "cmd.back":
            guard let target, let tab = tabsByItem[target] else { break }
            tab.goBack(); note("Back")
        case "cmd.forward":
            guard let target, let tab = tabsByItem[target] else { break }
            tab.goForward(); note("Forward")

        case "cmd.zoomIn": adjustZoom(by: 0.25)
        case "cmd.zoomOut": adjustZoom(by: -0.25)
        case "cmd.zoomActualSize": setZoom(0)
        case "cmd.cyclePaneWidth": cyclePaneWidth(itemID: target)

        // Pane verbs, all addressed by the **target** the caller carried — the row a context menu
        // was opened on. Each previously meant the active pane, which is fine from the menu bar but
        // wrong from a right-click: closing or resizing a pane other than the one you clicked is the
        // failure `perform(_:target:)` exists to prevent.
        case "cmd.addSplitView":
            duplicateTab(itemID: target)
        case "cmd.toggleSplitOrientation":
            toggleSplitOrientation(inSpaceOf: target)
        case "cmd.togglePaneFocus":
            if let target {
                guard let pane = panes.first(where: { $0.itemID == target }) else { break }
                _ = togglePaneFocus(paneID: pane.id)
            } else { _ = togglePaneFocus() }
        case "cmd.equalizePanes":
            _ = equalizePanes()
        case "cmd.closeSplitPane":
            guard let target else { note("Nothing to close"); break }
            closePane(showing: target)
        case "cmd.archiveTab":
            guard let target else { note("Nothing to archive"); break }
            closePane(showing: target)
        case "cmd.reopenClosedTab":
            restoreLastArchived()
        case "cmd.clearUnpinnedTabs":
            clearUnpinnedTabs()
        case "cmd.nextTab": cycleTab(by: 1)
        case "cmd.previousTab": cycleTab(by: -1)
        case "cmd.nextPane": focusPane(by: 1)
        case "cmd.previousPane": focusPane(by: -1)
        case "cmd.selectTab1": selectTab(at: 1)
        case "cmd.selectTab2": selectTab(at: 2)
        case "cmd.selectTab3": selectTab(at: 3)
        case "cmd.selectTab4": selectTab(at: 4)
        case "cmd.selectTab5": selectTab(at: 5)
        case "cmd.selectTab6": selectTab(at: 6)
        case "cmd.selectTab7": selectTab(at: 7)
        case "cmd.selectTab8": selectTab(at: 8)
        case "cmd.selectTab9": selectTab(at: 9)

        case "cmd.moveToFavourites":
            guard let target else { note("Nothing to promote"); break }
            moveToFavourites(itemID: target)

        case "cmd.pinTab":
            guard let target else { note("Nothing to pin"); break }
            togglePin(itemID: target)

        case "cmd.muteTab":
            toggleMute(itemID: target)

        case "cmd.undo":
            if undoStack.undo(on: &workspace) {
                _ = restorePaneLayout()
                persist()
                note("Undid \(undoStack.redoName ?? "change")")
            } else {
                note("Nothing to undo")
            }

        case "cmd.redo":
            if undoStack.redo(on: &workspace) {
                _ = restorePaneLayout()
                persist()
                note("Redid \(undoStack.undoName ?? "change")")
            } else {
                note("Nothing to redo")
            }

        case "cmd.newWindow":
            windowCreator?()

        case "cmd.newLittleWindow":
            littleWindowCreator?()

        case "cmd.newSpace":
            newSpace()
        case "cmd.newIncognitoWindow":
            newPrivateSpace()
        case "cmd.nextSpace": cycleSpace(by: 1)
        case "cmd.previousSpace": cycleSpace(by: -1)
        case "cmd.newFolder": newFolder()
        case "cmd.collapseAllFolders": collapseAllFolders()
        case "cmd.expandAllFolders": expandAllFolders()
        case "cmd.manageSpaces": openSpaceManager()
        case "cmd.renameSpace": openSpaceManager(focusActive: true)

        case "cmd.toggleSidebar":
            isSidebarVisible.toggle()
            note(isSidebarVisible ? "Sidebar shown" : "Sidebar hidden")

        case "cmd.toggleToolbar":
            isToolbarVisible.toggle()
            note(isToolbarVisible ? "Toolbar shown" : "Toolbar hidden")

        // The terminal dock. Person-only and session-scoped — see `isTerminalPresented`. Nothing an
        // agent does opens it, and the shell it starts is not on the agent surface.
        case "cmd.toggleTerminal":
            isTerminalPresented.toggle()
            note(isTerminalPresented ? "Terminal shown" : "Terminal hidden")

        // The agent bar is person-opened (D1/D2), so this is its only opener besides the bar's own
        // close control. It changes nothing about the person's space, pane, tab or focus.
        case "cmd.agentWork":
            if personTurns.isPresented { closeAgentWorkPanel() }
            else { openAgentWorkPanel() }

        // The cooperation model's three real actions, as commands. They existed only as buttons
        // inside the panel, so they could not be searched, bound or discovered.
        case "cmd.shareTabWithAgent":
            openCooperationControls()

        case "cmd.takeOverTab":
            guard let itemID = activeItem?.id, isAgentDriven(itemID) else {
                note("No agent is driving this tab")
                return
            }
            takeOverTab(itemID)
            note("You have this tab")

        case "cmd.toggleAgentPause":
            if cooperation.isPaused { resumeAgents(); note("Agent resumed") }
            else { pauseAgents(); note("Agent paused") }

        case "cmd.quickSwitch":
            quickSwitchQuery = ""
            isQuickSwitchPresented = true

        case "cmd.askAgent":
            if selection != nil { askAboutSelection() }
            else { Task { await askAboutCurrentPage() } }

        case "cmd.revealCurrentTab":
            revealActiveTab()

        case "cmd.viewHistory":
            historyQuery = ""
            isHistoryPresented = true

        case "cmd.addBookmark":
            toggleBookmarkForActiveTab()

        case "cmd.viewBookmarks":
            bookmarksQuery = ""
            isBookmarksPresented = true

        case "cmd.viewAgentFeedback":
            agentFeedbackQuery = ""
            isAgentFeedbackPresented = true

        case "cmd.importFromBrowser":
            beginBrowserImport()

        case "cmd.newProfile", "cmd.changeProfile":
            openProfileSwitcher()

        case "cmd.viewDownloads":
            isDownloadsPresented = true

        case "cmd.viewArchive":
            archiveQuery = ""
            isArchivePresented = true

        case "cmd.clearArchive":
            isArchivePresented = true
            isClearArchiveConfirmationPresented = true

        case "cmd.copyURL":
            copyURL(for: target, style: .plain)
        case "cmd.copyURLAsMarkdown":
            copyURL(for: target, style: .markdown)
        case "cmd.copyURLAsQuote":
            copyURL(for: target, style: .quote)

        default:
            // A drift detector as much as a message. `CommandCatalog.unimplemented` is hand-kept, so
            // the two lists can fall out of step. The *visible* half of that risk — a working command
            // drawn greyed out — needs no check because somebody notices at once; this catches the
            // silent half, where a dead command is not declared and so still looks available.
            if CommandCatalog.isUnimplemented(id) {
                note("“\(title)” is not built yet")
            } else {
                note("“\(title)” does nothing and is not declared unimplemented — catalogue bug")
            }
        }
    }

    /// Teaches ⌘K's ordering from the one place every surface performs a command.
    ///
    /// Unimplemented commands are skipped: they cannot run, so counting them would push a
    /// "Not built yet" entry up the resting list every time someone tried it.
    private func recordCommandUsage(_ id: CommandID) {
        guard !CommandCatalog.isUnimplemented(id) else { return }
        commandUsage.record(id)
        commandUsageStore?.save(commandUsage)
    }

    /// The three forms an address can be copied in.
    ///
    /// One enum rather than a `Bool` per form, because the third form made "a pair of booleans" the
    /// shape that fails: `asMarkdown: true, asQuote: true` has no meaning and nothing would stop it
    /// being written. The forms are exclusive by construction.
    private enum CopyStyle { case plain, markdown, quote }

    /// Copies an item's address in the requested form.
    ///
    /// Takes the item rather than assuming the active one, because the sidebar's context menu
    /// offers "Copy URL" on a tab the person may not have selected — and copying the wrong
    /// address is worse than copying nothing, so a missing item says so instead of guessing.
    private func copyURL(for itemID: SidebarItemID?, style: CopyStyle) {
        guard let item = itemID.flatMap({ item($0) }), let url = item.url else {
            note("Nothing to copy")
            return
        }
        let text: String
        let confirmation: String
        switch style {
        case .plain:
            text = url.absoluteString
            confirmation = "Copied \(url.absoluteString)"
        case .markdown:
            text = "[\(displayTitle(for: item))](\(url.absoluteString))"
            confirmation = "Copied as Markdown"
        case .quote:
            // A quotation that carries its own source: the title in typographic quotes, then the
            // address on its own line. That is the shape a citation has to have to survive being
            // pasted somewhere else — a bare URL loses what it was, and a bare title loses where.
            text = "“\(displayTitle(for: item))”\n\(url.absoluteString)"
            confirmation = "Copied as quote"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        note(confirmation)
    }

    // MARK: Pane operations

    /// Rotates the nearest split containing the addressed pane. Other groups keep their direction.
    public func toggleSplitOrientation(inSpaceOf itemID: SidebarItemID?) {
        guard let space = activeSpace else { note("Split a tab first"); return }
        let addressed: ContentPane?
        if let itemID { addressed = space.content.first(where: { $0.itemID == itemID }) }
        else { addressed = activePane }
        guard let pane = addressed,
              togglePaneGroup(paneID: pane.id) else {
            note("Split a tab first")
            return
        }
    }

    public func canPlacePaneItem(_ itemID: SidebarItemID, relativeTo paneID: PaneID) -> Bool {
        guard let space = activeSpace, case .tab? = space.item(itemID)?.content,
              let target = space.content.first(where: { $0.id == paneID }) else { return false }
        return target.itemID != itemID
    }

    /// A pane/tab drop is one person-owned layout edit. No browser is opened or recreated.
    @discardableResult
    public func placePaneItem(_ itemID: SidebarItemID, relativeTo paneID: PaneID,
                              position: PaneDropPosition) -> Bool {
        guard let space = activeSpace, canPlacePaneItem(itemID, relativeTo: paneID) else { return false }
        return performPaneLayoutAction(.place(itemID: itemID, relativeTo: paneID, position: position),
                                       in: space.id)
    }

    @discardableResult
    public func togglePaneGroup(paneID: PaneID) -> Bool {
        guard let space = activeSpace, space.content.contains(where: { $0.id == paneID }) else { return false }
        return performPaneLayoutAction(.toggle(paneID: paneID), in: space.id)
    }

    @discardableResult
    public func resizePaneSplit(id: String, fraction: Double) -> Bool {
        guard let space = activeSpace, fraction.isFinite, fraction > 0, fraction < 1 else { return false }
        return performPaneLayoutAction(.resize(splitID: id, fraction: fraction), in: space.id)
    }

    private func performPaneLayoutAction(_ action: PaneLayoutAction, in spaceID: SpaceID) -> Bool {
        guard undoStack.perform(PaneLayoutEdit(spaceID: spaceID, action: action), on: &workspace) else { return false }
        // Layout edits invalidate delayed context previews, but leave the active page, native
        // responder and unfinished address text alone. Every browser stays keyed to its item.
        personEditorIntentGeneration &+= 1
        clearSelection()
        clearAgentCursor()
        _ = restorePaneLayout()
        persist()
        return true
    }

    /// Moves focus to the next or previous pane, in layout order.
    ///
    /// It moves the **model's** active pane (`Space.activePaneID`) rather than a highlight in the
    /// view, and that is the whole design: the accent line, the omnibox and the agent surface all
    /// read `activePane`, so making the destination the active pane here is what makes them follow
    /// from one place. It routes through ``activate(pane:)`` — the same path a click takes — so the
    /// omnibox refresh and the persistence live in exactly one place rather than a second copy.
    ///
    /// **Wraps at both ends**, matching ``cycleTab(by:)`` and ``cycleSpace(by:)``: a cycle key that
    /// stopped at the last pane would be a key that sometimes does nothing, and "next" in a ring is
    /// the idiom all three share. The order is the space's `content` order — the same order the
    /// panes are drawn in — so "next" is well-defined for a row and a column alike.
    ///
    /// It refuses below two panes and says why — the same two-layer posture ``toggleSplitOrientation``
    /// takes: the `.supportsSplitView` requirement already greys the command out, and this guard is the
    /// backstop for a palette invocation that raced the requirement.
    public func focusPane(by delta: Int) {
        guard panes.count > 1 else {
            note("Split a tab first")
            return
        }
        let current = panes.firstIndex { $0.id == activePane?.id } ?? 0
        let next = (current + delta + panes.count) % panes.count
        activate(pane: panes[next].id)
    }

    /// Duplicates the tab at `itemID`: a new tab with the same address.
    ///
    /// In this model that also means a new **pane**, because `Workspace.openTab` creates the sidebar item and
    /// the pane that shows it together. That is the whole reason the command this backs is now titled
    /// "Duplicate Tab" rather than "Add Split View": a split is not a thing a command adds here, it is what
    /// having more than one tab *is*.
    ///
    /// Addressed by the **item** rather than the active pane, so a context menu duplicates the row that was
    /// right-clicked — duplicating a different tab than the one you clicked is the failure `perform(_:target:)`
    /// exists to prevent. `nil` (the menu bar and palette path) keeps the old meaning: duplicate the active
    /// tab, or open a blank one when there is nothing to copy.
    private func duplicateTab(itemID: SidebarItemID?) {
        guard let itemID,
              let url = item(itemID)?.url ?? live(itemID).url
        else {
            openTab(url: nil)
            return
        }
        openTab(url: url)
        note("Duplicated — \(panes.count) panes")
    }

    /// Pin/unpin, through a reversible edit.
    ///
    /// `MoveSidebarItemEdit` already captures the origin (tier *and* index) when it is applied,
    /// which is precisely what makes this undoable — a naive toggle cannot be, because it
    /// forgets where the item was.
    ///
    /// Takes the item rather than using the active one, so the sidebar's context menu pins the
    /// tab it was opened on. Note the tier arithmetic: a `.topApp` favourite is *not* `.pinned`,
    /// so choosing Pin on one moves it into the Pinned tier. That is the honest reading of the
    /// model's three tiers, and preferable to a special case that silently did nothing.
    private func togglePin(itemID: SidebarItemID) {
        let current = workspace.spaceContaining(item: itemID).flatMap { $0.tier(of: itemID) }
        let destination: SidebarTier = current == .pinned ? .unpinned : .pinned
        guard move(itemID: itemID, to: destination) else { return }
        note(destination == .pinned ? "Pinned" : "Unpinned")
    }

    /// Toggles a tab's muted state, and says which way it went.
    ///
    /// Addressed by **target** rather than the active pane, like every other verb reached from a context
    /// menu: the sidebar offers this on the row that was right-clicked, and muting a different tab than
    /// the one you clicked is the failure `perform(_:target:)` exists to prevent. The overload above
    /// defaults the target to the active pane, so the menu bar and the palette still mean "this tab".
    ///
    /// A tab with no browser is *not* given one. Muting a tab that is not loaded cannot silence anything
    /// — there is no audio — so saying "Nothing to mute" is the honest answer, and creating a browser
    /// purely to mute it would be a side effect nobody asked for.
    ///
    /// **The state is deliberately not written to the workspace.** Mute is engine state, not model
    /// state: the model has no field for it, and adding one would be a claim it cannot keep — the engine
    /// owns the switch, so a restore would have to re-apply a value the model merely *thinks* it holds.
    /// Nothing is reported as an event for the same reason: there is no durable fact here to announce.
    private func toggleMute(itemID: SidebarItemID?) {
        guard let itemID, let tab = tabsByItem[itemID], let tabItem = item(itemID) else {
            note("Nothing to mute")
            return
        }
        let muted = !tab.isMuted
        tab.setMuted(muted)
        let name = tabItem.url?.host() ?? displayTitle(for: tabItem)
        note(muted ? "Muted \(name)" : "Unmuted \(name)")
    }

    /// The one place a tab changes tier.
    ///
    /// Extracted when the agent surface needed a move between *any* two tiers. The two callers could
    /// only express `pinned <-> unpinned` and `anything -> topApp`, so an agent's
    /// `move_tab(to: "unpinned")` on a favourite would have needed **two** edits — and two edits is
    /// two undo entries for one action, which a single ⌘Z exposes as a half-undone tab.
    ///
    /// Returns whether anything changed, so each caller keeps its own user-facing note.
    @discardableResult
    private func move(itemID: SidebarItemID, to destination: SidebarTier) -> Bool {
        guard let space = workspace.spaceContaining(item: itemID),
              let tier = space.tier(of: itemID)
        else {
            // Verbatim from the original: it is the message the human already sees.
            note("That tab is not in this space")
            return false
        }
        guard tier != destination else { return false }

        let edit = MoveSidebarItemEdit(
            spaceID: space.id,
            itemID: itemID,
            destination: SidebarPosition(tier: destination, index: 0)
        )
        guard undoStack.perform(edit, on: &workspace) else { return false }
        persist()
        return true
    }

    /// Moves a sidebar item to a **position** in a tier — the drag gesture's one edit.
    ///
    /// Public because the sidebar's drag is a view concern that still has to go through the model's
    /// undoable path. `MoveSidebarItemEdit` captures the origin (tier *and* index) when it applies,
    /// so a reorder is one undoable entry rather than one per hovered row; the view computes the
    /// destination and this performs it once, on drop.
    ///
    /// A drop that changes nothing returns `false` and records nothing: without that check, ⌘Z would
    /// offer to undo a drag that never moved anything.
    @discardableResult
    public func move(itemID: SidebarItemID, to tier: SidebarTier, at index: Int) -> Bool {
        guard let space = workspace.spaceContaining(item: itemID),
              let currentTier = space.tier(of: itemID),
              let currentIndex = space.items(in: currentTier).firstIndex(where: { $0.id == itemID })
        else { return false }

        // `Space.move` shifts the destination left when the item is removed from the same tier above
        // it, so compare against the index it will *effectively* land at.
        let effective = (currentTier == tier && currentIndex < index) ? index - 1 : index
        guard currentTier != tier || effective != currentIndex else { return false }

        let edit = MoveSidebarItemEdit(
            spaceID: space.id,
            itemID: itemID,
            destination: SidebarPosition(tier: tier, index: index)
        )
        guard undoStack.perform(edit, on: &workspace) else { return false }
        persist()
        return true
    }

    /// Promotes a tab into the Favourites tier.
    ///
    /// The tier already existed, rendered, persisted and was written into every fixture — and
    /// nothing could put anything in it, so "Favourites" was a permanently empty section. A dead
    /// surface is worse than a missing one, because it looks like a feature that is failing.
    private func moveToFavourites(itemID: SidebarItemID) {
        if workspace.spaceContaining(item: itemID).flatMap({ $0.tier(of: itemID) }) == .topApp {
            note("Already a favourite")
            return
        }
        guard move(itemID: itemID, to: .topApp) else { return }
        note("Moved to Favourites")
    }

    /// Closes the pane showing `itemID`.
    ///
    /// Split out from the active-pane path so a context menu can archive a tab that is open in a
    /// pane without first having to select it — selecting it as a side effect of archiving it is
    /// exactly the kind of surprise that makes a menu feel unreliable.
    private func closePane(showing itemID: SidebarItemID) {
        guard let pane = panes.first(where: { $0.itemID == itemID }) else {
            note("That tab is not open in a pane")
            return
        }
        closePane(paneID: pane.id)
    }

    /// Closes a pane — **wherever it lives**, not only in the space the window happens to show.
    ///
    /// `enforcingLastPaneRule` exists because that rule is a *display* rule ("a window must keep
    /// something to show"), so it means something only for the space that is actually on screen. The
    /// agent's own space is normally shown by nothing, and the model explicitly allows a space with
    /// zero panes, so an agent may empty its own space without leaving the user looking at nothing.
    private func closePane(paneID: PaneID, enforcingLastPaneRule: Bool = true, origin: OmniboxOrigin = .person) {
        // Resolved first, because the private space is the one place the last-pane rule does not
        // apply: a space whose whole promise is "nothing survives" may be emptied, and the model
        // already allows a space with zero panes.
        let hosting = workspace.spaceContaining(pane: paneID)
        let isPrivate = hosting.map { isPrivateProfile($0.profileID) } ?? false

        if enforcingLastPaneRule && !isPrivate {
            // The product rule, applied to a user's intent: a window must keep something to show.
            // The model deliberately does not enforce this, because undo needs to reach zero.
            guard workspace.canClosePane(paneID) else {
                note("Cannot close the last tab")
                return
            }
        }

        // The pane is resolved through the **workspace**, not through `panes`. `panes` is the *active*
        // space's list, and a pane can belong to a space nothing is showing — the agent's space, most
        // importantly. Looking it up in `panes` left that pane's engine browser alive: nothing visible
        // broke, which is exactly why a leaked browser is worth this much comment.
        // Resolved *before* the archive, because afterwards the item is gone from the sidebar and there
        // is no longer a space to name in the event.
        let closing = hosting?.content.first(where: { $0.id == paneID })?.itemID
        let closingHost = closing.flatMap(profileHosting)
        // The tab is gone, so its reclaim attribution is too: a stale entry would make a later
        // reclaim try to close an id that no longer names anything.
        if let closing {
            clearAuthority(for: closing)
            // A closed tab's share must not outlive it: otherwise the one authority reader still
            // answers "lent" for an id nothing can address, and a later reclaim or handback acts on
            // a tab that is gone.
            cooperation.revoke(closing)
            if pendingTakeoverItemID == closing { pendingTakeoverItemID = nil }
            #if DEBUG
            Invariants.checkAuthorityCleared(
                itemID: closing,
                hasLocal: tabAuthorities[closing] != nil,
                hasShare: cooperation.sharedTabs[closing] != nil
            )
            #endif
        }

        // The browser goes with the pane. Undo re-creates it from the stored address rather than
        // resurrecting a torn-down one, which is why `ClosePaneEdit.revert` clears the handle.
        if let itemID = closing, let tab = tabsByItem[itemID] {
            // A browser still waiting for its native child needs a live parent window until
            // teardown finishes, even after its visible pane has left the view hierarchy.
            let retirementHost = ensureBackgroundHost()
            if tab.view.superview !== retirementHost { retirementHost.addSubview(tab.view) }
            tab.close()
            tabsByItem[itemID] = nil
            itemByTab[tab.id] = nil
        }

        // A private space closes without archiving: an archive entry is workspace state that is
        // written to disk, so archiving there would keep the URL the space exists to forget.
        let archiving = !isPrivate

        guard undoStack.perform(ClosePaneEdit(paneID: paneID, archiving: archiving), on: &workspace) else {
            note("Could not close that tab")
            return
        }
        if hosting?.id == activeSpace?.id {
            syncOmnibox(itemID: activePane?.itemID, origin: origin)
        }
        persist()
        if let closing, let host = closingHost {
            report(.tabClosed(TabClosedEvent(tabID: closing, spaceID: host.space, profileID: host.profile)))
        }
        // The **hosting** space's count, so a close in a background space does not report the active
        // space's pane count as though that were what changed.
        let remaining = hosting.flatMap { workspace.space($0.id)?.content.count } ?? panes.count
        note(archiving
            ? "Archived — \(remaining) pane\(remaining == 1 ? "" : "s") left"
            : "Closed — \(remaining) pane\(remaining == 1 ? "" : "s") left")
    }

    private func restoreLastArchived() {
        guard let archived = workspace.archive.last else { return }
        restoreArchived(archived.id)
    }

    /// Restores one archived tab into the active space. The same rules as "restore last closed":
    /// a private space must not adopt a persisted tab, because quitting would drop it and consume
    /// the archive entry.
    public func restoreArchived(_ id: SidebarItemID) {
        guard let spaceID = activeSpace?.id else { return }
        guard !isPrivateProfile(workspace.space(spaceID)?.profileID ?? defaultProfileID) else {
            note("Cannot restore a tab into a private space")
            return
        }
        guard let archived = workspace.archived(id) else { return }
        if workspace.restoreArchived(id, into: spaceID) {
            persist()
            note("Restored “\(archived.item.title)”")
        }
    }

    /// Clears the active space's unpinned section as **one** reversible edit.
    ///
    /// Pinned and favourite tabs survive — that is what pinning is *for* — and everything removed
    /// is archived, so a clear is recoverable twice over: ⌘Z puts it back on the sidebar, and
    /// "Restore Last Closed Tab" finds it like any other close. One edit rather than a close per
    /// tab, because a person who tidies and then presses ⌘Z means *all of it* back, not the last
    /// one.
    private func clearUnpinnedTabs() {
        guard let spaceID = activeSpace?.id,
              let space = workspace.space(spaceID),
              !space.unpinned.isEmpty
        else {
            note("No unpinned tabs to clear")
            return
        }

        let clearedCount = space.unpinned.count
        // The browsers go with their items, resolved *before* the edit because afterwards the
        // items are gone from the sidebar and there is no id left to close. Same shape as
        // `closePane`, one level up: what leaves the model takes its browser with it.
        for itemID in space.unpinned.map(\.id) {
            guard let tab = tabsByItem[itemID] else { continue }
            // A browser still waiting for its native child needs a live parent window until
            // teardown finishes, even after its visible pane has left the view hierarchy.
            let retirementHost = ensureBackgroundHost()
            if tab.view.superview !== retirementHost { retirementHost.addSubview(tab.view) }
            tab.close()
            tabsByItem[itemID] = nil
            itemByTab[tab.id] = nil
        }

        guard undoStack.perform(
            ClearUnpinnedTabsEdit(spaceID: spaceID, archiving: !isPrivateProfile(space.profileID)),
            on: &workspace
        ) else {
            note("Could not clear unpinned tabs")
            return
        }
        persist()
        note("Cleared \(clearedCount) unpinned tab\(clearedCount == 1 ? "" : "s")")
    }

    /// Creates a space and switches to it.
    ///
    /// It deliberately does **not** open a tab. Doing that is what made "New Space" read as "opens a
    /// tab inline" rather than "switches to a new context": the new space gets its own (empty)
    /// content area, and the person opens whatever they want in it.
    private func newSpace() {
        let count = window?.spaces.count ?? 0
        guard let spaceID = workspace.addSpace(
            title: "Space \(count + 1)",
            profileID: defaultProfileID,
            to: windowID
        ) else { return }
        select(space: spaceID)
        note("Created Space \(count + 1)")
    }

    // MARK: Window lifecycle

    /// What closing this controller's window did.
    public enum WindowCloseOutcome: Equatable {
        /// A window was removed; another window (or the app's window registry) remains.
        case closed(WindowID)
        /// This was the last window, so the app was asked to quit rather than left windowless.
        case quitRequested
    }

    /// Closes **this** window, not the active tab.
    ///
    /// With one window this asks the app to quit — the alternative is an app with no window and no
    /// New Window command yet. With more than one, only this window leaves; its tabs are archived
    /// first, so closing a window is recoverable and never looks like a tab close.
    ///
    /// `terminate` is injectable so the model-level test can prove the decision without quitting
    /// the test runner.
    @discardableResult
    public func closeWindow(terminate: () -> Void = { NSApp.terminate(nil) }) -> WindowCloseOutcome {
        persist()
        guard workspace.windows.count > 1 else {
            terminate()
            return .quitRequested
        }
        guard let closing = workspace.windows.first(where: { $0.id == windowID }) else {
            return .quitRequested
        }

        // A window's tabs leave the model with the window; archive them so the command is not a
        // silent destroy. A private space is deliberately excluded: its URLs must not reach the
        // persisted archive, exactly as closing a private tab does not archive it.
        for space in closing.spaces where !isPrivateProfile(space.profileID) {
            for item in space.allItems {
                workspace.archive.append(ArchivedItem(item: item))
            }
        }
        for itemID in closing.allItems.map(\.id) {
            tabsByItem[itemID]?.close()
            tabsByItem[itemID] = nil
            itemByTab = itemByTab.filter { $0.value != itemID }
        }
        workspace.windows.removeAll { $0.id == windowID }
        persist()
        // The observer would otherwise call back into the registry from the close we initiated.
        isClosingHostWindow = true
        hostWindow?.close()
        isClosingHostWindow = false
        return .closed(windowID)
    }

    /// Profiles the person can switch to. The agent's dedicated profile is deliberately excluded:
    /// it is a boundary, not an identity the person browses in.
    public var switchableProfiles: [Profile] {
        workspace.profiles.filter { !$0.isAgentProfile }
    }

    public var activeProfileID: EngineProfileID? {
        window?.activeSpace?.profileID
    }

    public func openProfileSwitcher() {
        profileDraftName = ""
        profileError = nil
        isProfileSwitcherPresented = true
    }

    /// Switches to a profile by selecting one of its spaces in this window, creating a space when the
    /// profile has none. It never changes the current space's profile, because that would move the
    /// tabs a person is already working in to a different identity.
    public func switchToProfile(_ profileID: EngineProfileID) {
        guard let profile = workspace.profile(profileID), !profile.isAgentProfile else { return }
        if let space = window?.spaces.first(where: { $0.profileID == profileID }) {
            select(space: space.id)
        } else {
            let space = Space(title: profile.name, profileID: profileID)
            guard workspace.updateWindow(windowID, { $0.spaces.append(space) }) else { return }
            select(space: space.id)
            persist()
        }
        isProfileSwitcherPresented = false
        note("Switched to \(profile.name)")
    }

    /// Creates a profile with its own stable storage identity and a space in this window.
    public func createProfile() {
        let name = profileDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            profileError = "A profile needs a name."
            return
        }
        guard !workspace.profiles.contains(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) else {
            profileError = "A profile named \(name) already exists."
            return
        }

        // The engine is addressed by `storageID`, not the display name: a later rename must not move
        // the profile's cookies to a different directory.
        let storageID = UUID().uuidString.lowercased()
        let engineID = engine.makeProfile(name: storageID, incognito: false)
        workspace.profiles.append(
            Profile(id: engineID, name: name, storageID: storageID)
        )
        let space = Space(title: name, profileID: engineID)
        guard workspace.updateWindow(windowID, { $0.spaces.append(space) }) else {
            profileError = "Could not add a space for the new profile."
            return
        }
        select(space: space.id)
        persist()
        profileDraftName = ""
        profileError = nil
        isProfileSwitcherPresented = false
        note("Created profile \(name)")
    }

    /// Creates a folder in the active space. If the active tab is unpinned, it becomes the folder's
    /// first member, so the command produces something useful rather than an empty heading.
    public func newFolder() {
        guard let spaceID = activeSpace?.id else { return }
        let activeItemID = activePane?.itemID
        var created: FolderID?
        workspace.updateSpace(spaceID) { space in
            let folderID = space.addFolder(title: "New Folder", tier: .unpinned)
            created = folderID
            if let activeItemID, space.tier(of: activeItemID) == .unpinned {
                _ = space.move(activeItemID, toFolder: folderID)
            }
        }
        guard created != nil else { return }
        persist()
        note("Created folder")
    }

    public func toggleFolder(_ id: FolderID) {
        guard let spaceID = activeSpace?.id else { return }
        workspace.updateSpace(spaceID) { $0.toggleFolder(id) }
        persist()
    }

    public func deleteFolder(_ id: FolderID) {
        guard let spaceID = activeSpace?.id else { return }
        workspace.updateSpace(spaceID) { _ = $0.removeFolder(id) }
        persist()
        note("Removed folder")
    }

    public func collapseAllFolders() {
        guard let spaceID = activeSpace?.id else { return }
        workspace.updateSpace(spaceID) { $0.setAllFoldersCollapsed(true) }
        persist()
        note("Collapsed all folders")
    }

    public func expandAllFolders() {
        guard let spaceID = activeSpace?.id else { return }
        workspace.updateSpace(spaceID) { $0.setAllFoldersCollapsed(false) }
        persist()
        note("Expanded all folders")
    }

    public func move(itemID: SidebarItemID, toFolder folderID: FolderID) {
        guard let spaceID = workspace.spaceContaining(item: itemID)?.id else { return }
        workspace.updateSpace(spaceID) { _ = $0.move(itemID, toFolder: folderID) }
        persist()
    }

    public func removeFromFolder(_ itemID: SidebarItemID) {
        guard let spaceID = workspace.spaceContaining(item: itemID)?.id else { return }
        workspace.updateSpace(spaceID) { $0.removeFromFolder(itemID) }
        persist()
    }

    public func beginFolderRename(_ id: FolderID) {
        guard let folder = activeSpace?.folder(id) else { return }
        renamingFolderID = id
        folderRenameDraft = folder.title
        isFolderRenamePresented = true
    }

    public func commitFolderRename() {
        guard let id = renamingFolderID, let spaceID = activeSpace?.id else { return }
        let title = folderRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        workspace.updateSpace(spaceID) { _ = $0.renameFolder(id, to: title) }
        persist()
        renamingFolderID = nil
        isFolderRenamePresented = false
    }

    // MARK: Space management

    public func openSpaceManager(focusActive: Bool = false) {
        spaceManagerError = nil
        if focusActive, let activeSpace {
            renamingSpaceID = activeSpace.id
            spaceRenameDraft = activeSpace.title
        } else {
            renamingSpaceID = nil
            spaceRenameDraft = ""
        }
        isSpaceManagerPresented = true
    }

    public func beginRenameSpace(_ id: SpaceID) {
        guard let space = workspace.space(id) else { return }
        renamingSpaceID = id
        spaceRenameDraft = space.title
        spaceManagerError = nil
    }

    public func cancelSpaceRename() {
        renamingSpaceID = nil
        spaceRenameDraft = ""
        spaceManagerError = nil
    }

    public func commitSpaceRename() {
        guard let id = renamingSpaceID else { return }
        let title = spaceRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            spaceManagerError = "A space needs a name."
            return
        }
        guard workspace.windows.contains(where: { $0.spaces.contains { $0.id == id } }) else {
            spaceManagerError = "That space no longer exists."
            return
        }
        guard workspace.updateSpace(id, { $0.title = title }) else {
            spaceManagerError = "Could not rename that space."
            return
        }
        persist()
        renamingSpaceID = nil
        spaceRenameDraft = ""
        spaceManagerError = nil
        note("Renamed space to \(title)")
    }

    public func moveSpace(_ id: SpaceID, by delta: Int) {
        guard let windowIndex = workspace.windows.firstIndex(where: { $0.id == windowID }),
              let index = workspace.windows[windowIndex].spaces.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + delta
        guard destination >= 0, destination < workspace.windows[windowIndex].spaces.count else { return }
        let space = workspace.windows[windowIndex].spaces.remove(at: index)
        workspace.windows[windowIndex].spaces.insert(space, at: destination)
        persist()
    }
    ///
    /// A private space is a space whose profile is **incognito**: the engine gives it an in-memory
    /// request context, so its cookies, storage and history are gone at quit. This is the
    /// single-window equivalent of an incognito window — the model already makes a space the unit
    /// that owns a profile, tabs and panes, so no second window is needed to get the isolation.
    ///
    /// It reuses an existing private space rather than opening a second one, matching the one
    /// incognito session a person expects. And it is deliberately **not persisted**: `persist()`
    /// strips private spaces and their profiles before writing, so the URLs a private space holds
    /// never reach `workspace.json` — and a close there does not archive either.
    private func newPrivateSpace() {
        if let existing = window?.spaces.first(where: { isPrivateProfile($0.profileID) }) {
            select(space: existing.id)
            note("Private space — history and tabs are not saved")
            return
        }

        let profileID: EngineProfileID
        if let existingProfile = workspace.profiles.first(where: {
            $0.isIncognito && !$0.isAgentProfile
        }) {
            profileID = existingProfile.id
        } else {
            let fresh = engine.makeProfile(name: Self.privateProfileName, incognito: true)
            workspace.profiles.append(
                Profile(id: fresh, name: Self.privateProfileName, isIncognito: true)
            )
            profileID = fresh
        }

        guard let spaceID = workspace.addSpace(
            title: Self.privateSpaceTitle,
            profileID: profileID,
            to: windowID
        ) else { return }
        select(space: spaceID)
        note("Private space — history and tabs are not saved")
    }

    /// Whether a profile is the **private** one: in-memory, and not the agent's.
    ///
    /// The agent's profile is incognito too, but it is a visible, named surface whose tabs are meant
    /// to survive; conflating the two would either make the agent's space private or make the
    /// private space persist. This predicate is the one place the distinction is made.
    private func isPrivateProfile(_ profileID: EngineProfileID) -> Bool {
        guard let profile = workspace.profile(profileID) else { return false }
        return profile.isIncognito && !profile.isAgentProfile
    }

    /// The private profile and space names. Two constants because two call sites must agree.
    static let privateProfileName = "Private"
    static let privateSpaceTitle = "Private"

    /// Switches the active space — what the sidebar's space switcher performs.
    ///
    /// This is the whole of a space switch, and that is the point of schema v3: a space owns its
    /// items **and** its panes, so moving `activeSpaceID` swaps the sidebar and the content together.
    /// Before v3 the panes hung off the window, so this changed the list and left the pages showing
    /// the previous space's tabs — a space that behaved like a filter rather than an instance.
    public func select(space spaceID: SpaceID) {
        guard let window, window.activeSpaceID != spaceID,
              window.spaces.contains(where: { $0.id == spaceID })
        else { return }

        // After the guard, so a no-op switch does not clear a ring the person is still looking at. A real
        // switch is a person leaving the agent space, and the ring was drawn for that space only (D7).
        clearAgentCursor()
        workspace.updateWindow(windowID) { $0.activeSpaceID = spaceID }
        // The address bar has to follow, or it keeps showing the previous space's tab — which is
        // exactly the tell that nothing switched.
        syncOmnibox(itemID: activePane?.itemID, origin: .person)
        persist()
        activatePageSession(for: activePane?.itemID)
        if let profile = workspace.space(spaceID)?.profileID {
            report(.spaceChanged(SpaceChangedEvent(windowID: windowID, spaceID: spaceID, profileID: profile)))
        }
        note("Space: \(workspace.space(spaceID)?.title ?? "—")")
    }

    private func cycleSpace(by delta: Int) {
        guard let window, window.spaces.count > 1 else {
            note("Only one space")
            return
        }
        let current = window.spaces.firstIndex { $0.id == window.activeSpaceID } ?? 0
        let next = (current + delta + window.spaces.count) % window.spaces.count
        // Through `select(space:)` rather than writing the id here, so the omnibox refresh and the
        // persistence live in exactly one place.
        select(space: window.spaces[next].id)
    }

    /// Cycles the **active tab** within the active space's unpinned tier: what ⌃⇥ and ⌃⇧⇥ perform.
    ///
    /// It walks the same list ``selectTab(at:)`` addresses, which is the decision that settled the fork
    /// this file used to carry: ⌃⇥ and ⌘1…⌘9 both mean "the tabs you can see in the sidebar", so a
    /// number and a cycle agree about what a tab *is*. The earlier reading — that a **pane** is the unit,
    /// because a pane is what the space is showing — had ⌃⇥ answer "Only one tab" whenever a space held
    /// one pane and several tabs, which is the ordinary case and the opposite of what ⌃⇥ means in every
    /// other browser. The cost is stated rather than hidden: with a split open, ⌃⇥ moves the *tab* the
    /// active pane shows instead of moving focus between panes. Pane focus has no key today (clicking a
    /// pane focuses it) and wants its own binding when splits are worth one.
    ///
    /// Selection goes through ``select(item:)`` — the sidebar-click path — for the same reason
    /// `cycleSpace` goes through `select(space:)`: the omnibox refresh and the active-pane bookkeeping
    /// live in one place instead of a second copy that drifts from it.
    private func cycleTab(by delta: Int) {
        guard let space = activeSpace, space.unpinned.count > 1 else {
            note("Only one tab")
            return
        }
        // Where we are: the active pane's item, if it is one of the unpinned tabs. A pane showing a
        // pinned or favourite row is not on this list, so the cycle begins at the first tab for a
        // forward step and at the last for a backward one — the direction the person asked for, rather
        // than a fixed end.
        let next: Int
        if let current = space.unpinned.firstIndex(where: { $0.id == activePane?.itemID }) {
            next = (current + delta + space.unpinned.count) % space.unpinned.count
        } else {
            next = delta > 0 ? 0 : space.unpinned.count - 1
        }
        select(item: space.unpinned[next].id)
    }

    /// Selects the tab at a position in the active space's **unpinned** tier — what ⌘1…⌘9 perform.
    ///
    /// The tier is the sidebar's Tabs section, in the order it is drawn, so the number names the row
    /// a person can see; pinned and favourite rows are left to their own affordance (clicking them),
    /// because counting them here would make the digit disagree with the list it appears to
    /// describe.
    ///
    /// **⌘9 is the last tab, not the ninth** — the macOS convention, and deliberate rather than a
    /// rounding error: it guarantees the ninth key always reaches something, however few tabs a
    /// space holds. An ordinal past the end does **nothing at all** rather than clamping to the
    /// nearest tab, because moving to a tab you did not ask for is a worse answer than staying put.
    ///
    /// Selection goes through ``select(item:)`` — the same path a sidebar click takes — so a tab
    /// already shown in another pane is activated there rather than duplicated into the active one.
    ///
    /// ``cycleTab(by:)`` (⌃⇥) walks this **same** list, deliberately: a number and a cycle should agree
    /// about what a tab is. Its comment carries the decision and its one stated cost.
    private func selectTab(at ordinal: Int) {
        guard let space = activeSpace, !space.unpinned.isEmpty else { return }
        let index = ordinal == 9 ? space.unpinned.count - 1 : ordinal - 1
        guard space.unpinned.indices.contains(index) else { return }
        select(item: space.unpinned[index].id)
    }

    // MARK: Pane width

    /// Advances the pane **showing `itemID`** through the width presets: contain → 1024 → 1280 →
    /// 1440 → contain.
    ///
    /// Addressed by the item the pane shows rather than the active pane, so a context menu's cycle
    /// resizes the row that was right-clicked — `setPaneWidth` already takes a pane precisely because
    /// a pane is addressable without being active, and this is the same idea one step earlier. `nil`
    /// (the menu bar and palette path) falls back to the active pane, unchanged.
    ///
    /// Deliberately not an undo entry. It has no destructive effect, and a resize on the undo stack
    /// would mean ⌘Z undid a *view* change before it undid the thing you actually did. The way back
    /// is to keep cycling, which is always available.
    private func cyclePaneWidth(itemID: SidebarItemID?) {
        guard let itemID, let pane = panes.first(where: { $0.itemID == itemID }) else {
            note("No pane to resize")
            return
        }
        setPaneWidth(pane.widthMode.next, for: pane.id)
    }

    /// Sets one pane's width mode, and the custom override the agent's `width_px` asked for.
    ///
    /// Takes the pane rather than acting on the active one, because the settings overlay offers the
    /// choice for the pane you are looking at and a pane is addressable without being active.
    ///
    /// A preset chosen through the two-argument form is an explicit "use the preset": it clears any
    /// custom override, or picking 1280 in the overlay would leave the pane rendering the agent's
    /// 900 while the overlay claimed otherwise. That is also what makes the cycle command's contract
    /// — advance to the next preset — clear the override, with no second code path to keep in step.
    public func setPaneWidth(_ mode: PaneWidthMode, customWidth: Double? = nil, for paneID: PaneID) {
        guard let space = workspace.spaceContaining(pane: paneID) else { return }
        workspace.updateSpace(space.id) { space in
            guard let index = space.content.firstIndex(where: { $0.id == paneID }) else { return }
            space.content[index].widthMode = mode
            space.content[index].customWidth = customWidth
        }
        persist()
        // Reports by name, and in the presets' own "… px" spelling, so the bar does not betray —
        // or disguise — that a width came from the agent rather than the menu.
        note("Pane width: \(customWidth.map(Self.customWidthLabel) ?? mode.label)")
    }

    /// How a custom viewport width is named in the status note: the same "… px" shape the presets'
    /// labels use, dropping a whole number's trailing `.0` so "900 px" reads like "1024 px".
    /// `nonisolated` because it is pure formatting — it touches nothing the actor owns.
    private nonisolated static func customWidthLabel(_ width: Double) -> String {
        String(format: "%g px", width)
    }

    /// Sets the `share` weights the draggable divider computed for the two panes beside it.
    ///
    /// One call for both panes, because a divider drag is **one edit**: the two weights are only
    /// meaningful together (they preserve their combined weight so every other pane stays put), and
    /// writing them separately would persist twice for a single gesture.
    ///
    /// **Deliberately not an undo entry**, matching ``setPaneWidth`` (and the macOS convention for
    /// window geometry): the drag mutates the space directly rather than going through the undo
    /// stack. Recording a resize would make ⌘Z undo a drag before it undid the thing you actually
    /// did, and the way back is simply to drag again — so the absence is a decision, not an
    /// oversight. Unlike ``setPaneWidth`` it writes **no** status note: the boundary moving is its
    /// own feedback, and a line of text on every drag would be noise.
    ///
    /// A pane's share is compared as its *weight*, so re-writing an equal split as `1.0` over the
    /// `nil` it already has is not an edit and does not touch the file.
    public func setPaneShares(_ shares: [PaneID: Double]) {
        guard let anyPane = shares.keys.first,
              let space = workspace.spaceContaining(pane: anyPane)
        else { return }

        var changed = false
        workspace.updateSpace(space.id) { space in
            for (paneID, share) in shares {
                guard let index = space.content.firstIndex(where: { $0.id == paneID }) else { continue }
                guard abs(PaneSizing.weight(space.content[index].share) - share) > 1e-9 else { continue }
                space.content[index].share = share
                changed = true
            }
        }
        guard changed else { return }
        persist()
    }

    private func adjustZoom(by delta: Double) {
        guard let itemID = activePane?.itemID else { return }
        setZoom(live(itemID).zoom + delta)
    }

    private func setZoom(_ level: Double) {
        clearSelection()
        clearAgentCursor()
        guard let itemID = activePane?.itemID else { return }
        let clamped = max(-2.0, min(2.0, level))
        liveState[itemID, default: LiveTabState()].zoom = clamped
        tabsByItem[itemID]?.setZoom(clamped)
        if let factor = tabsByItem[itemID]?.zoomFactor, factor.isFinite, factor > 0 {
            note("Zoom \(Int((factor * 100).rounded()))%")
        } else { note("Zoom adjusted") }
    }

    // MARK: Settings

    public func dismissSettings() {
        isSettingsPresented = false
    }

    /// How many rules the compiled blocklist is actually enforcing.
    ///
    /// Zero when blocking is switched off even with hosts listed, because the toggle is a master
    /// switch. A caption that claimed otherwise would be a lie about a privacy control.
    public var blockedRuleCount: Int { settingsStore.filterList.ruleCount }

    public var engineIdentifier: String { Engine.backendIdentifier }

    public var downloadDirectoryPath: String { downloadsDirectory().path }

    @discardableResult
    public func addBlockedHost(_ raw: String) -> Bool {
        var next = settings
        guard next.addBlockedHost(raw) else {
            note("“\(raw)” is already blocked, or is not a host we could read")
            return false
        }
        settings = next
        note("Blocking \(next.additionalBlockedHosts.last ?? raw)")
        return true
    }

    @discardableResult
    public func addAllowedHost(_ raw: String) -> Bool {
        var next = settings
        guard next.addAllowedHost(raw) else {
            note("“\(raw)” is already allowed, or is not a host we could read")
            return false
        }
        settings = next
        note("Allowing \(next.allowedHosts.last ?? raw)")
        return true
    }

    @discardableResult
    public func removeBlockedHost(_ host: String) -> Bool {
        var next = settings
        guard next.removeBlockedHost(host) else { return false }
        settings = next
        note("Unblocked \(host)")
        return true
    }

    @discardableResult
    public func removeAllowedHost(_ host: String) -> Bool {
        var next = settings
        guard next.removeAllowedHost(host) else { return false }
        settings = next
        note("No longer allowing \(host)")
        return true
    }

    /// Where downloads land: the person's choice if they made one, otherwise the system folder.
    private func downloadsDirectory() -> URL {
        settings.downloadsDirectory
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
    }

    // MARK: Persistence

    /// Records a visit, saving only when the log actually changed.
    ///
    /// **An incognito profile writes nothing**, which is the ordinary browser rule and here is also a
    /// boundary rule. The agent's profile is incognito by construction, so this single guard is what
    /// keeps the agent's browsing out of the person's history file *and* keeps "an agent's browsing
    /// leaves nothing behind" true — persisting an ephemeral profile's visits would be the opposite of
    /// what the profile is for. See `SECURITY-REVIEW.md` SR-9.
    private func recordVisit(
        _ url: URL, title: String, profileID: EngineProfileID, itemID: SidebarItemID
    ) {
        guard workspace.profile(profileID)?.isIncognito != true else { return }
        // Per **tab**, and the distinction is a fix rather than a nicety (`HANDOVER.md` §4.F): a tab that
        // reports further state changes while it sits on the same address is not a new visit, but the same
        // address reached in *another* tab is — and one shared "last URL" silently swallowed that second,
        // real visit. The store dedupes per `(url, profile)` by bumping a count, so what this guard prevents
        // is a settled tab inflating its own count on every tick.
        guard url != lastRecordedURLByItem[itemID] else { return }
        lastRecordedURLByItem[itemID] = url
        guard history.record(url, title: title, profileID: profileID) else { return }
        do {
            try history.save()
        } catch {
            note("Could not save history: \(error)")
        }
    }

    /// The workspace as it may be written to disk: **little windows and private spaces are dropped**.
    ///
    /// The workspace as it is written to disk (FIELD-NOTES-12 §8, WS-U5).
    ///
    /// A private space's whole promise is that its URLs do not survive the session, and the
    /// workspace file is exactly where they would survive. The agent's space is incognito too,
    /// and its tabs are **ephemeral**: an agent-opened tab is not written unless the person kept
    /// it or took it back. Otherwise the workspace file restores exactly the heavy tabs that
    /// wedged the app — after every crash. The agent's space itself still persists (a fresh
    /// launch creates it, and the group header needs a space to count), just not the tabs it
    /// held at the last save.
    ///
    /// A little window is dropped for a different reason: it is a peek, not a place. Restoring one at
    /// launch would turn "throwaway" into "surprise window", and a person who quit with a peek open
    /// did not ask for it back. Its tab still reaches the archive on close, so nothing is lost.
    private var persistableWorkspace: Workspace {
        var copy = workspace
        copy.windows.removeAll { $0.mode == .little }

        if let agentProfileID = workspace.agentProfileID {
            // Retention is shared workspace data: saving from another window must not depend
            // on that window having this controller's volatile ownership entries.
            let durableIDs = workspace.retainedAgentTabIDs
            for wi in copy.windows.indices {
                for si in copy.windows[wi].spaces.indices where copy.windows[wi].spaces[si].profileID == agentProfileID {
                    var space = copy.windows[wi].spaces[si]
                    let keep = { (item: SidebarItem) -> Bool in
                        guard case .tab = item.content else { return true }
                        return durableIDs.contains(item.id)
                    }
                    space.topApps = space.topApps.filter(keep)
                    space.pinned = space.pinned.filter(keep)
                    space.unpinned = space.unpinned.filter(keep)
                    let remainingIDs = Set(space.allItems.map(\.id))
                    space.content = space.content.filter { remainingIDs.contains($0.itemID) }
                    space.folders = space.folders.map { folder in
                        var folder = folder
                        folder.itemIDs = folder.itemIDs.filter(remainingIDs.contains)
                        return folder
                    }
                    copy.windows[wi].spaces[si] = space
                }
            }
        }

        copy.retainedAgentTabIDs.formIntersection(copy.allItems.map(\.id))

        let privateProfileIDs = Set(
            workspace.profiles
                .filter { $0.isIncognito && !$0.isAgentProfile }
                .map(\.id)
        )
        guard !privateProfileIDs.isEmpty else { return copy }

        copy.windows = copy.windows.map { window in
            var window = window
            window.spaces.removeAll { privateProfileIDs.contains($0.profileID) }
            if let active = window.activeSpaceID,
               !window.spaces.contains(where: { $0.id == active }) {
                window.activeSpaceID = window.spaces.first?.id
            }
            return window
        }
        copy.profiles.removeAll { privateProfileIDs.contains($0.id) }
        return copy
    }

    /// The composition root's one save hook, for a window that was just created.
    public func persistNow() { persist() }

    private func persist() {
        guard let store else { return }
        do {
            try store.save(persistableWorkspace)
            workspaceSaveError = nil
        } catch {
            // Never silent: a browser that forgets your tabs without saying so is worse than
            // one that tells you it failed.
            let message = "Changes could not be saved: \(error)"
            workspaceSaveError = message
            note(message)
            // The UI message can carry a path; the log keeps the typed failure only.
            let failure = error as NSError
            AppLog.workspace.error("workspace save failed domain=\(failure.domain, privacy: .public) code=\(failure.code, privacy: .public)")
        }
    }

    public func revealWorkspaceRecovery() {
        guard let workspaceRecoveryURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([workspaceRecoveryURL])
    }

    /// Opens the save panel and writes the page as a PDF.
    ///
    /// The panel is the person's choice of destination; CEF owns whether the write succeeds. The
    /// work is split from ``savePageAsPDF(itemID:to:)`` so the engine path is testable without a
    /// modal dialog.
    private func presentSavePagePanel(for itemID: SidebarItemID) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedPDFName(for: itemID)
        if let downloads = settings.downloadsDirectory {
            panel.directoryURL = downloads
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task { @MainActor in
            let saved = await self.savePageAsPDF(itemID: itemID, to: url)
            self.note(saved
                ? "Saved “\(url.lastPathComponent)” as PDF"
                : "Could not save the page as PDF")
        }
    }

    /// Writes one tab's page to `url` as a PDF, reporting the engine's result.
    ///
    /// The tab is looked up again at write time: a save panel is modal, and the tab it was opened
    /// for may have been closed while it was up.
    @discardableResult
    public func savePageAsPDF(itemID: SidebarItemID, to url: URL) async -> Bool {
        guard let tab = tabsByItem[itemID] else { return false }
        return await tab.printToPDF(to: url)
    }

    /// A filename from the page's title. A title is page-authored, so path separators are removed
    /// before it reaches a save panel that will accept it as a name.
    private func suggestedPDFName(for itemID: SidebarItemID) -> String {
        let title = live(itemID).title.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = title.isEmpty ? "Page" : title
        let safe = base
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return String(safe.prefix(120)) + ".pdf"
    }

    /// Toggles full screen on the content window, never on whatever happens to be key.
    private func toggleFullScreen() {
        guard let window = hostWindow ?? NSApp.mainWindow else { return }
        window.toggleFullScreen(nil)
    }

    private func note(_ message: String) {
        statusMessage = message
    }
}

// MARK: - First run

extension BrowserController {
    /// A blank workspace with no history is the only state that shows the first-run card.
    ///
    /// The card is not a modal and not a tour: it names the two profiles and offers the one action
    /// that makes the agent side usable. Once the person has dismissed it, or has any history at
    /// all, it stays gone.
    public var shouldShowFirstRun: Bool {
        guard !settings.hasSeenWelcome,
              workspace.windows.count == 1,
              workspace.workItems.isEmpty,
              history.entries.isEmpty
        else { return false }

        let items = workspace.allItems
        guard items.count <= 1 else { return false }
        return items.allSatisfy { item in
            guard case .tab = item.content else { return false }
            return item.url == nil || item.url?.absoluteString == "about:blank"
        }
    }

    /// The card's primary action: dismiss it and open the agent setup that it points at.
    public func beginAgentSetup() {
        dismissFirstRun()
        isSidebarVisible = true
        isCooperationPresented = true
        isAgentSetupExpanded = true
    }

    public func dismissFirstRun() {
        guard !settings.hasSeenWelcome else { return }
        // `settings`'s observer persists the change; there is no second save to forget.
        settings.hasSeenWelcome = true
    }
}

// MARK: - Person-owned cooperation controls

extension BrowserController {
    public func cooperationLabel(for itemID: SidebarItemID) -> String {
        if cooperation.isPaused { return "Agents paused" }
        switch tabAuthority(for: itemID).state {
        case .lent(_, .agent, _, _, _), .agentOwned: return "Agent controls"
        case .lent(_, .person, _, _, _), .claimedByPerson, .kept: return "You control"
        case .unclaimed, .personal: return isInAgentSpace(itemID) ? "Agent profile" : "Personal profile"
        }
    }

    public func pauseAgents() {
        cooperation.pause()
        for itemID in tabAuthorities.keys { tabAuthorities[itemID]?.handbackNote = nil }
        for tab in tabsByItem.values { tab.endProgrammaticInput() }
        clearAgentCursor()
        cooperationMessage = "Agent access paused. You control your tabs."
    }

    public func resumeAgents() {
        cooperation.resumeAgents()
        cooperationMessage = "Agent access resumed. Shared tabs stay with you until handed back."
    }

    public func shareTab(_ itemID: SidebarItemID, with sessionID: String, goal: String) {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }),
              let url = live(itemID).url ?? item(itemID)?.url,
              let profile = workspace.spaceContaining(item: itemID)?.profileID else {
            cooperationMessage = "Connect an agent and open a web page before sharing."
            return
        }
        do {
            let previousShare = cooperation.sharedTabs[itemID]
            try cooperation.share(itemID: itemID, sessionID: sessionID, profileID: profile, url: url, goal: goal)
            // The lent record is the authority now; a local claim or keep would mask it.
            clearAuthority(for: itemID)
            tabsByItem[itemID]?.endProgrammaticInput()
            ensureTab(for: itemID)
            cooperationMessage = "This tab is shared. The agent must read it before making changes."
            if previousShare != cooperation.sharedTabs[itemID] {
                reportHandoff(to: sessionID, tabID: itemID, kind: .shared)
            }
        } catch { cooperationMessage = String(describing: error) }
    }

    /// Whether an agent currently holds authority on this tab.
    public func isAgentDriven(_ itemID: SidebarItemID) -> Bool {
        switch tabAuthority(for: itemID).state {
        case .lent(_, .agent, _, _, _), .agentOwned: return true
        case .unclaimed: return isInAgentSpace(itemID) && !agentActivity.sessions.isEmpty
        case .personal, .claimedByPerson, .kept, .lent(_, .person, _, _, _): return false
        }
    }

    public func requestTakeover(of itemID: SidebarItemID) {
        guard isAgentDriven(itemID) else { return }
        pendingTakeoverItemID = itemID
        cooperationMessage = "Click again to take this tab and pause the agent here."
    }

    public func cancelTakeover() {
        pendingTakeoverItemID = nil
    }

    public func confirmTakeover() {
        guard let itemID = pendingTakeoverItemID, isAgentDriven(itemID) else {
            pendingTakeoverItemID = nil
            return
        }
        pendingTakeoverItemID = nil
        takeOverTab(itemID)
    }

    public func takeOverTab(_ itemID: SidebarItemID) {
        let previous = tabAuthority(for: itemID)
        let recipient = previous.controllingSessionID
        pendingTakeoverItemID = nil
        tabsByItem[itemID]?.endProgrammaticInput()
        cooperation.takeOver(itemID)
        if isInAgentSpace(itemID) {
            // A shared agent-space tab keeps its share for origin and generation, but the local
            // claim wins so the label, denial and reclaim all read "the person holds it".
            let owner = tabAuthority(for: itemID).sessionID
            setAuthority(.claimedByPerson(sessionID: owner), for: itemID)
        }
        clearAgentCursor()
        let current = tabAuthority(for: itemID)
        if previous.isAgentHeld && !current.isAgentHeld && previous != current {
            reportHandoff(to: recipient, tabID: itemID, kind: .takenOver)
        }
    }

    public func resumeSharedTab(_ itemID: SidebarItemID) {
        resumeSharedTab(itemID, note: "")
    }

    /// Returns a shared tab to its agent, optionally with the person's note.
    ///
    /// The note rides two paths on purpose. It is stored on the share so `get_cooperation` returns it,
    /// and if the agent is currently parked on an `ask_user` for this tab the note *is* the answer, so
    /// the agent can continue instead of waiting for a second person action.
    public func resumeSharedTab(_ itemID: SidebarItemID, note: String) {
        guard let shared = cooperation.sharedTabs[itemID],
              agentActivity.sessions.contains(where: { $0.id == shared.sessionID }) else {
            cooperationMessage = "That session disconnected. Share the tab with a connected agent."
            return
        }
        do {
            let wasPersonHeld = shared.control == .person
            let bounded = CooperationModel.boundedNote(note)
            try cooperation.resume(itemID, url: live(itemID).url ?? item(itemID)?.url, note: bounded)
            // The agent gets it back: any local claim or keep must stop masking the share.
            clearAuthority(for: itemID)
            answerPendingHandbackRequest(itemID: itemID, sessionID: shared.sessionID, note: bounded)
            cooperationMessage = bounded.isEmpty
                ? "Handed back. The agent must read your latest changes first."
                : "Handed back with your note. The agent must read your latest changes first."
            if wasPersonHeld, cooperation.sharedTabs[itemID]?.control == .agent {
                reportHandoff(to: shared.sessionID, tabID: itemID, kind: .resumed)
            }
        } catch { cooperationMessage = String(describing: error) }
    }

    public func stopSharingTab(_ itemID: SidebarItemID) {
        let previousShare = cooperation.sharedTabs[itemID]
        pendingTakeoverItemID = nil
        tabsByItem[itemID]?.endProgrammaticInput()
        if isInAgentSpace(itemID) {
            setAuthority(.claimedByPerson(sessionID: tabAuthority(for: itemID).sessionID), for: itemID)
        }
        cooperation.revoke(itemID)
        clearAgentCursor()
        if previousShare != nil, cooperation.sharedTabs[itemID] == nil {
            reportHandoff(to: previousShare?.sessionID, tabID: itemID, kind: .revoked)
        }
    }

    /// Agent-space tabs the person has taken control of, in sidebar order.
    ///
    /// The panel needs this to offer the undo. Shared personal tabs are excluded: they already have
    /// their own handback through `resumeSharedTab`.
    public var agentHeldTabs: [SidebarItemID] {
        workspace.allItems
            .filter { isInAgentSpace($0.id) && cooperation.sharedTabs[$0.id] == nil }
            .filter {
                switch tabAuthority(for: $0.id).state {
                case .claimedByPerson, .kept: true
                case .personal, .unclaimed, .agentOwned, .lent: false
                }
            }
            .map(\.id)
    }

    /// Hand an agent-space tab back to the agent after the person took control of it.
    ///
    /// `personInteracted(with:)` marks the tab ``TabAuthority/State/claimedByPerson(sessionID:)``,
    /// which denies the agent at `agentAuthorizeOperation`. Until this method existed nothing cleared
    /// that claim, so a single click — a click the person made to *look* at the page — disabled the
    /// agent on its own tab for the rest of the session. That is the deadlock this method answers.
    ///
    /// It is deliberately person-only. The property the takeover tests protect is that an agent
    /// cannot undo a takeover by asking for authority, and nothing here is reachable from the agent
    /// surface: there is no tool that calls it.
    public func handAgentTabBack(_ itemID: SidebarItemID) {
        handAgentTabBack(itemID, note: "")
    }

    /// Hand an agent-space tab back, optionally carrying the person's note.
    public func handAgentTabBack(_ itemID: SidebarItemID, note: String) {
        guard isInAgentSpace(itemID), cooperation.sharedTabs[itemID] == nil else { return }
        let bounded = CooperationModel.boundedNote(note)
        let previousAuthority = tabAuthority(for: itemID)
        let owner = previousAuthority.sessionID
        tabsByItem[itemID]?.endProgrammaticInput()
        // The agent acted on a page the person may have changed, so its next operation starts from a
        // clean session rather than an attribution it inherited from before the takeover.
        setAuthority(.unclaimed,
                     note: bounded.isEmpty ? nil : TabAuthority.HandbackNote(sessionID: owner, text: bounded),
                     for: itemID)
        answerPendingHandbackRequest(itemID: itemID, sessionID: owner, note: bounded)
        clearAgentCursor()
        cooperationMessage = bounded.isEmpty ? "Handed back to the agent." : "Handed back with your note."
        if case .claimedByPerson = previousAuthority.state,
           tabAuthority(for: itemID).state == .unclaimed {
            reportHandoff(to: owner, tabID: itemID, kind: .returned)
        }
    }

    /// The pane-header control's view of one tab: who to hand it to, and whether an agent is waiting.
    public struct HandbackTarget: Equatable, Sendable {
        public var itemID: SidebarItemID
        public var sessionID: String?
        public var agentName: String
        /// The agent's waiting question, when a note is needed to unblock it.
        public var pendingQuestion: String?

        public var requiresNote: Bool { pendingQuestion != nil }
    }

    /// The tabs the pane header can offer to hand back, and why.
    ///
    /// Shared personal tabs and agent-space tabs the person took control of are one action to the
    /// person — "give this back" — even though their authority records differ. Returning nil means the
    /// tab is not under person control (or has no agent to return to), so the strip keeps its ordinary
    /// label instead of drawing a button that would do nothing.
    public func handbackTarget(for itemID: SidebarItemID) -> HandbackTarget? {
        // While agents are paused the strip keeps its ordinary "Agents paused" label; a disabled
        // handback there would hide the reason the action is unavailable.
        guard !cooperation.isPaused else { return nil }
        if let shared = cooperation.sharedTabs[itemID], shared.control == .person {
            guard agentActivity.sessions.contains(where: { $0.id == shared.sessionID }) else { return nil }
            let pending = agentActivity.pendingRequests.first {
                $0.tabID == itemID && $0.sessionID == shared.sessionID
            }
            return HandbackTarget(itemID: itemID, sessionID: shared.sessionID,
                agentName: agentSessionName(for: shared.sessionID), pendingQuestion: pending?.prompt)
        }
        guard isInAgentSpace(itemID), cooperation.sharedTabs[itemID] == nil else { return nil }
        let authority = tabAuthority(for: itemID)
        guard authority.isPersonHeld else { return nil }
        let sessionID = authority.sessionID ?? agentActivity.sessions.first?.id
        let pending = agentActivity.pendingRequests.first {
            $0.tabID == itemID && (sessionID == nil || $0.sessionID == sessionID)
        }
        return HandbackTarget(itemID: itemID, sessionID: sessionID,
            agentName: sessionID.map { agentSessionName(for: $0) } ?? "the agent",
            pendingQuestion: pending?.prompt)
    }

    /// One person action for either kind of handback.
    public func handBackTab(_ itemID: SidebarItemID, note: String = "") {
        if let shared = cooperation.sharedTabs[itemID], shared.control == .person {
            resumeSharedTab(itemID, note: note)
        } else {
            handAgentTabBack(itemID, note: note)
        }
    }

    /// Delivers a handback note to an agent parked on an ask for this tab.
    ///
    /// Only a tab-scoped question can be answered this way; a permission request has no tab, so it
    /// stays on its own card. An empty note leaves a question waiting rather than inventing an answer.
    private func answerPendingHandbackRequest(itemID: SidebarItemID, sessionID: String?, note: String) {
        for request in agentActivity.pendingRequests where request.tabID == itemID {
            if let sessionID, request.sessionID != sessionID { continue }
            if !note.isEmpty {
                _ = agentActivity.answer(request, with: .answer(note))
            } else if request.kind == .permission {
                _ = agentActivity.answer(request, with: .approved)
            }
        }
    }

    public func keepAgentTab(_ itemID: SidebarItemID) {
        guard workspace.item(itemID) != nil else { return }
        tabsByItem[itemID]?.endProgrammaticInput()
        // Kept wins over a share for authority; the share record still supplies the origin and
        // generation, and `resumeSharedTab` clears this state if the person hands it back.
        setAuthority(.kept(sessionID: nil), for: itemID)
        cooperation.takeOver(itemID)
        cooperationMessage = "Tab kept. It will stay after disconnecting or restarting."
    }

    public func personInteracted(with itemID: SidebarItemID) {
        personEditorIntentGeneration &+= 1
        tabsByItem[itemID]?.endProgrammaticInput()
        if cooperation.sharedTabs[itemID] != nil {
            takeOverTab(itemID)
        } else if isInAgentSpace(itemID) {
            // Claim **this** tab, not the fleet.
            //
            // This used to call `pauseAgents()` as well, which made one stray click in one page a
            // global outage: every other agent stopped, and the person had to notice and undo it
            // separately. It was also redundant — claiming the tab already denies the agent here
            // and ends its programmatic input in this pane. Global pause should stay a deliberate
            // act, made with the pause control.
            let owner = tabAuthority(for: itemID).sessionID
            setAuthority(.claimedByPerson(sessionID: owner), for: itemID)
        }
    }

    public func personTyped(in window: NSWindow?) {
        guard let window, panes.contains(where: { tabsByItem[$0.itemID]?.view.window === window }) else { return }
        // The same local search/answer field can stay first responder throughout a slow page read.
        // Physical typing is newer intent even when responder identity and composer text do not change.
        personEditorIntentGeneration &+= 1
        // Deliberately **no** authority change. A keystroke is not a handover: the click that put the
        // caret in the field already armed `pendingTakeoverItemID` and drew the prompt saying what the
        // next click does, so typing into a driven tab cannot silently end the agent's session on it.
    }

    private func isAgentAccessible(_ itemID: SidebarItemID) -> Bool {
        if isInAgentSpace(itemID) { return true }
        guard let context = AgentOperationContext.current,
              let shared = cooperation.sharedTabs[itemID] else { return false }
        return context.itemID == itemID && context.sessionID == shared.sessionID
    }

    private func validateAgentOperation(itemID: SidebarItemID? = nil, writing: Bool = false, allowSurface: Bool = false) throws {
        if let itemID, workspace.item(itemID) == nil { throw AgentActionError.noSuchItem(itemID) }
        if let context = AgentOperationContext.current {
            try cooperation.validate(context, itemID: itemID,
                url: itemID.flatMap { live($0).url ?? item($0)?.url }, writing: writing)
            if let itemID {
                let authority = tabAuthority(for: itemID)
                if authority.isPersonHeld, cooperation.sharedTabs[itemID] == nil {
                    throw CooperationError.takenOver
                }
                if let owner = authority.sessionID, owner != context.sessionID {
                    throw CooperationError.foreignSession
                }
            }
        } else if cooperation.isPaused { throw CooperationError.paused }
        if !allowSurface, let itemID, isAgentAccessible(itemID), let surface = blockingSurface(itemID) {
            if surface.kind.isDialog {
                throw NativeControlError.dialogOpen(tabID: itemID, dialogID: surface.id)
            }
            throw NativeControlError.surfacePending(
                tabID: itemID, surfaceID: surface.id, kind: surface.kind, owner: surface.owner
            )
        }
    }

    /// The first surface that actually stops page work. `nil` also covers a backend that does not
    /// report surfaces but still exposes the dialog-only projection, so an older engine cannot
    /// quietly stop blocking work it cannot describe.
    private func blockingSurface(_ itemID: SidebarItemID) -> EngineNativeSurface? {
        guard let tab = tabsByItem[itemID] else { return nil }
        let surfaces = tab.nativeSurfaces
            ?? tab.pageDialogState?.dialog.map { [EngineNativeSurface($0)] }
        return surfaces?.first(where: \.isBlocking)
    }

    private func didObserveAgentPage(_ itemID: SidebarItemID) throws {
        liveState[itemID]?.lastPageReadTimedOutAt = nil
        guard let context = AgentOperationContext.current else { return }
        try cooperation.observed(itemID, context: context, url: live(itemID).url ?? item(itemID)?.url)
    }

    /// Captures the lease baseline for a page read (WS-U3): the cooperation generation and the
    /// tab's authority at authorisation.
    ///
    /// A read that completes with either moved returns its data with `staleAuthority: true`
    /// instead of throwing and discarding a call that already waited (`FIELD-NOTES-12.md` §7:
    /// a person focusing the agent tab mid-read must not burn the read's work). Authority
    /// (the `TabAuthority`) moves without a generation bump when a person claims an agent tab
    /// by interacting with it, which is why the baseline keeps both.
    private func readLeaseBaseline(_ itemID: SidebarItemID) -> (generation: UInt64, authority: TabAuthority) {
        (cooperation.generation, tabAuthority(for: itemID))
    }

    /// The flags a leased read reports on its value.
    private func readLeaseFlags(
        _ itemID: SidebarItemID,
        started: (generation: UInt64, authority: TabAuthority),
        documentChanged: Bool
    ) -> (staleAuthority: Bool, documentChanged: Bool) {
        let stale = cooperation.generation != started.generation || tabAuthority(for: itemID) != started.authority
        return (stale, documentChanged)
    }

    /// **Leased observation** (WS-U3): the read-lease counterpart of ``didObserveAgentPage(_:)``.
    ///
    /// The throwing form makes an authority move mid-read into a discarded call. The leased form
    /// records the move's facts on the return value and clears the fresh-read requirement only
    /// when authority did not move — clearing it after a takeover would launder a pre-takeover
    /// read into write authority. The tab's read-timeout marker is cleared either way.
    private func didObserveAgentPageLeased(
        _ itemID: SidebarItemID,
        started: (generation: UInt64, authority: TabAuthority),
        documentChanged: Bool
    ) -> (staleAuthority: Bool, documentChanged: Bool) {
        liveState[itemID]?.lastPageReadTimedOutAt = nil
        if let context = AgentOperationContext.current {
            cooperation.observedLeased(itemID, context: context, url: live(itemID).url ?? item(itemID)?.url)
        }
        return readLeaseFlags(itemID, started: started, documentChanged: documentChanged)
    }

    /// A page read was asked and did not answer. Record it on the tab so `get_tab` can distinguish a
    /// genuinely idle page from a renderer that has stopped answering (`FIELD-NOTES-9.md` §5).
    private func markPageReadTimedOut(_ itemID: SidebarItemID) {
        liveState[itemID, default: LiveTabState()].lastPageReadTimedOutAt = Date()
    }

    public func decideSitePermission(_ notice: SitePermissionNotice, allowed: Bool) {
        if notice.isPrivate { privateSitePermissions[notice.id] = allowed }
        else { settings.sitePermissions[notice.id] = allowed }
        pendingSitePermissions.removeAll { $0.id == notice.id }
        cooperationMessage = allowed ? "Permission saved. Ask the site again to continue." : "Site permission blocked."
    }

    public func forgetSitePermissions() {
        settings.sitePermissions = [:]
        privateSitePermissions = [:]
        cooperationMessage = "Saved site permissions removed."
    }

    public func removeCompletedWork(_ item: WorkItem) {
        do { try workspace.removeWork(id: item.id); persist() }
        catch { cooperationMessage = String(describing: error) }
    }

    public func reviewWork(_ item: WorkItem, decision: WorkReviewDecision, comment: String) {
        do {
            _ = try workspace.reviewWork(id: item.id, decision: decision, comment: comment,
                                         expectedRevision: item.revision)
            // A verdict is about the work item, not the page. Approving or requesting changes does not
            // take the tab away: `changesRequested` must leave the agent able to make the revision, and
            // the person takes the page by using it (or by the pause switch), not by reviewing a claim.
            persist()
        } catch { cooperationMessage = String(describing: error) }
    }

    /// A person can keep a reply without changing page control or treating it as a verified fact.
    public func keepPersonAnswer(_ turn: PersonTurn) {
        guard !keptPersonAnswerIDs.contains(turn.id),
              let canonical = personTurns.turns.first(where: { $0.id == turn.id }),
              canonical.state == .answered, let answer = canonical.answer else { return }
        do {
            let tabs = workspace.item(canonical.context.tabID) == nil ? [] : [canonical.context.tabID]
            _ = try workspace.submitWork(sessionID: canonical.sessionID,
                title: String(canonical.question.prefix(160)), summary: answer, tabIDs: tabs,
                isPrivate: canonical.context.isPrivate,
                sourceEvidence: canonical.sourceQuotes.isEmpty ? nil : WorkSourceEvidence(
                    url: canonical.context.url, quotes: canonical.sourceQuotes, capturedAt: canonical.createdAt))
            keptPersonAnswerIDs.insert(canonical.id)
            persist()
        } catch { personTurns.errorMessage = String(describing: error) }
    }

    public func showWorkTab(_ itemID: SidebarItemID) {
        guard let space = workspace.spaceContaining(item: itemID) else {
            cooperationMessage = "This result's tab is no longer open."
            return
        }
        isWorkInboxPresented = false
        select(space: space.id)
        select(item: itemID)
    }
}

extension BrowserController: AgentCooperationAuthorizing {
    public func agentAuthorizeOperation(sessionID: String, tool: String, itemID: SidebarItemID?) throws -> AgentOperationContext {
        let metadata: Set<String> = ["get_cooperation", "capabilities", "list_work", "submit_work", "report_activity", "get_person_turns", "answer_turn"]
        if cooperation.isPaused && !metadata.contains(tool) { throw CooperationError.paused }
        let shared = itemID.flatMap { cooperation.sharedTabs[$0] }
        let context = AgentOperationContext(sessionID: sessionID, tool: tool, itemID: itemID,
            authorizedProfileID: shared?.profileID, generation: cooperation.generation)
        // Fresh-read checks and writer attribution must classify the same inputs.
        let writing = ["navigate", "click", "click_at", "type_text", "fill", "set_field", "press_key",
                       "select_option", "handle_dialog", "scroll", "close_tab", "pin_tab", "move_tab"].contains(tool)
        if let itemID {
            let authority = tabAuthority(for: itemID)
            try cooperation.validate(context, itemID: itemID, url: live(itemID).url ?? item(itemID)?.url,
                writing: writing)
            if authority.isPersonHeld, shared == nil { throw CooperationError.takenOver }
            if let owner = authority.sessionID, owner != sessionID {
                throw CooperationError.foreignSession
            }
            // A write claims an unclaimed agent-space tab. The page's tab outlives the shell command,
            // so this is the only place attribution is created lazily.
            if shared == nil, isInAgentSpace(itemID), writing, case .unclaimed = authority.state {
                setAuthority(.agentOwned(sessionID: sessionID), note: authority.handbackNote, for: itemID)
            }
        }
        return context
    }

    public func agentCooperationSnapshot(sessionID: String) -> CooperationSnapshot {
        var snapshot = cooperation.snapshot(sessionID: sessionID)
        let candidates = workspace.window(windowID)?.allItems.filter {
            $0.kind == .tab && (isInAgentSpace($0.id) || cooperation.sharedTabs[$0.id]?.sessionID == sessionID)
        } ?? []
        snapshot.tabs = Dictionary(uniqueKeysWithValues: candidates.map {
            ($0.id.rawValue, tabAuthority($0.id, sessionID: sessionID))
        })
        return snapshot
    }

    private func tabAuthority(_ itemID: SidebarItemID, sessionID: String) -> TabAuthoritySnapshot {
        let authority = tabAuthority(for: itemID)
        var state: TabAuthoritySnapshot.State
        var reason: String
        var canRead = true
        var needsFreshRead = false
        switch authority.state {
        case .lent(let session, let control, let origin, let fresh, _):
            needsFreshRead = fresh
            if session != sessionID {
                state = .otherSession
                reason = agentActivity.sessions.contains(where: { $0.id == session })
                    ? "shared_with_other_session" : "sharing_session_ended"
                canRead = false
            } else if CooperationModel.origin(of: live(itemID).url ?? item(itemID)?.url) != origin {
                state = .person; reason = "origin_changed"; canRead = false
            } else if control == .person {
                state = .person; reason = "person_takeover"; canRead = false
            } else {
                state = .shared; reason = fresh ? "fresh_read_required" : "shared_with_session"
            }
        case .agentOwned(let owner):
            state = owner == sessionID ? .owned : .otherSession
            reason = owner == sessionID ? "session_owned" : "owned_by_other_session"
            canRead = owner == sessionID
        case .kept:
            state = .person; reason = "result_kept"; canRead = false
        case .claimedByPerson:
            state = .person; reason = "person_takeover"; canRead = false
        case .personal, .unclaimed:
            state = .unclaimed; reason = "available_agent_tab"
        }
        if cooperation.isPaused { reason = "paused"; canRead = false }
        let handbackNote: String?
        if case .lent(_, _, _, _, let lentNote) = authority.state {
            handbackNote = lentNote.isEmpty ? nil : lentNote
        } else if let note = authority.handbackNote, note.sessionID == nil || note.sessionID == sessionID {
            handbackNote = note.text
        } else {
            handbackNote = nil
        }
        return TabAuthoritySnapshot(state: state, reason: reason, canRead: canRead,
            canWrite: canRead && !needsFreshRead, needsFreshRead: needsFreshRead,
            handbackNote: handbackNote)
    }

    public func agentCooperationSessionEnded(sessionID: String) {
        let affected = Set(tabAuthorities.filter {
            if case .agentOwned(let owner) = $0.value.state { return owner == sessionID }
            return false
        }.map(\.key))
            .union(cooperation.sharedTabs.values.filter { $0.sessionID == sessionID }.map(\.itemID))
        for itemID in affected { tabsByItem[itemID]?.endProgrammaticInput() }
        cooperation.sessionEnded(sessionID)
    }
}

extension BrowserController: AgentWorkManaging {
    public func agentListWork(sessionID: String) -> [WorkItem] { workspace.work(for: sessionID) }

    public func agentSubmitWork(sessionID: String, id: String?, title: String,
                                summary: String, tabIDs: [SidebarItemID]) throws -> WorkItem {
        try agentAuthorizeWork(sessionID: sessionID, tabIDs: tabIDs)
        let result = try workspace.submitWork(sessionID: sessionID, id: id, title: title,
                                              summary: summary, tabIDs: tabIDs)
        agentDidSubmitWork(tabIDs: tabIDs)
        return result
    }

    /// The per-tab half of `submit_work`, extracted so a multi-window caller can apply each window's
    /// own rules to the tabs that window holds and still submit **one** result.
    ///
    /// These are the rules that make work evidence rather than a claim: the tab must exist, it must be
    /// the session's own (or explicitly shared with it), and it must not belong to another session.
    /// They are not re-implemented on `WindowRegistry`; that would be the second mutation path this
    /// codebase keeps refusing.
    func agentAuthorizeWork(sessionID: String, tabIDs: [SidebarItemID]) throws {
        for tabID in tabIDs {
            guard workspace.item(tabID) != nil else { throw AgentActionError.noSuchItem(tabID) }
            let shared = cooperation.sharedTabs[tabID]
            guard (shared?.sessionID == sessionID) || isInAgentSpace(tabID) else {
                throw CooperationError.foreignSession
            }
            if let owner = tabAuthority(for: tabID).sessionID, owner != sessionID {
                throw CooperationError.foreignSession
            }
        }
    }

    /// The other half: the session's claim on the submitted tabs, and the save. Paired with
    /// ``agentAuthorizeWork(sessionID:tabIDs:)`` above so both entry points share one set of rules.
    /// Submission is **metadata**: it records what the agent claims it did, and it changes no
    /// authority. The person taking the page — a click on it, the pause switch, ending the session —
    /// is what does; a claim about finished work is not a control transfer.
    ///
    /// This used to `endProgrammaticInput`, `cooperation.takeOver` and insert every submitted tab into
    /// the kept set. The last was the real effect on an agent-space tab, and it made a metadata
    /// verb silently remove write authority for the rest of the session; after `changesRequested` the
    /// agent could not make the revision the person had just asked for. Kept as the one place both
    /// submission paths pass through, so the rule has a name rather than being an absence.
    func agentDidSubmitWork(tabIDs: [SidebarItemID]) {
        _ = tabIDs
    }
}

extension BrowserController: AgentFeedbackRecording {
    /// Records one report through the shared store. No browser state is read or changed: the tool's
    /// whole payload is the agent's own words plus fixed-vocabulary metadata.
    @discardableResult
    public func agentRecordFeedback(
        sessionID: String,
        profileID: EngineProfileID,
        area: AgentFeedback.Area,
        severity: AgentFeedback.Severity,
        message: String,
        tool: String?,
        suggestion: String?,
        environment: String?
    ) throws -> AgentFeedback {
        try feedbackStore.record(
            sessionID: sessionID, profileID: profileID, area: area, severity: severity,
            message: message, tool: tool, suggestion: suggestion, environment: environment
        )
    }
}

extension BrowserController: EngineTabDelegate {
    public func engineTab(_ tab: any EngineTab, didResolveDialog id: String) {
        guard let itemID = itemByTab[tab.id] else { return }
        tab.endProgrammaticInput()
        cooperation.documentChanged(itemID: itemID)
    }

    /// A dialog, file chooser, sign-in prompt or permission notice appeared or went away. The
    /// revision is what makes a SwiftUI list of engine-side surfaces refresh; the surface itself is
    /// read on demand so no page text is copied into observable UI state.
    public func engineTab(_ tab: any EngineTab, didChangeSurfaces surfaces: [EngineNativeSurface]) {
        guard itemByTab[tab.id] != nil else { return }
        nativeSurfaceRevision &+= 1
    }
    /// The page reported a selection, or its clearance. Mapped to the item the tab is showing so the
    /// overlay can be drawn in the pane that owns it; a report for a tab nothing maps to is dropped.
    public func engineTab(_ tab: any EngineTab, didChangeSelection selection: EngineSelection?) {
        guard let itemID = itemByTab[tab.id] else { return }
        if let selection, !selection.text.isEmpty {
            self.selection = SelectionState(itemID: itemID, text: selection.text, box: selection.box)
        } else if self.selection?.itemID == itemID {
            self.selection = nil
        }
    }

    public func engineTab(_ tab: any EngineTab, didUpdate state: EngineNavigationState) {
        guard let itemID = itemByTab[tab.id] else { return }
        var live = liveState[itemID] ?? LiveTabState()
        // Read before they are overwritten: the settle event fires on the true→false edge of `isLoading`,
        // and `title_changed` fires on the edge where the title differs from the last one we saw.
        let wasLoading = live.isLoading
        let previousTitle = live.title
        let previousURL = live.url
        live.title = state.title
        live.url = state.url
        live.isLoading = state.isLoading
        live.progress = state.progress
        live.canGoBack = state.canGoBack
        live.canGoForward = state.canGoForward
        live.faviconURL = state.faviconURL
        liveState[itemID] = live
        cooperation.navigationChanged(itemID: itemID, url: state.url)

        // The ring marks a place in a DOM. A load starting replaces that DOM, so a mark left behind would be
        // pointing at nothing — the one case where no ring is more honest than a ring. This is the load-started
        // edge, not the settle edge: by the time a load settles the old mark has been wrong for a while.
        // Both halves go here, because this is the one event that invalidates the *fact* as well as the
        // point: the sidebar's "the agent acted here" mark would be describing a page that no longer exists.
        if !wasLoading, state.isLoading {
            tab.endProgrammaticInput()
            if cooperation.sharedTabs[itemID] != nil {
                cooperation.documentChanged(itemID: itemID)
            }
            if agentCursor?.itemID == itemID { agentCursor = nil }
            if agentLastActedItemID == itemID { agentLastActedItemID = nil }
        }

        // A shared snapshot describes one document **at one address**. A load replaces the document;
        // a same-document navigation (`pushState`, `replaceState`, a hash change, an SPA route)
        // keeps it but moves the address, which `documentVersion` cannot see. Both make every
        // snapshot of this tab historical rather than current, so the identity compared here is the
        // generation *and* the address (`PageContextIdentity`).
        if !wasLoading, (state.isLoading || previousURL != state.url) {
            _ = invalidateSharedContexts(forTab: itemID, current: tab.pageContextIdentity)
        }

        // A selection is a range in a DOM. A load starting replaces that DOM, so the range is gone and
        // an action bar over it would point at nothing — the same rule as the ring one line up.
        if !wasLoading, state.isLoading, selection?.itemID == itemID {
            selection = nil
        }

        // Persist the address when it actually changes, so restoring a session brings back the
        // page you were on rather than the page you started on. Guarded inside `setURL`.
        if let url = state.url {
            setURL(url, for: itemID)
        }

        // Recorded on every **settled tick**, not on the settle edge — the edge below drives
        // `navigation_finished`. What keeps that from being a visit per tick is the per-tab guard inside
        // `recordVisit`, and what it cannot prevent is a redirect hop that reports its own settled state with
        // a **distinct URL**: that is a different address, so it earns its own row, which is why a search that
        // redirects can appear twice. The comment here used to claim a redirect chain recorded "where it
        // landed rather than every hop"; the code never did that (`HANDOVER.md` §4.F), and detecting a hop in
        // progress is something the engine does not tell us.
        //
        // The profile comes from the tab's own space, because history is attributed per profile now (SR-9)
        // and "which profile visited this" cannot be recovered later from the URL alone.
        if !state.isLoading, let url = state.url, let host = profileHosting(itemID) {
            recordVisit(url, title: state.title, profileID: host.profile, itemID: itemID)
        }

        // The settle transition: a load that was in progress has stopped. Emitted on the *edge*, so a
        // page that reports many settled states produces one `navigation_finished`, not one per tick.
        if wasLoading, !state.isLoading, let host = profileHosting(itemID) {
            report(.navigationFinished(NavigationEvent(
                tabID: itemID, profileID: host.profile, url: state.url?.absoluteString, title: state.title
            )))
        }

        // The title edge. A page may retitle itself long after it settled — an SPA route, a live unread
        // count — which is the fact `navigation_finished` cannot carry; the kit reports it as
        // `didChangeTitle`, and it arrives here as a state change like any other. Emitted only when the
        // value differs, so a progress tick that repeats the same title is not a "change", and the
        // profile is resolved the same way every other event resolves it (fail closed when absent).
        if state.title != previousTitle, let host = profileHosting(itemID) {
            report(.titleChanged(TitleChangedEvent(
                tabID: itemID, profileID: host.profile, title: state.title
            )))
        }

        if itemID == activePane?.itemID {
            syncOmnibox(itemID: itemID, origin: .engine)
        }
    }

    public func engineTab(_ tab: any EngineTab, didFail failure: EngineLoadFailure) {
        guard let itemID = itemByTab[tab.id] else { return }
        // ERR_ABORTED is the engine saying **we** stopped this load — a pane re-host, a newer
        // navigation, a policy refusal. It is not the page failing, and recording it left a
        // "stopped before it loaded" banner over a page that was on screen and fine. Measured on
        // every pane move: the move re-hosts the browser and CEF reports the interrupted load.
        if failure.code == -3 || failure.message.localizedCaseInsensitiveContains("ABORTED") {
            return
        }
        liveState[itemID, default: LiveTabState()].failure = failure
        // The code, never the URL or the engine's message: both are page-derived.
        AppLog.engine.error("load failed code=\(failure.code, privacy: .public)")
        if let host = profileHosting(itemID) {
            report(.loadFailed(LoadFailedEvent(
                tabID: itemID,
                profileID: host.profile,
                url: failure.url,
                code: failure.code,
                message: failure.message,
                blocked: false
            )))
        }
    }

    public func engineTabDidClose(_ tab: any EngineTab) {
        guard let itemID = itemByTab[tab.id] else { return }
        itemByTab[tab.id] = nil
        tabsByItem[itemID] = nil
    }

    public func engineTab(_ tab: any EngineTab, didRequestNewTab request: EngineNewTabRequest) -> Bool {
        guard let itemID = itemByTab[tab.id], let source = workspace.spaceContaining(item: itemID) else { return false }
        if agentControlsTab(itemID) {
            return false
        }
        openTab(url: request.url, spaceID: source.id)
        return true
    }

    public func engineTab(
        _ tab: any EngineTab,
        decidePermission request: EnginePermissionRequest
    ) -> EnginePermissionDecision {
        guard request.permission != .other,
              let origin = CooperationModel.origin(of: request.requestingOrigin),
              origin == CooperationModel.origin(of: tab.state.url),
              let itemID = itemByTab[tab.id] else { return .deny }
        guard let profile = workspace.profile(tab.profileID) else { return .deny }
        if agentControlsTab(itemID) { return .deny }
        let isPrivate = profile.isIncognito && !profile.isAgentProfile
        let profileKey = isPrivate ? "private:" + profile.id.rawValue : "profile:" + profile.storageID
        let key = profileKey + "|" + origin + "|" + request.permission.rawValue
        let saved = isPrivate ? privateSitePermissions[key] : settings.sitePermissions[key]
        if let allowed = saved { return allowed ? .grant : .deny }
        if !pendingSitePermissions.contains(where: { $0.id == key }) {
            pendingSitePermissions.append(SitePermissionNotice(id: key, itemID: itemID,
                origin: origin, permission: request.permission.rawValue, isPrivate: isPrivate))
        }
        note("A site permission is waiting in cooperation controls")
        return .prompt
    }

    /// Dismisses whichever overlay is open. Returns whether it closed anything.
    ///
    /// Exists so a key monitor can close an overlay no matter where the keyboard focus is — the CEF
    /// view holds first responder, so SwiftUI's own `.keyboardShortcut(.escape)` never fires, which
    /// is why Escape did nothing even though the button advertised it.
    @discardableResult
    public func dismissTopmostOverlay() -> Bool {
        // It is drawn over the page and under nothing, so Escape means "keep the agent working" first.
        if pendingTakeoverItemID != nil { cancelTakeover(); return true }
        if isUpdatePresented { isUpdatePresented = false; return true }
        if isQuickSwitchPresented { isQuickSwitchPresented = false; return true }
        if isWorkInboxPresented { isWorkInboxPresented = false; return true }
        // Find is checked **first** because it is drawn above every other overlay: it is a thin bar over
        // the panes rather than a full-page sheet, so it can be open at the same time as the palette or
        // a settings sheet. Closing it first is what makes Escape mean "the thing on top" — and it is
        // also why it is in the `isOverlayPresented` closure in `BrowserRootView` at all.
        if isFindPresented { dismissFind(); return true }
        // The cheat-sheet is drawn just below find and above every other full overlay (`BrowserRootView`
        // stacks it last but one), so when two are somehow open Escape must close *it* first — otherwise
        // Escape would close the sheet's neighbour and leave the thing on top untouched.
        if isShortcutsPresented { isShortcutsPresented = false; return true }
        if isPalettePresented { isPalettePresented = false; return true }
        if isSettingsPresented { isSettingsPresented = false; return true }
        if isHistoryPresented { isHistoryPresented = false; return true }
        if isBookmarksPresented { isBookmarksPresented = false; return true }
        if isAgentFeedbackPresented { isAgentFeedbackPresented = false; return true }
        if isDownloadsPresented { isDownloadsPresented = false; return true }
        if isImportPresented { isImportPresented = false; return true }
        if isProfileSwitcherPresented { isProfileSwitcherPresented = false; return true }
        if isSpaceManagerPresented { isSpaceManagerPresented = false; return true }
        if isFolderRenamePresented { isFolderRenamePresented = false; return true }
        if isArchivePresented { isArchivePresented = false; return true }
        if isAgentWorkPresented { closeAgentWorkPanel(); return true }
        // The agent surface is a sidebar section, not an overlay, so it is collapsed last: Escape
        // must close the thing on top before it takes away the place you are working in.
        if isCooperationPresented { isCooperationPresented = false; return true }
        if restorePaneLayout() { return true }
        return false
    }

    /// Policy: allow, unless the address is on the blocklist.
    ///
    /// CEF raises this for top-level *and* sub-frame navigations, so this refuses an ad iframe and
    /// a tracking redirect as well as a whole-page hop. It is deliberately *not* called for
    /// subresources inside a loaded document — see `EngineNavigationRequest`. That boundary is
    /// the honest limit of what a browser can block at this seam today.
    public func engineTab(
        _ tab: any EngineTab,
        decideNavigation request: EngineNavigationRequest
    ) -> EngineNavigationDecision {
        guard settingsStore.filterList.shouldBlock(request.url) else { return .allow }

        // Never silent. A browser that refuses to load something without saying so is
        // indistinguishable from one that is broken — and once an agent can drive navigation,
        // "this was blocked" is precisely the event that must not be swallowed.
        note("Blocked \(request.url.host() ?? request.url.absoluteString)")
        // The other half of §5's "blocked must not look like failed": this is a *refusal*, and it is
        // reported as one (`blocked: true`) rather than left to be inferred from a navigation that
        // simply never finished.
        if let itemID = itemByTab[tab.id], let host = profileHosting(itemID) {
            report(.loadFailed(LoadFailedEvent(
                tabID: itemID,
                profileID: host.profile,
                url: request.url.absoluteString,
                blocked: true
            )))
        }
        return .cancel
    }

    // MARK: Downloads

    /// Policy: allow, but choose the destination ourselves.
    ///
    /// Two reasons not to hand the engine's default (`.allow(destination: nil)`) straight
    /// through. It would use the raw suggested name, which is attacker-controlled — see
    /// `DownloadDestination`. And it would let a second download of `report.pdf` destroy the
    /// first.
    public func engineTab(_ tab: any EngineTab, decideDownload download: EngineDownload) -> EngineDownloadDecision {
        guard let itemID = itemByTab[tab.id], let source = workspace.spaceContaining(item: itemID) else { return .deny }
        if agentControlsTab(itemID) {
            note("Take over this tab to download the file yourself")
            return .deny
        }
        let directory = downloadsDirectory()

        let destination = DownloadDestination.unique(in: directory, preferredName: download.suggestedName) {
            FileManager.default.fileExists(atPath: $0.path)
        }

        // The tab's profile, resolved once: it scopes both the stored item and the announcing event,
        // so the download an agent may read back and the event it is told about are the same
        // profile's. A tab whose profile cannot be resolved leaves the item unattributed rather than
        // guessing — and a scoped read never returns an unattributed item (`SECURITY-REVIEW.md` SR-9's
        // rule, applied to downloads as well as history).
        let owner = itemByTab[tab.id].flatMap(profileHosting)

        // An incognito profile — private or the agent's — leaves no trace: the download store is
        // persisted, so a row would keep the source URL and file name the profile exists to forget.
        // The download itself still proceeds; it just is not recorded.
        let recordsDownload = owner.map { workspace.profile($0.profile)?.isIncognito != true } ?? true
        if recordsDownload {
            downloads.begin(
                engineID: download.id,
                fileName: destination.lastPathComponent,
                sourceURL: download.url,
                destination: destination,
                profileID: owner?.profile
            )
            saveDownloads()
        }
        note("Downloading \(destination.lastPathComponent)")
        // Announced here — where the download is registered and its destination chosen — rather than from
        // a progress tick, because "started" is the edge and a progress callback fires repeatedly. Scoped
        // by the tab's profile like every other event, so a download in the user's profile is not told to
        // the agent (`AGENT-SURFACE.md` §6, and §5's rule that the stream is not a way to watch the
        // person). The name carried is the sanitised destination, not the page's raw suggestion.
        if let itemID = itemByTab[tab.id], let owner {
            report(.downloadStarted(DownloadStartedEvent(
                tabID: itemID,
                profileID: owner.profile,
                url: download.url?.absoluteString,
                fileName: destination.lastPathComponent
            )))
        }
        return .allow(destination: destination)
    }

    public func engineTab(_ tab: any EngineTab, didUpdateDownload download: EngineDownload) {
        guard downloads.applyProgress(
            engineID: download.id,
            receivedBytes: download.receivedBytes,
            totalBytes: download.totalBytes,
            isComplete: download.isComplete,
            isCanceled: download.isCanceled,
            destination: download.destination
        ) else { return }

        saveDownloads()
        if download.isComplete { note("Downloaded \(download.suggestedName)") }
    }

    public func clearDownloads() {
        downloads.removeAll()
        saveDownloads()
        note("Downloads cleared")
    }

    private func saveDownloads() {
        do {
            try downloads.save()
        } catch {
            note("Could not save downloads: \(error)")
        }
    }
}

extension BrowserController {
    /// Builds a controller from persisted state, falling back to a fresh workspace.
    public static func make(
        engine: any EngineApplication,
        store: WorkspaceStore?,
        history: HistoryStore,
        downloads: DownloadStore,
        settings: SettingsStore?,
        bookmarks: BookmarkStore = BookmarkStore(fileURL: URL(fileURLWithPath: "/dev/null")),
        conversationStore: ConversationStore? = nil,
        commandUsageStore: CommandUsageStore? = nil,
        pageSessionStore: PageSessionStore? = nil,
        diagnostics: DiagnosticsService? = nil,
        agentActivity: AgentActivityModel? = nil,
        sharedHistory: SharedHistory? = nil,
        sharedDownloads: SharedDownloads? = nil,
        sharedSettings: SharedSettings? = nil,
        sharedBookmarks: SharedBookmarks? = nil,
        feedback: AgentFeedbackStore = AgentFeedbackStore(fileURL: URL(fileURLWithPath: "/dev/null")),
        sharedFeedback: SharedFeedback? = nil
    ) -> BrowserController {
        // A **placeholder** identity, deliberately: `bootstrap` needs *an* id, but a real engine
        // profile can only be minted from the profile's *name*, which is a property of the model. Both
        // paths below then go through `alignProfiles`, so a fresh workspace and a loaded one take the
        // same route and exactly one engine profile exists either way — minting one here as well would
        // leave a second, unreferenced profile with its own request context and directory on disk.
        let startup = WorkspaceStartup.load(store: store,
            restoringTabs: settings?.settings.restoreSessionOnLaunch != false)
        var workspace = startup.workspace

        // Always, and that is the fix for a silent bug rather than tidiness. Ids are minted per launch
        // while the workspace persists them, so from the second launch onwards every persisted id names
        // nothing, `makeTab(profile:)` looks it up and finds `nil`, and every tab runs in the *global*
        // request context — no failure, no log, and per-profile isolation quietly absent. See
        // `alignProfiles`.
        for index in workspace.profiles.indices where workspace.profiles[index].isAgentProfile {
            workspace.profiles[index].isIncognito = !(settings?.settings.persistAgentSessions ?? false)
        }
        let profileRemap = Self.alignProfiles(&workspace, with: engine)

        // The workspace is re-pointed above. These three stores are *not* part of it, and they persist
        // the same per-launch id: without this, the agent's scoped history/downloads answer "nothing"
        // after every relaunch while the person's unscoped UI still shows the rows, and every revisit
        // duplicates one because dedupe is `(url, profileID)`.
        //
        // Persist the rewrite, not just the in-memory value: the next launch mints a different id
        // again, and a mapping of last-launch-id → this-launch-id cannot resolve a row still written
        // with two-launches-ago's id.
        var history = history
        var downloads = downloads
        var bookmarks = bookmarks
        if !profileRemap.isEmpty {
            if let sharedHistory {
                var store = sharedHistory.store
                if store.remapProfiles(profileRemap) > 0 {
                    try? store.save()
                    sharedHistory.replace(store)
                }
            } else if history.remapProfiles(profileRemap) > 0 {
                try? history.save()
            }
            if let sharedBookmarks {
                var store = sharedBookmarks.store
                if store.remapProfiles(profileRemap) > 0 {
                    try? store.save()
                    sharedBookmarks.replace(store)
                }
            } else if bookmarks.remapProfiles(profileRemap) > 0 {
                try? bookmarks.save()
            }
            if let sharedDownloads {
                var store = sharedDownloads.store
                if store.remapProfiles(profileRemap) > 0 {
                    try? store.save()
                    sharedDownloads.replace(store)
                }
            } else if downloads.remapProfiles(profileRemap) > 0 {
                try? downloads.save()
            }
            if let pageSessionStore, var archive = try? pageSessionStore.load(),
               archive.remapProfiles(profileRemap) > 0 {
                try? pageSessionStore.save(archive)
            }
        }
        // And the agent's own surface, which nothing used to create: a profile and a space for the
        // agent's tabs to live in. Order matters — after alignment, so the profile it creates is one
        // this launch's engine actually has.
        Self.ensureAgentSurface(&workspace, with: engine, persistent: settings?.settings.persistAgentSessions ?? false)

        func controller(with workspace: Workspace, windowID: WindowID, isFreshStart: Bool) -> BrowserController {
            let controller = BrowserController(
                engine: engine, workspace: workspace, windowID: windowID,
                store: startup.store, history: history, downloads: downloads, settings: settings,
                conversationStore: conversationStore, commandUsageStore: commandUsageStore,
                pageSessionStore: pageSessionStore, diagnostics: diagnostics,
                agentActivity: agentActivity, sharedHistory: sharedHistory,
                sharedDownloads: sharedDownloads, sharedSettings: sharedSettings,
                bookmarks: bookmarks, sharedBookmarks: sharedBookmarks,
                feedback: feedback, sharedFeedback: sharedFeedback
            )
            controller.statusMessage = startup.notice
            controller.workspaceRecoveryMessage = startup.recoveryURL == nil ? nil : startup.notice
            controller.workspaceRecoveryURL = startup.recoveryURL
            if startup.recoveryURL != nil {
                AppLog.workspace.notice("workspace recovered from backup")
            }
            let scopedPermissions = controller.settings.sitePermissions.filter { $0.key.hasPrefix("profile:") }
            if scopedPermissions != controller.settings.sitePermissions {
                controller.settings.sitePermissions = scopedPermissions
            }
            // A fresh workspace starts blank, so the homepage applies there and nowhere else. A
            // restored session keeps the page the person left open.
            if isFreshStart { controller.applyHomepageIfBlank() }
            // Record the starting state immediately. Otherwise a fresh launch is not persisted
            // until the first mutation, so quitting without doing anything loses the workspace.
            controller.persist()
            return controller
        }

        guard let window = workspace.windows.first else {
            // `bootstrap` always produces a window, so this is unreachable — but a crash here
            // would be a bad way to find that out. The profile id is the *aligned* one already in
            // `workspace`, so the fallback does not mint a second engine profile either.
            let fallback = Workspace.bootstrap(
                defaultProfileID: workspace.defaultProfileID ?? .mint()
            )
            return controller(with: fallback, windowID: fallback.windows[0].id, isFreshStart: true)
        }

        return controller(with: workspace, windowID: window.id, isFreshStart: startup.isFreshStart)
    }

    /// Ensures the workspace has the agent's own profile and a space for its tabs.
    ///
    /// Locked decision 4 says the agent gets a **dedicated profile**, and `AGENT-SURFACE.md` §6 says an
    /// agent "is bound to one profile". Neither was true: nothing created an agent profile at all, so an
    /// agent's tabs were the user's tabs, sharing one context with their logged-in identity. The
    /// capability layer was the only thing standing between the two, which is not the boundary the docs
    /// promised.
    ///
    /// The profile is **in-memory** (`isIncognito`), and that is a forced choice rather than a
    /// preference: a persistent per-profile context cannot be created in this configuration
    /// (`ARCHITECTURE.md` §1), while an in-memory one is genuinely isolated — and "an agent's browsing
    /// leaves nothing behind" is the right reading of an agent profile anyway.
    ///
    /// The space is what actually routes tabs: a browser is created for the **space's** profile
    /// (`createTab`), so an agent tab only gets the agent's context because it opens into this space.
    /// It is visible in the space switcher on purpose — §8 makes the agent's surface something the
    /// person can see and reclaim, not something hidden.
    private static func ensureAgentSurface(
        _ workspace: inout Workspace,
        with engine: any EngineApplication,
        persistent: Bool = false
    ) {
        var agentProfileID = workspace.agentProfileID
        if agentProfileID == nil {
            let fresh = engine.makeProfile(name: Self.agentProfileName, incognito: !persistent)
            workspace.profiles.append(
                Profile(id: fresh, name: Self.agentProfileName, isIncognito: !persistent, isAgentProfile: true)
            )
            agentProfileID = fresh
        }
        guard let agentProfileID else { return }

        // One agent space per window. A window with no agent space would leave the agent's `open_tab`
        // with nowhere of its own to go, which is how the boundary would quietly stop applying.
        for windowIndex in workspace.windows.indices {
            let hasAgentSpace = workspace.windows[windowIndex].spaces.contains { $0.profileID == agentProfileID }
            if !hasAgentSpace {
                workspace.windows[windowIndex].spaces.append(
                    Space(title: Self.agentSpaceTitle, profileID: agentProfileID)
                )
            }
        }
    }

    /// The agent's profile and space names. Two constants because two call sites must agree, and a
    /// disagreement would create a *second* agent profile on the next launch rather than being noticed.
    static let agentProfileName = "Agent"
    static let agentSpaceTitle = "Agent"

    /// The space the agent's tabs belong in, if the workspace has one.
    ///
    /// Public because it answers a question two other layers legitimately ask: which space is the
    /// agent's (§8 wants its surface *visible*, not inferred), and whether the agent is bound where the
    /// docs say it is.
    public var agentSpaceID: SpaceID? {
        guard let agentProfileID = workspace.agentProfileID else { return nil }
        return window?.spaces.first { $0.profileID == agentProfileID }?.id
    }

    /// The agent's own profile (`nil` when the workspace has none yet), if the workspace has one.
    private var agentProfileID: EngineProfileID? { workspace.agentProfileID }

    /// The space a session's tabs open into: its own, created lazily and named after the session.
    /// `nil` (no live session context — a unit test, or a menu path) falls back to the window's
    /// shared agent space, so a context-less creator behaves exactly as before.
    ///
    /// Created on the first open, not at session start: sessions that never open a tab should not
    /// mint spaces to be swept later. An ended session's space is kept — the sidebar's Agent group
    /// is the record of whose tabs those were, and reclaim closes the tabs, not the name.
    private func agentSpaceID(forSession sessionID: String?) -> SpaceID? {
        if let sessionID, let mapped = agentSessionSpaces[sessionID], workspace.space(mapped) != nil {
            return mapped
        }
        guard let sessionID, let profileID = agentProfileID,
              let created = workspace.addSpace(title: sessionName(for: sessionID), profileID: profileID, to: windowID)
        else {
            return agentSpaceID
        }
        agentSessionSpaces[sessionID] = created
        persist()
        return created
    }

    private func sessionName(for sessionID: String) -> String {
        agentActivity.sessions.first(where: { $0.id == sessionID })?.name ?? "Agent"
    }

    /// The session that owns a tab's space, if the tab lives in a per-session space.
    func sessionID(for spaceID: SpaceID) -> String? {
        agentSessionSpaces.first(where: { $0.value == spaceID })?.key
    }

    /// How many spaces the profile holds — the number the collapsed AGENT group shows.
    ///
    /// Zero when there is no agent space, so a count can never imply a space that does not exist.
    public var agentItemCount: Int {
        guard let agentSpaceID, let space = workspace.space(agentSpaceID) else { return 0 }
        return space.allItems.count
    }

    /// The agent's rows to render — and **only while the person has opened the group**.
    ///
    /// Empty when collapsed. That is deliberate: "no agent title is visible without a person action"
    /// becomes a property of the model rather than a condition a view has to remember, so a view that
    /// lost the guard would render nothing rather than leak titles.
    public var agentSectionItems: [SidebarItem] {
        guard isAgentSectionExpanded,
              let agentSpaceID,
              let space = workspace.space(agentSpaceID)
        else { return [] }
        return space.allItems
    }

    /// The group header's accessibility label: the literal name and a count, never a title, URL,
    /// session name or activity line (D2).
    public var agentSectionLabel: String {
        "Agent tabs, \(agentItemCount)"
    }

    /// Flips the AGENT group, for the person's header click. No agent event calls this, and it moves
    /// no space, pane, tab, omnibox, selection or focus.
    public func toggleAgentSection() {
        isAgentSectionExpanded.toggle()
    }

    /// Re-points a loaded workspace's profile identities at the profiles this launch's engine minted,
    /// **by name**.
    ///
    /// Profile ids come from `EngineProfileID.mint()` — fresh every launch — while the workspace
    /// persists them. From the second launch onwards every persisted id therefore names nothing,
    /// `EngineApplication.makeTab(profile:)` looks it up and finds `nil`, and **every tab silently runs
    /// in the global request context**. Silent is the operative word: nothing fails, nothing logs,
    /// pages load normally, and the only visible sign is that per-profile isolation — locked decision
    /// 4's whole point — is not in force. Measured three ways before it was believed: CEF logged
    /// `Cannot create profile at path …/Profiles/Default`, the profile's own directory stayed empty
    /// while the page's `localStorage` landed in the global user-data directory, and the workspace file
    /// held an id no live profile had.
    ///
    /// The durable key is the **name**, because the name is what puts a profile's directory on disk and
    /// what a person chose when they made it. So ids are rewritten to whatever the engine minted this
    /// launch, and a profile the engine cannot name is left exactly as it is rather than guessed at.
    @discardableResult
    static func alignProfiles(
        _ workspace: inout Workspace, with engine: any EngineApplication
    ) -> [EngineProfileID: EngineProfileID] {
        var minted: [EngineProfileID: EngineProfileID] = [:]
        let defaultProfileID = workspace.defaultProfileID
        for profile in workspace.profiles {
            // The default profile keeps the engine's global storage. Every other persistent profile
            // is addressed by its **storageID**, not its display name, so renaming it cannot move
            // its cookies to a different directory.
            let engineName: String
            if profile.isAgentProfile {
                engineName = profile.name
            } else if profile.id == defaultProfileID {
                engineName = "Default"
            } else {
                engineName = profile.storageID
            }
            minted[profile.id] = engine.makeProfile(name: engineName, incognito: profile.isIncognito)
        }
        guard !minted.isEmpty else { return [:] }

        // `Profile.id` is a `let`, deliberately — an identity that could be reassigned in place is one
        // that can disagree with the `Space.profileID` next to it — so the value is rebuilt rather
        // than mutated.
        workspace.profiles = workspace.profiles.map { profile in
            guard let fresh = minted[profile.id] else { return profile }
            return Profile(
                id: fresh,
                name: profile.name,
                isIncognito: profile.isIncognito,
                isAgentProfile: profile.isAgentProfile,
                storageID: profile.storageID
            )
        }
        for windowIndex in workspace.windows.indices {
            for spaceIndex in workspace.windows[windowIndex].spaces.indices {
                let persisted = workspace.windows[windowIndex].spaces[spaceIndex].profileID
                if let fresh = minted[persisted] {
                    workspace.windows[windowIndex].spaces[spaceIndex].profileID = fresh
                }
            }
        }
        return minted
    }
}

// MARK: - AgentActionPerforming

/// The agent's mutations are the **menu's** mutations.
///
/// Declared in this file rather than in its own, for one concrete reason: `closePane(paneID:)` is
/// `private`, and `private` is file-scoped, so an extension elsewhere could not call it without
/// widening the access — and widening an access level for the agent's convenience is the wrong
/// direction of fit. The seam adapts to the controller, not the other way round.
extension BrowserController: AgentActionPerforming {

    @discardableResult
    public func agentOpenTab(url: URL?, spaceID: SpaceID?) throws -> SidebarItemID {
        try validateAgentOperation(writing: true)
        // The agent opens tabs in **its own space**, and a `space_id` naming any other is refused rather
        // than honoured. That is the boundary decision 4 describes, made structural: a tab placed in the
        // user's space would be a tab in the user's *profile*, sharing their logged-in identity — which
        // is exactly what the dedicated profile exists to prevent. Honouring the argument would make the
        // profile boundary advisory, and a boundary that can be argued around is not one.
        guard let agentSpace = agentSpaceID else { throw AgentActionError.noAgentSpace }
        // The **session's** space unless the caller named one: tabs of one session must not land
        // in another's, and selecting the shared "Agent" space wholesale is what made two agents
        // close each other's tabs. An explicit `space_id` is honoured when it belongs to the agent
        // profile (the caller's own session space, usually) and refused when it does not — the
        // boundary decision 4 describes, made structural: a tab placed in the user's *profile*
        // space would share the logged-in identity the dedicated profile exists to withhold.
        let target: SpaceID
        if let requested = spaceID {
            guard workspace.space(requested)?.profileID == agentProfileID else {
                throw AgentActionError.foreignSpace(requested)
            }
            target = requested
        } else {
            guard let routed = agentSpaceID(forSession: AgentOperationContext.current?.sessionID) else {
                throw AgentActionError.noAgentSpace
            }
            target = routed
        }
        // Checked before opening, not after: `prev` diffing against a space that does not exist would
        // find the wrong item rather than fail, which is the kind of success worth refusing.
        guard let space = workspace.space(target) else { throw AgentActionError.noSuchSpace(target) }
        let before = Set(space.allItems.map(\.id))
        openTab(url: url, spaceID: target)

        // `openTab` returns nothing, because it is a UI action and the UI does not need the id back —
        // while `Workspace.openTab` *does* return one, so the value exists and is simply dropped one
        // layer down. Recovered by diffing the space here, which is a wart: if `OpenTabEdit` ever
        // carries its id out through `UndoStack.perform`, this should use that instead of guessing.
        guard let created = workspace.space(target)?.allItems.map(\.id).first(where: { !before.contains($0) }) else {
            throw AgentActionError.openFailed
        }

        // A browser now, in the offscreen host — which is what `AGENT-SURFACE.md` §8 means by agent tabs
        // being "born in the offscreen host": they live in the agent's space, which nothing displays, so
        // without this the tab would have no browser until a person looked at it, and the agent could
        // not read or drive what it just opened. The host is invisible, takes no focus and cannot flash
        // on screen, and a pane that later shows the tab retires this browser for its own.
        ensureTab(for: created)
        return created
    }

    /// Opens a second pane beside `itemID`, duplicating its address (or using `url`), and returns
    /// both the new tab and the pane that shows it.
    ///
    /// **Only the agent's own space may be split.** Sharing a page delegates *that page*, not the
    /// person's arrangement — the same rule `set_pane_width` already carries. So this never reshapes
    /// the person's screen; it lets an agent build its own workspace, which is what a montage of a
    /// film beside its research actually is.
    public func agentOpenSplit(itemID: SidebarItemID, url: URL?) throws -> AgentSplitResult {
        try validateAgentOperation(itemID: itemID, writing: true)
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
        guard let source = workspace.item(itemID) else { throw AgentActionError.noSuchItem(itemID) }
        guard case .tab = source.content else { throw AgentActionError.notAPage(itemID) }
        guard let space = workspace.spaceContaining(item: itemID) else {
            throw AgentActionError.notOpenInPane(itemID)
        }
        let target = url ?? source.url
        let before = Set(space.allItems.map(\.id))
        openTab(url: target, spaceID: space.id)
        guard let created = workspace.space(space.id)?.allItems.map(\.id).first(where: { !before.contains($0) }),
              let pane = workspace.space(space.id)?.content.first(where: { $0.itemID == created })
        else { throw AgentActionError.openFailed }
        ensureTab(for: created)
        if let sessionID = AgentOperationContext.current?.sessionID {
            agentAttributeTab(created, toSession: sessionID)
        }
        return AgentSplitResult(itemID: created, paneID: pane.id, sourceItemID: itemID,
                                url: target?.absoluteString)
    }

    /// Closes the pane showing an agent-owned tab. The tab is archived through the person's close path,
    /// so the last-pane rule and undo still apply.
    public func agentCloseSplit(itemID: SidebarItemID) throws -> AgentClosedSplit {
        try validateAgentOperation(itemID: itemID, writing: true)
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
        guard let space = workspace.spaceContaining(item: itemID),
              let pane = space.content.first(where: { $0.itemID == itemID })
        else { throw AgentActionError.notOpenInPane(itemID) }
        let enforcement = space.id == activeSpace?.id
        guard !enforcement || workspace.canClosePane(pane.id) else { throw AgentActionError.lastTab }
        closePane(paneID: pane.id, enforcingLastPaneRule: enforcement, origin: .agent)
        return AgentClosedSplit(itemID: itemID, paneID: pane.id)
    }

    public func agentNavigate(itemID: SidebarItemID, to url: URL) throws {        try validateAgentOperation(itemID: itemID, writing: true)
        if let shared = cooperation.sharedTabs[itemID], CooperationModel.origin(of: url) != shared.origin {
            throw CooperationError.originChanged
        }
        try requireAgentItem(itemID)
        // `.agent`, not the default: the tab may be the one on screen — the agent's space can be active —
        // and an agent navigation must never rewrite the person's address bar (G8).
        navigate(itemID: itemID, to: url, origin: .agent)
    }

    public func agentCloseTab(itemID: SidebarItemID) throws {
        try validateAgentOperation(itemID: itemID, writing: true)
        // Sharing page content does not delegate the person's tab organization.
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
        try requireAgentItem(itemID)

        // The pane is looked up in the tab's **own space**, not the active one, and that is a fix
        // rather than a preference. An agent's tabs live in the agent's space, which nothing displays:
        // keying this on `panes` (the *active* space's panes) made `close_tab` unusable for exactly the
        // tabs an agent can own — and the only workaround, switching the window to the agent's space
        // first, is the intrusion `AGENT-SURFACE.md` §8 exists to prevent.
        guard let space = workspace.spaceContaining(item: itemID),
              let pane = space.content.first(where: { $0.itemID == itemID })
        else { throw AgentActionError.notOpenInPane(itemID) }

        // The last-pane rule is a *display* rule, so it binds only the space on screen. Enforcing it
        // on the agent's own space would mean an agent could never close the only tab it opened, which
        // is the common case; the model allows a space with zero panes for exactly this reason.
        let enforcement = space.id == activeSpace?.id
        guard !enforcement || workspace.canClosePane(pane.id) else { throw AgentActionError.lastTab }
        // Captured before the close, because afterwards the item is gone from the sidebar and there is
        // nothing left to restore. Only a close that actually happened is kept, so a refused close
        // cannot leave a phantom on the stack.
        let closing = workspace.item(itemID)
        closePane(paneID: pane.id, enforcingLastPaneRule: enforcement, origin: .agent)
        if let closing, workspace.item(itemID) == nil {
            let key = agentClosedTabsKey
            agentClosedTabs[key, default: []].append(closing)
            if let count = agentClosedTabs[key]?.count, count > Self.agentClosedTabsLimit {
                agentClosedTabs[key]?.removeFirst(count - Self.agentClosedTabsLimit)
            }
        }
    }

    /// Closes every tab matching `filter` across the **agent's own profile**, up to `limit` tabs
    /// considered.
    ///
    /// The batch sibling of ``agentCloseTab(itemID:)``: each close goes through the same
    /// `closePane` path a single close takes, so archiving, the last-pane rule and the
    /// `restore_last_closed` stack behave identically per tab.
    ///
    /// **The candidate set is every space in the agent's profile — the session spaces included.**
    /// A `space_id` filter narrows within that set; a space outside the agent profile (a person's
    /// space) narrows it to nothing, exactly as `agentCloseTab` refuses it.
    /// Filters match the tab's live address and title where a browser exists — falling back to the
    /// model's stored values — so a heavy page that never rendered still matches by its address.
    ///
    /// **Authority is per-tab, and a protected tab is a skip, not a batch failure.** A tab the
    /// person kept or took back is never bulk-closed, a tab owned by another session is not this
    /// session's to close, and the pane the person is looking at is never moved as a side effect
    /// of a batch. Skips are reported by id so the caller can retry exactly those. The batch-level
    /// `validateAgentOperation(itemID: nil, writing: true)` still refuses the whole batch when the
    /// caller holds no authority at all (paused, stale generation).
    public func agentCloseTabs(filter: AgentTabCloseFilter, limit: Int) throws -> AgentClosedTabs {
        try validateAgentOperation(itemID: nil, writing: true)
        let budget = min(max(limit, 1), 50)
        let sessionID = AgentOperationContext.current?.sessionID
        var result = AgentClosedTabs()
        guard let profileID = agentProfileID,
              let window = workspace.window(windowID),
              !window.spaces.isEmpty else { return result }
        let spaces = window.spaces.filter { $0.profileID == profileID }
        guard !spaces.isEmpty else { return result }
        var considered = 0
        for item in spaces.flatMap(\.allItems) {
            if considered >= budget { break }
            guard case .tab = item.content else { continue }
            let itemID = item.id
            // A filter naming a space narrows the agent's own set to that space; a space outside
            // the agent profile cannot contain a match, so it narrows to nothing.
            if let wanted = filter.spaceID,
               workspace.spaceContaining(item: itemID)?.id != wanted { continue }
            let address = live(itemID).url ?? item.url
            let title = live(itemID).title.isEmpty ? item.title : live(itemID).title
            if let prefix = filter.urlPrefix,
               !(address?.absoluteString.hasPrefix(prefix) ?? false) { continue }
            if let needle = filter.titleContains,
               !title.localizedCaseInsensitiveContains(needle) { continue }
            considered += 1
            let authority = tabAuthority(for: itemID)
            switch authority.state {
            case .kept, .claimedByPerson:
                result.skipped.append(itemID)
                continue
            case .agentOwned(let owner):
                if let sessionID, owner != sessionID { result.skipped.append(itemID); continue }
            case .lent(let owner, _, _, _, _):
                if let sessionID, owner != sessionID { result.skipped.append(itemID); continue }
                if authority.isPersonHeld { result.skipped.append(itemID); continue }
            default:
                break
            }
            // Same guards as `agentCloseTab`, as skips rather than throws: the pane the person is
            // looking at is never a side effect, and the last-pane rule binds the space on screen.
            guard let hosting = workspace.spaceContaining(item: itemID),
                  let pane = hosting.content.first(where: { $0.itemID == itemID }) else {
                result.skipped.append(itemID)
                continue
            }
            let enforcement = hosting.id == activeSpace?.id
            if enforcement, hosting.activePaneID == pane.id {
                result.skipped.append(itemID)
                continue
            }
            guard !enforcement || workspace.canClosePane(pane.id) else {
                result.skipped.append(itemID)
                continue
            }
            let closing = workspace.item(itemID)
            closePane(paneID: pane.id, enforcingLastPaneRule: enforcement, origin: .agent)
            if let closing, workspace.item(itemID) == nil {
                result.closed.append(itemID)
                let key = agentClosedTabsKey
                agentClosedTabs[key, default: []].append(closing)
                if let count = agentClosedTabs[key]?.count, count > Self.agentClosedTabsLimit {
                    agentClosedTabs[key]?.removeFirst(count - Self.agentClosedTabsLimit)
                }
            } else {
                result.skipped.append(itemID)
            }
        }
        return result
    }

    // MARK: Session reclaim (§8)

    /// Records that a session opened `itemID`, which is what lets `agentReclaimTabs` close it later.
    ///
    /// A **foreign item is ignored rather than attributed**, and that guard is the boundary rather
    /// than a formality: attribution is the only thing that makes reclaim able to close a tab. Without
    /// it, a session that named one of the person's tabs could have that tab closed when the session
    /// ended — a close the person never asked for, on a tab the session was never allowed to touch.
    /// Nothing is thrown, because the call site has already created the tab and a refusal there would
    /// report a failure for a tab that exists; the item simply carries no attribution.
    public func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {
        guard isInAgentSpace(itemID) else { return }
        setAuthority(.agentOwned(sessionID: sessionID), for: itemID)
    }

    /// A transport ended. Its page-session attachments end with it; the tabs it opened do not.
    ///
    /// H5's whole point: a tab is owned by its page session, not by the shell command that opened it.
    /// Dropping the transport attribution is what lets the next connection read the same tab —
    /// `validateAgentOperation` would otherwise answer `foreignSession` for a session that is gone.
    /// Nothing is closed and nothing is archived; the person's close still takes the normal path.
    public func agentDetachSession(sessionID: String) {
        pageSessionRouter.detach(transportID: sessionID)
        for (itemID, authority) in tabAuthorities {
            guard authority.sessionID == sessionID else { continue }
            // The page owns the tab, not the shell command: an owned tab becomes available to the
            // next session rather than closed or forgotten. A kept or claimed tab keeps its state;
            // only the dead session id is dropped, so `get_cooperation` cannot name a gone agent.
            switch authority.state {
            case .agentOwned:
                setAuthority(.unclaimed, note: authority.handbackNote, for: itemID)
            case .claimedByPerson:
                setAuthority(.claimedByPerson(sessionID: nil), note: authority.handbackNote, for: itemID)
            case .kept:
                setAuthority(.kept(sessionID: nil), note: authority.handbackNote, for: itemID)
            case .personal, .unclaimed, .lent:
                continue
            }
        }
    }

    /// Closes the tabs a page session opened — through the same path a person's close takes, so they
    /// are archived rather than destroyed — **without changing what the person is looking at**.
    ///
    /// This is the **explicit** close, reached when a person ends an agent session (the panel's
    /// "Disconnect all" and the per-agent disconnect), not the transport-drop path: a client that goes
    /// away calls ``agentDetachSession(sessionID:)`` and leaves the tabs alone (H5). The rules here
    /// are `agentCloseTab`'s, applied per tab: the last-pane rule binds only the space on screen, and
    /// the pane the person is actually looking at is never closed at all. The second rule is stronger
    /// than the last-pane rule and exists because closing the tab in the active pane would move the
    /// person's view as a side effect of ending a session. A skipped tab keeps its attribution, so
    /// nothing is lost — reclaim can take it later, when it is not on screen.

    public func agentReclaimTabs(sessionID: String) {
        var itemIDs = tabAuthorities.filter {
            if case .agentOwned(let owner) = $0.value.state { return owner == sessionID }
            return false
        }.map(\.key)
        // A tab the session opened and the person lent to it is still the session's tab. A lent
        // **personal** tab is not: the person's own page is never closed by ending a session.
        itemIDs += cooperation.sharedTabs.values.filter {
            $0.sessionID == sessionID && isInAgentSpace($0.itemID)
        }.map(\.itemID)
        var reclaimed = 0
        var leftOnScreen = 0
        var leftLastTab = 0
        var leftWithPerson = 0
        for itemID in itemIDs {
            tabsByItem[itemID]?.endProgrammaticInput()
            let authority = tabAuthority(for: itemID)
            if authority.isPersonHeld || authority.survivesSessionEnd {
                clearAuthority(for: itemID)
                leftWithPerson += 1
                continue
            }
            guard let space = workspace.spaceContaining(item: itemID),
                  let pane = space.content.first(where: { $0.itemID == itemID })
            else {
                // The item no longer names anything: it was closed by some path, and that path
                // already cleared the attribution. Dropping the stale entry is all that is left.
                clearAuthority(for: itemID)
                continue
            }

            // Only the space the window is showing is subject to display rules; the agent's space is
            // normally shown by nothing, and the model allows it zero panes.
            let enforcement = space.id == activeSpace?.id
            // The person is looking at this tab. Reclaim must not change the view, so neither the
            // pane nor the attribution is touched.
            if enforcement, space.activePaneID == pane.id {
                leftOnScreen += 1
                continue
            }
            guard !enforcement || workspace.canClosePane(pane.id) else {
                leftLastTab += 1
                continue
            }

            // Cleared before the close, matching the previous behaviour: the skip checks above are
            // the only reasons a reclaim declines, so by here the close is going to happen (and
            // `closePane` clears the same entry again for the tab it actually closes).
            clearAuthority(for: itemID)
            let existed = workspace.item(itemID) != nil
            closePane(paneID: pane.id, enforcingLastPaneRule: enforcement, origin: .agent)
            if existed, workspace.item(itemID) == nil { reclaimed += 1 }
        }
        // The person asked for this end, so say what it did **and** what it deliberately did not do.
        // Silently leaving tabs behind is how "Disconnect" comes to look like it lost the work.
        let summary = Self.reclaimSummary(
            reclaimed: reclaimed, onScreen: leftOnScreen, lastTab: leftLastTab, withPerson: leftWithPerson
        )
        if let summary { note(summary) }
    }

    /// The one sentence the person reads after a reclaim: what closed, and why the rest stayed.
    private static func reclaimSummary(
        reclaimed: Int, onScreen: Int, lastTab: Int, withPerson: Int
    ) -> String? {
        var parts: [String] = []
        if reclaimed == 1 { parts.append("Closed 1 agent tab") }
        if reclaimed > 1 { parts.append("Closed \(reclaimed) agent tabs") }
        var reasons: [String] = []
        if onScreen == 1 { reasons.append("one is the tab you are looking at") }
        if onScreen > 1 { reasons.append("\(onScreen) are tabs you are looking at") }
        if lastTab == 1 { reasons.append("one is its window's last tab") }
        if lastTab > 1 { reasons.append("\(lastTab) are their window's last tab") }
        if withPerson == 1 { reasons.append("one is yours now") }
        if withPerson > 1 { reasons.append("\(withPerson) are yours now") }
        guard !parts.isEmpty || !reasons.isEmpty else { return nil }
        let closed = parts.isEmpty ? "No agent tabs closed" : parts[0]
        guard !reasons.isEmpty else { return closed + "." }
        let joined = reasons.count == 1
            ? reasons[0]
            : reasons.dropLast().joined(separator: ", ") + " and " + reasons[reasons.count - 1]
        return "\(closed); left open because \(joined)."
    }

    public func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws {
        try validateAgentOperation(itemID: itemID, writing: true)
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
        try requireAgentItem(itemID)
        guard let space = workspace.spaceContaining(item: itemID),
              let tier = space.tier(of: itemID)
        else { throw AgentActionError.noSuchItem(itemID) }

        let destination: SidebarTier = pinned ? .pinned : .unpinned
        // Already in the asked-for state: a **success with no edit**, which is what makes this
        // idempotent. Reporting an error here would be wrong — the caller asked for a state that
        // already holds, and an agent cannot see the current tier to know not to ask. No event either:
        // nothing happened, and "completed" must mean it did.
        guard tier != destination else { return }
        guard move(itemID: itemID, to: destination) else { throw AgentActionError.moveFailed }
        // No cursor point: this changes the model, not a place on a page. The event is still the ordered
        // half of §8's visibility, and pin/move have no other event to duplicate.
        reportAgentAction(tool: "pin_tab", itemID: itemID, summary: pinned ? "pinned the tab" : "unpinned the tab")
    }

    public func agentMoveTab(itemID: SidebarItemID, to tier: SidebarTier) throws {
        try validateAgentOperation(itemID: itemID, writing: true)
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
        try requireAgentItem(itemID)
        guard workspace.spaceContaining(item: itemID)?.tier(of: itemID) != tier else { return }
        guard move(itemID: itemID, to: tier) else { throw AgentActionError.moveFailed }
        // The summary deliberately does not name the tier: the model's spelling (`topApp`) is not the
        // tool's (`favourites`), and the controller does not know which word the caller used.
        reportAgentAction(tool: "move_tab", itemID: itemID, summary: "moved the tab")
    }

    // MARK: Navigation and view (agent verbs)

    public func agentReload(itemID: SidebarItemID, ignoringCache: Bool) throws -> AgentNavigationCommand {
        let tab = try requireAgentTab(itemID)
        tab.reload(ignoringCache: ignoringCache)
        return navigationCommand(itemID, tab, action: ignoringCache ? .forceReload : .reload)
    }

    public func agentStopLoading(itemID: SidebarItemID) throws -> AgentNavigationCommand {
        let tab = try requireAgentTab(itemID)
        tab.stopLoading()
        return navigationCommand(itemID, tab, action: .stop)
    }

    public func agentGoBack(itemID: SidebarItemID) throws -> AgentNavigationCommand {
        let tab = try requireAgentTab(itemID)
        tab.goBack()
        return navigationCommand(itemID, tab, action: .back)
    }

    public func agentGoForward(itemID: SidebarItemID) throws -> AgentNavigationCommand {
        let tab = try requireAgentTab(itemID)
        tab.goForward()
        return navigationCommand(itemID, tab, action: .forward)
    }

    public func agentSetZoom(itemID: SidebarItemID, level: Double) throws -> AgentZoomResult {
        guard level.isFinite else { throw AgentActionError.invalidZoom(level) }
        let tab = try requireAgentTab(itemID)
        // The same bound the person's zoom commands reach. Clamped rather than refused: a caller asked
        // for a larger zoom than the product offers, and the honest answer is the closest one it does.
        let clamped = max(-2.0, min(2.0, level))
        liveState[itemID, default: LiveTabState()].zoom = clamped
        tab.setZoom(clamped)
        return AgentZoomResult(level: clamped, zoomFactor: tab.zoomFactor)
    }

    public func agentSetPaneWidth(
        itemID: SidebarItemID,
        width: PaneWidthMode,
        customWidth: Double?
    ) throws -> AgentPaneWidthResult {
        try validateAgentOperation(itemID: itemID, writing: true)
        // Pane geometry is the person's arrangement: sharing a page does not delegate it, which is the
        // same rule `agentCloseTab` applies to tab organization.
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
        try requireAgentItem(itemID)
        guard let space = workspace.spaceContaining(item: itemID),
              let pane = space.content.first(where: { $0.itemID == itemID })
        else { throw AgentActionError.notOpenInPane(itemID) }
        // Both argument gates above `call` refused a `width_px` outside the advertised 320…2400,
        // so the value is storable exactly as received — and the result reports what was stored.
        setPaneWidth(width, customWidth: customWidth, for: pane.id)
        return AgentPaneWidthResult(itemID: itemID, paneID: pane.id, widthMode: width, customWidth: customWidth)
    }

    public func agentRestoreLastClosed() throws -> AgentRestoredTab {
        try validateAgentOperation(writing: true)
        guard let agentSpace = agentSpaceID, workspace.space(agentSpace) != nil else {
            throw AgentActionError.noAgentSpace
        }
        guard let last = agentClosedTabs[agentClosedTabsKey]?.last else {
            throw AgentActionError.nothingToRestore
        }
        guard let restored = restoreClosedAgentTab(last.id, sessionID: agentClosedTabsKey) else {
            throw AgentActionError.restoreFailed
        }
        return restored
    }

    /// The tabs a session closed, newest first, for the person-facing Agent section.
    ///
    /// These are the session's in-memory undo rows, separate from `workspace.archive`: a non-private
    /// close may also write the tab to the persisted archive, and this list keeps the restore shortcut
    /// in one place. The section offers both actions explicitly — restore now, or keep it archived.
    public func closedAgentTabs(for sessionID: String) -> [SidebarItem] {
        (agentClosedTabs[sessionID] ?? []).reversed()
    }

    /// Sessions that still own at least one closed-tab row, connected or not.
    ///
    /// The rows are in memory, so a disconnected session can leave them behind. Keeping the list
    /// addressable is what lets the person restore or archive them without the agent being online.
    public var closedAgentTabSessionIDs: [String] {
        agentClosedTabs.filter { !$0.value.isEmpty }.keys.sorted()
    }

    /// The label for a session's closed-tab group, including one that has disconnected.
    public func agentSessionName(for sessionID: String) -> String {
        agentActivity.sessions.first { $0.id == sessionID }?.name
            ?? agentActivity.knownSessionNames[sessionID]
            ?? "Disconnected agent"
    }

    /// Restores one tab a session closed, without consuming a different entry.
    ///
    /// The agent tool path restores the *last* closed tab; the person's section can point at any row,
    /// so the stack is searched by identity rather than popped. Returns whether the tab came back.
    @discardableResult
    public func restoreAgentClosedTab(_ itemID: SidebarItemID, sessionID: String) -> Bool {
        restoreClosedAgentTab(itemID, sessionID: sessionID) != nil
    }

    /// Keeps one agent-closed tab in the persisted archive and clears its in-memory row.
    ///
    /// The close path already archives a non-private close, so this action is often a *confirmation*
    /// rather than a move: it keeps exactly one entry, clears the stale browser handle the close path
    /// left behind, and removes the tab from this session's in-memory undo list. A private close has no
    /// archive entry, and this is the explicit act that writes one.
    public func archiveAgentClosedTab(_ itemID: SidebarItemID, sessionID: String) {
        guard let index = agentClosedTabs[sessionID]?.lastIndex(where: { $0.id == itemID }) else {
            note("That closed tab is no longer available")
            return
        }
        var item = agentClosedTabs[sessionID]!.remove(at: index)
        if case .tab(var content) = item.content {
            content.engineTabID = nil
            item.content = .tab(content)
        }
        // The close path may already have written this entry to the archive. Keep one entry and
        // clear the stale browser handle rather than appending a duplicate.
        if let archived = workspace.archive.firstIndex(where: { $0.id == itemID }) {
            workspace.archive[archived].item = item
            note("Already archived — kept one entry")
        } else {
            workspace.archive.append(ArchivedItem(item: item))
            note("Archived “\(displayTitle(for: item))”")
        }
        persist()
    }

    private func restoreClosedAgentTab(_ itemID: SidebarItemID, sessionID: String) -> AgentRestoredTab? {
        // The restoring session's own space — a tab closed by one session must not resurrect in
        // another's.
        guard let agentSpace = agentSpaceID(forSession: sessionID.isEmpty ? nil : sessionID),
              workspace.space(agentSpace) != nil else { return nil }
        guard let index = agentClosedTabs[sessionID]?.lastIndex(where: { $0.id == itemID }) else {
            return nil
        }
        var restored = agentClosedTabs[sessionID]!.remove(at: index)
        // A restored tab has no live browser any more; drop the stale engine handle so nothing tries
        // to address a browser that was torn down with the pane.
        if case .tab(var content) = restored.content {
            content.engineTabID = nil
            restored.content = .tab(content)
        }
        let placed = workspace.updateSpace(agentSpace) { space in
            space.append(restored, to: .unpinned)
            space.addPane(showing: restored.id)
        }
        guard placed else {
            agentClosedTabs[sessionID, default: []].insert(restored, at: index)
            return nil
        }
        // A restore means the tab is open again, so it must not also sit in the archive. The close
        // path may have written it there (a non-private close does), and leaving both would make the
        // same page look open and archived at once.
        workspace.archive.removeAll { $0.id == itemID }
        persist()
        // The caller may act on it immediately; give it a browser in the offscreen host exactly as
        // `open_tab` does, so restore does not hand back an id that cannot be read or driven yet.
        ensureTab(for: restored.id)
        if !sessionID.isEmpty { agentAttributeTab(restored.id, toSession: sessionID) }
        return AgentRestoredTab(itemID: restored.id)
    }

    /// The two-step a navigation verb needs: the tab must be the agent's, be a page, and have a live
    /// browser. It creates one when it is missing — a restored or re-opened tab has no browser yet,
    /// and refusing for that reason would make the act loop depend on a person having looked at it.
    @discardableResult
    private func requireAgentTab(_ itemID: SidebarItemID) throws -> any EngineTab {
        try validateAgentOperation(itemID: itemID, writing: true)
        try requireAgentItem(itemID)
        guard case .tab? = workspace.item(itemID)?.content else {
            throw AgentActionError.notAPage(itemID)
        }
        guard let tab = ensureTab(for: itemID) else { throw AgentActionError.openFailed }
        return tab
    }

    private func navigationCommand(_ itemID: SidebarItemID, _ tab: any EngineTab,
                                   action: AgentNavigationCommand.Action) -> AgentNavigationCommand {
        let observed = tab.state
        return AgentNavigationCommand(
            itemID: itemID,
            action: action,
            isLoading: observed.isLoading,
            canGoBack: observed.canGoBack,
            canGoForward: observed.canGoForward
        )
    }

    /// Whether an item lives in the agent's **own profile** — `act:tabs(own)`'s `(own)`, as a
    /// predicate.
    ///
    /// Multiple spaces may live in the agent profile (per-session spaces now; see
    /// ``agentSpaceID(forSession:)``), so this is a profile check rather than "the" agent space:
    /// any space bound to the agent profile is the agent's, and a personal-profile space is never
    /// the agent's however it got named.
    ///
    /// Every acting verb but `open_tab` used to check only that the item *existed*, so a session
    /// holding the default acting grant could navigate, archive, pin or move a tab in the user's
    /// logged-in profile. That is `SECURITY-REVIEW.md` SR-2, and this is its enforcement: the policy
    /// layer (`PolicyEngine` rule 3, via `targetProfileID`) is the boundary, and this is the check
    /// that the operation itself is scoped — belt and braces, because the two fail differently.
    ///
    /// Existence is deliberately *not* folded in here: an unknown id and someone else's tab are
    /// different answers, and a caller has to be able to tell "not there" from "not yours". Callers
    /// check existence with their own vocabulary first, then this.
    private func isInAgentSpace(_ itemID: SidebarItemID) -> Bool {
        guard let agentProfileID = workspace.agentProfileID else { return false }
        return workspace.spaceContaining(item: itemID)?.profileID == agentProfileID
    }

    /// The two-step every acting verb performs: the item must exist, and it must be the agent's.
    private func requireAgentItem(_ itemID: SidebarItemID) throws {
        guard workspace.item(itemID) != nil else { throw AgentActionError.noSuchItem(itemID) }
        guard isAgentAccessible(itemID) else { throw AgentActionError.foreignItem(itemID) }
    }
}

// MARK: - AgentTabObservationProviding

/// The live half of `get_tab`: what only the engine knows, for a tab that has a browser.
///
/// `nil` when there is no browser — the snapshot then reports the model alone rather than defaulting
/// loading/history/zoom to values nobody measured.
extension BrowserController: AgentTabObservationProviding {
    public func agentTabObservation(_ itemID: SidebarItemID) -> AgentTabObservation? {
        guard let tab = tabsByItem[itemID] else { return nil }
        let observed = tab.state
        return AgentTabObservation(
            isLoading: observed.isLoading,
            canGoBack: observed.canGoBack,
            canGoForward: observed.canGoForward,
            progress: observed.progress,
            zoomFactor: tab.zoomFactor,
            isMuted: tab.isMuted,
            failure: live(itemID).failure,
            lastPageReadTimedOutAt: live(itemID).lastPageReadTimedOutAt
        )
    }
}

// MARK: - AgentNavigationObserving

/// The agent's **blocking wait** — how a stdio client, which has no event stream, still gets the act
/// loop (`navigate` then *wait*, rather than poll).
///
/// It waits on a **poll of the live state, not a parked continuation**, and that is a deliberate
/// engineering choice rather than a shortcut. The edge-triggered version has a register-versus-settle
/// race: a load can settle between the "is it loading?" check and the moment a waiter parks, which
/// turns a *fast* load into a spurious timeout — the worst kind of failure, because it looks like a
/// slow one. Closing that race costs a registry that can leak a parked continuation. What this pays
/// instead is one main-actor read every 25 ms **while a tool call is already blocking**, which costs
/// nothing that matters and cannot leak anything.
extension BrowserController: AgentNavigationObserving {

    public func agentWaitForNavigation(
        itemID: SidebarItemID,
        timeout: Duration
    ) async throws -> NavigationObservation {
        guard let item = workspace.item(itemID) else { throw AgentNavigationWaitError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        // The same scope rule as the acting verbs and the page read (SR-2): a wait is a read of a tab,
        // and a session may not read a tab it may not touch.
        guard isAgentAccessible(itemID) else { throw AgentNavigationWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentNavigationWaitError.notATab(itemID) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while live(itemID).isLoading, clock.now < deadline {
            // Yields the main actor, so the engine's callbacks can run and actually settle the load.
            try Task.checkCancellation()
            try validateAgentOperation(itemID: itemID)
            try await Task.sleep(for: .milliseconds(25))
        }

        try validateAgentOperation(itemID: itemID)
        let state = live(itemID)
        return NavigationObservation(
            tabID: itemID,
            // The live address, or the stored one for a tab nothing has displayed — the stored value is
            // what a later browser would load, and reporting "no address" for a tab that has one would
            // be the kind of unhelpful truth a caller cannot act on.
            url: state.url?.absoluteString ?? item.url?.absoluteString,
            // The page's own title, falling back to the sidebar label: `displayTitle` prefers a
            // person's rename, which is app state and not what a caller waiting on a *page* wants.
            title: state.title.isEmpty ? item.title : state.title,
            isLoading: state.isLoading,
            observedAt: Date(),
            timedOut: state.isLoading
        )
    }

    /// Waits until a CSS selector matches an **addressable** element, or the budget elapses.
    ///
    /// The wait is a **poll of the page**, not a parked continuation, for the same reason
    /// ``agentWaitForNavigation(itemID:timeout:)`` polls the live state: the page does not notify us that
    /// an element appeared, so "is it there yet" is only answerable by asking, and asking is a console
    /// round trip rather than a settled flag. One probe is bounded by a short budget; the wait's own
    /// budget bounds the loop, and the loop yields the main actor between probes so the page can actually
    /// render.
    ///
    /// The budget running out is an **observation** — `timedOut` with the state at that moment — never a
    /// throw, exactly as the navigation wait treats it. The only throws are the wait not being *attemptable*:
    /// an unknown id, a foreign tab, a non-tab, a tab with no browser to ask, or a selector that is not
    /// valid CSS (which is refused at once rather than spent a budget on).
    public func agentWaitForSelector(
        itemID: SidebarItemID,
        selector: String,
        timeout: Duration
    ) async throws -> SelectorObservation {
        try await agentWaitForSelector(itemID: itemID, frameID: nil, selector: selector, timeout: timeout)
    }

    public func agentWaitForSelector(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        timeout: Duration
    ) async throws -> SelectorObservation {
        guard let item = workspace.item(itemID) else { throw AgentWaitError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        // The same scope rule as the acting verbs and the page read (SR-2): a wait is an observation of a
        // tab, and a session may not observe a tab it may not touch.
        guard isAgentAccessible(itemID) else { throw AgentWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentWaitError.notATab(itemID) }
        // A tab with no browser is refused, not given one: the same decision the page reads make, because
        // this capability does not include making the browser fetch anything. There is genuinely nothing to
        // ask until a person or a `navigate` has displayed it.
        guard let tab = tabsByItem[itemID] else { throw AgentWaitError.noBrowser(itemID) }
        if let frameID, let frames = tab.requestFrames(),
           !frames.contains(where: { $0.id == frameID }) {
            throw AgentWaitError.noSuchFrame(frameID)
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        // One probe's own bound. Kept short because a page that is loading answers late and one with no
        // shim does not answer at all, and either way the *wait's* budget is the one that matters.
        let probeBudget: Duration = .seconds(1)

        var last: (match: EngineSelectorMatch, at: Date)?
        while true {
            let remaining = clock.now.duration(to: deadline)
            if remaining <= .zero { break }
            let budget = min(probeBudget, remaining)
            if let report = await tab.requestSelectorMatch(frameID: frameID, selector: selector, timeout: budget) {
                if report.match.invalid { throw AgentWaitError.invalidSelector(selector) }
                let at = Date()
                last = (report.match, at)
                try validateAgentOperation(itemID: itemID)
                if report.match.found {
                    return Self.selectorObservation(itemID: itemID, selector: selector, match: report.match,
                                                    pageAnswered: true, at: at, timedOut: false)
                }
            }
            if clock.now >= deadline { break }
            // Yields the main actor, so the page can render the thing being waited for.
            try Task.checkCancellation()
            try validateAgentOperation(itemID: itemID)
            try await Task.sleep(for: .milliseconds(25))
        }

        // One final probe, so the evidence describes the state at the deadline rather than the last state
        // seen before it. Bounded by a fraction of a second, because the caller's budget has already run.
        let finalReport = await tab.requestSelectorMatch(frameID: frameID, selector: selector, timeout: .milliseconds(250))
        try Task.checkCancellation()
        try validateAgentOperation(itemID: itemID)
        if let report = finalReport {
            if report.match.invalid { throw AgentWaitError.invalidSelector(selector) }
            last = (report.match, Date())
        }
        return Self.selectorObservation(
            itemID: itemID,
            selector: selector,
            match: last?.match,
            pageAnswered: last != nil,
            at: last?.at ?? Date(),
            timedOut: true
        )
    }

    /// Builds the evidence from a probe's answer, or from the absence of one (`match == nil`).
    private static func selectorObservation(
        itemID: SidebarItemID,
        selector: String,
        match: EngineSelectorMatch?,
        pageAnswered: Bool,
        at: Date,
        timedOut: Bool
    ) -> SelectorObservation {
        SelectorObservation(
            tabID: itemID,
            selector: selector,
            pageAnswered: pageAnswered,
            // With no answer, these stay false and mean "not measured"; `pageAnswered` is what says so.
            matched: match?.matched ?? false,
            found: match?.found ?? false,
            handle: match?.handle,
            role: match?.role,
            box: match?.box,
            observedAt: at,
            timedOut: timedOut
        )
    }

    /// Waits until the tab's load state is `state`, or the budget elapses.
    ///
    /// The **current-state** question, and the honest distinction from
    /// ``agentWaitForNavigation(itemID:timeout:)``: that one is the act-loop primitive — asked after a
    /// navigation has been caused, it reports where the tab ended up (URL and title) — while this one waits
    /// for the tab to *be* in a state and reports the state it observed. They share the poll of
    /// `live(itemID)` and differ only in the predicate, which is what makes one vocabulary enough for both.
    ///
    /// A budget running out is an observation (`timedOut` with the observed state), never a throw.
    public func agentWaitForLoadState(
        itemID: SidebarItemID,
        state: AgentLoadState,
        timeout: Duration
    ) async throws -> LoadStateObservation {
        guard let item = workspace.item(itemID) else { throw AgentWaitError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentWaitError.notATab(itemID) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while Self.loadState(of: live(itemID)) != state, clock.now < deadline {
            try Task.checkCancellation()
            try validateAgentOperation(itemID: itemID)
            try await Task.sleep(for: .milliseconds(25))
        }

        try validateAgentOperation(itemID: itemID)
        let observed = live(itemID)
        let observedState = Self.loadState(of: observed)
        return LoadStateObservation(
            tabID: itemID,
            requestedState: state,
            observedState: observedState,
            url: observed.url?.absoluteString ?? item.url?.absoluteString,
            title: observed.title.isEmpty ? item.title : observed.title,
            observedAt: Date(),
            timedOut: observedState != state
        )
    }

    /// Waits until the document's **mutation counter holds still** for `quiet`, or the budget elapses.
    ///
    /// The postback wait (`FIELD-NOTES-12.md` §5): `settled` is transport, and a server round-trip
    /// that swaps rows can leave the tab `settled` while its body still holds only the footer row.
    /// This wait polls the **document's own mutation generation** — the counter the page's
    /// `MutationObserver` bumps per child-list/text batch (`read_table` exposes it as
    /// `mutation_gen`) — and resolves when no mutation arrives for the quiet window. Probing
    /// through `requestPageText` with a one-byte budget is deliberate: it is the only engine read
    /// that reports the counter, and the text it carries back is discarded.
    ///
    /// A document replacement (a navigation) resets the clock: the new document is still moving
    /// by definition. A probe the page never answers means the page is not quiet — a silent page
    /// must not be reported as one — so the wait runs to its budget instead of returning early.
    public func agentWaitForContentQuiet(
        itemID: SidebarItemID,
        quiet: Duration,
        timeout: Duration
    ) async throws -> ContentQuietObservation {
        guard let item = workspace.item(itemID) else { throw AgentWaitError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentWaitError.notATab(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentWaitError.noBrowser(itemID) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let probeBudget: Duration = .seconds(1)
        var lastGen: Int?
        var lastChange = clock.now
        var lastIdentity = tab.pageContextIdentity
        var answered = false
        while true {
            // One probe per pass; the probe's own budget bounds a page that never answers.
            // This is the text read's own call with a one-byte budget: the only engine read
            // that reports the document's mutation counter, and the text it carries back is
            // discarded.
            if let probe = await tab.requestPageText(
                frameID: nil, offset: 0, expectedMutationGen: nil, maxBytes: 1,
                includeOptionLists: false, timeout: min(probeBudget, clock.now.duration(to: deadline))
            ) {
                answered = true
                let identity = tab.pageContextIdentity
                if identity != lastIdentity {
                    // A navigation replaced the document: nothing about the old quiet holds.
                    lastIdentity = identity
                    lastGen = probe.mutationGen
                    lastChange = clock.now
                } else if probe.mutationGen != lastGen {
                    lastGen = probe.mutationGen
                    lastChange = clock.now
                }
                if clock.now.duration(to: lastChange.advanced(by: quiet)) <= .zero {
                    let observed = live(itemID)
                    return ContentQuietObservation(
                        tabID: itemID,
                        quiet: true,
                        timedOut: false,
                        pageAnswered: true,
                        mutationGen: probe.mutationGen,
                        url: observed.url?.absoluteString ?? item.url?.absoluteString,
                        title: observed.title.isEmpty ? item.title : observed.title,
                        observedAt: Date()
                    )
                }
            }
            if clock.now >= deadline { break }
            try Task.checkCancellation()
            try validateAgentOperation(itemID: itemID)
            try await Task.sleep(for: .milliseconds(50))
        }
        let observed = live(itemID)
        return ContentQuietObservation(
            tabID: itemID,
            quiet: false,
            timedOut: true,
            pageAnswered: answered,
            mutationGen: lastGen ?? 0,
            url: observed.url?.absoluteString ?? item.url?.absoluteString,
            title: observed.title.isEmpty ? item.title : observed.title,
            observedAt: Date()
        )
    }

    /// Waits until the table `selector` holds at least `minRows` **data** rows, or the budget elapses.
    ///
    /// The targeted postback wait: polling `agentPageTable` with a one-row budget costs the page
    /// one bounded table walk per pass and reports the table's **total** data-row count
    /// (`rowCount`), so a `tfoot` row can never satisfy `minRows` — the exact misread
    /// `FIELD-NOTES-12.md` §5 warns about. A probe that times out stalls the request, not the
    /// wait: the observation carries the last count, and `timedOut` says the budget, not the
    /// page, stopped the wait.
    public func agentWaitForRows(
        itemID: SidebarItemID,
        selector: String,
        minRows: Int,
        timeout: Duration
    ) async throws -> RowsObservation {
        guard let item = workspace.item(itemID) else { throw AgentWaitError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentWaitError.notATab(itemID) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        let probeBudget: Duration = .seconds(1)
        var lastCount = 0
        var answered = false
        while true {
            let remaining = clock.now.duration(to: deadline)
            if remaining <= .zero { break }
            do {
                let table = try await agentPageTable(
                    itemID: itemID,
                    query: EngineTableQuery(
                        frameID: nil, selector: selector, rowSelector: nil,
                        offset: 0, limit: 1, includeRowHandles: false
                    ),
                    timeout: min(probeBudget, remaining)
                )
                answered = true
                lastCount = table.rowCount
                if table.rowCount >= minRows {
                    return RowsObservation(
                        tabID: itemID, selector: selector, rowCount: table.rowCount,
                        minRows: minRows, pageAnswered: true, observedAt: Date(), timedOut: false
                    )
                }
            } catch let error as AgentPageReadError {
                // An unanswered probe stalls this pass, not the wait. A refusal the caller must
                // fix (invalid selector, no such table, no browser) can never be waited away,
                // and authority loss must surface — so both rethrow, like the selector wait.
                if error != .timedOut(itemID) { throw error }
            }
            if clock.now >= deadline { break }
            try Task.checkCancellation()
            try validateAgentOperation(itemID: itemID)
            try await Task.sleep(for: .milliseconds(50))
        }
        return RowsObservation(
            tabID: itemID, selector: selector, rowCount: lastCount,
            minRows: minRows, pageAnswered: answered, observedAt: Date(), timedOut: true
        )
    }

    /// The engine's single loading bit, named in the wait's vocabulary. The only mapping there is, and it
    /// is deliberately total: nothing about a tab's load is observable beyond whether it is loading.
    private static func loadState(of state: LiveTabState) -> AgentLoadState {
        state.isLoading ? .loading : .settled
    }
}

// MARK: - AgentPageReading

/// The agent's page read is the controller's own engine tab.
///
/// Declared in this file for the same reason the action conformance is: it reaches `private` state
/// (`tabsByItem`) and the private helpers around it, and widening an access level for the agent's
/// convenience is the wrong direction of fit.
extension BrowserController: AgentPageReading {

    /// Reads a tab's rendered text.
    ///
    /// **Deliberately does not create a browser.** The acting verbs may, and do — `navigate` on a tab
    /// nothing has displayed gives it one, because driving a tab you did not intend to exist is not a
    /// thing anyone asks for. A *read* is different, and the difference is the capability it is
    /// granted under: this verb's authority is `read:page`, so it must not be able to make the browser
    /// fetch anything. Creating a browser for an unloaded tab would issue a network request — to a
    /// server the person may not expect to hear from — as a side effect of something a user approved
    /// as "may read a page". So a tab with no browser is refused with a message that names the fix,
    /// and the caller can `navigate` it (which is `act:tabs`) if that is what it means to do.
    public func agentPageText(
        itemID: SidebarItemID,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await agentPageText(
            itemID: itemID, frameID: nil, offset: 0, expectedMutationGen: nil,
            maxBytes: maxBytes, timeout: timeout
        )
    }

    /// The cursor form is the only implementation; the two shorter forms above are thin wrappers.
    ///
    /// `offset` is a **byte** offset into the page's UTF-8 text and `expectedMutationGen` is the
    /// `mutation_gen` the previous page carried. The engine is what applies the slice and computes
    /// `nextOffset`; this seam's job is scope, the frame, and the document-version race check. A
    /// stale token is **not** an error here — it comes back as `staleMutationGen` on the value, so a
    /// caller can see the current generation and retry instead of mistaking it for an empty page.
    public func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await agentPageText(
            itemID: itemID,
            frameID: frameID,
            offset: offset,
            expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes,
            includeOptionLists: false,
            timeout: timeout
        )
    }

    public func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async throws -> AgentPageText {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        // Same scope rule as the acting verbs: `read:page` is bound to a profile, so the user's tab
        // is off limits to a read exactly as it is to a navigate. Checked before the item's *kind*,
        // because "not yours" is the more useful answer for a foreign item whatever it is.
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        // An easel, a note or a document has no page and never will. Distinguished from "no browser"
        // because it is a different fact with a different response: stop asking, versus give it one.
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let identity = tab.pageContextIdentity
        var page: EnginePageText
        guard let first = await tab.requestPageText(
            frameID: frameID,
            offset: offset,
            expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes,
            includeOptionLists: includeOptionLists,
            timeout: timeout
        ) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }
        page = first
        // Leased (WS-U3) only for the two moves where the data is still rescueable: authority
        // generation moves flag `staleAuthority`, and a **document replacement** flags
        // `documentChanged`. A same-document URL move (pushState: the document is the same but
        // the address changed) stays a refusal — the text would be attached to the wrong
        // address (/a's bytes under /b's URL), and no flag names that cleanly.
        var documentChanged = false
        do {
            let now = tab.pageContextIdentity
            if now != identity {
                if now.documentVersion == identity.documentVersion { throw CooperationError.staleAuthority }
                documentChanged = true
            }
        }

        // A first top-document read is where a navigation lands, so it is where a challenge is
        // classified. A non-interactive one (a JavaScript check) is given one bounded wait: the
        // browser may clear it itself, and returning the interstitial as content is what makes an
        // agent reason about it and burn turns. An interactive challenge is never touched.
        var challenge: PageChallenge?
        if frameID == nil, offset == 0, page.staleMutationGen == nil {
            challenge = PageChallengeDetector.detect(
                    title: live(itemID).title, text: page.text, totalBytes: page.totalBytes
                )
            if challenge?.kind == .nonInteractive {
                let started = DispatchTime.now().uptimeNanoseconds
                try await Task.sleep(for: .milliseconds(750))
                try Task.checkCancellation()
                do {
                    let now = tab.pageContextIdentity
                    if now != identity {
                        if now.documentVersion == identity.documentVersion { throw CooperationError.staleAuthority }
                        documentChanged = true
                    }
                }
                if let second = await tab.requestPageText(
                    frameID: frameID,
                    offset: offset,
                    expectedMutationGen: expectedMutationGen,
                    maxBytes: maxBytes,
                    includeOptionLists: includeOptionLists,
                    timeout: timeout
                ) {
                    page = second
                    do {
                        let now = tab.pageContextIdentity
                        if now != identity {
                            if now.documentVersion == identity.documentVersion { throw CooperationError.staleAuthority }
                            documentChanged = true
                        }
                    }
                    challenge = PageChallengeDetector.detect(
                        title: live(itemID).title, text: second.text, totalBytes: second.totalBytes
                    )
                }
                if let remaining = challenge {
                    let waited = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                    challenge = remaining.waited(waited)
                }
            }
        }

        let flags = didObserveAgentPageLeased(itemID, started: lease, documentChanged: documentChanged)
        return AgentPageText(
            text: page.text,
            isTruncated: page.isTruncated,
            // The *engine's* title, not `displayTitle` — that one prefers a person's rename, which is
            // app state. A caller reading a page wants what the page calls itself.
            title: live(itemID).title,
            url: item.url?.absoluteString ?? live(itemID).url?.absoluteString,
            offset: page.offset,
            nextOffset: page.nextOffset,
            totalBytes: page.totalBytes,
            mutationGen: page.mutationGen,
            staleMutationGen: page.staleMutationGen,
            challenge: challenge,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// Reads a tab's structure.
    ///
    /// The same scope rule, the same kind check and the same "a read will not create a browser" decision
    /// as ``agentPageText(itemID:maxBytes:timeout:)`` one method up — every one of them is about *which*
    /// tab may be read and what a read is allowed to make happen, and none depends on whether the answer
    /// is prose or structure. Only the bound differs: `maxNodes` caps the number of structural nodes the
    /// page walks, because the answer is JSON and a byte cap would corrupt it.
    ///
    /// The title and address come from the **page's own report**, not from the model. A distilled read is
    /// the page's account of itself at the moment it was asked, so `location.href` is more current than
    /// the stored `item.url`, and using the model's copy would let a stale address sit beside a title the
    /// page wrote just now.
    public func agentDistilledPage(
        itemID: SidebarItemID,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage {
        try await agentDistilledPage(itemID: itemID, frameID: nil, maxNodes: maxNodes, timeout: timeout)
    }

    public func agentDistilledPage(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let identity = tab.pageContextIdentity
        guard let dom = await tab.requestDistilledDOM(frameID: frameID, maxNodes: maxNodes, timeout: timeout) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }

        do {
            let now = tab.pageContextIdentity
            if now != identity {
                if now.documentVersion == identity.documentVersion { throw CooperationError.staleAuthority }
            }
        }
        let flags = didObserveAgentPageLeased(
            itemID, started: lease, documentChanged: tab.pageContextIdentity.documentVersion != identity.documentVersion
        )
        return AgentDistilledPage(
            title: dom.title,
            lang: dom.lang,
            url: dom.url,
            headings: dom.headings,
            links: dom.links,
            nodeCount: dom.nodeCount,
            isTruncated: dom.isTruncated,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// Reads the elements of a tab's page an agent can act on.
    ///
    /// The same scope rule, the same kind check and the same "a read will not create a browser" decision
    /// as ``agentDistilledPage(itemID:maxNodes:timeout:)`` one method up — every one of them is about
    /// *which* tab may be read and what a read is allowed to make happen, and none depends on whether the
    /// answer is prose, structure or a list of things to act on. Only the bound differs: `maxHandles` caps
    /// the number of elements the page walks, because the answer is JSON and a byte cap would corrupt it.
    ///
    /// Nothing here re-derives a handle's position: the handles are the page's own, and a handle that no
    /// longer addresses an element is simply absent from what comes back — the absence *is* the staleness
    /// signal, which is why this read keeps no registry of its own.
    public func agentPageElements(
        itemID: SidebarItemID,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        try await agentPageElements(itemID: itemID, frameID: nil, maxHandles: maxHandles, timeout: timeout)
    }

    public func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        try await agentPageElements(
            itemID: itemID, frameID: frameID, scopeSelector: nil, maxHandles: maxHandles, timeout: timeout
        )
    }

    public func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        scopeSelector: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let identity = tab.pageContextIdentity
        let scope: EngineElementScope = scopeSelector.map { .matching($0) } ?? .interactive
        guard let read = await tab.requestElementHandles(
            EngineElementQuery(frameID: frameID, scope: scope, maxHandles: maxHandles),
            timeout: timeout
        ) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }
        let handles: EngineElementHandles
        switch read {
        case .handles(let value):
            handles = value
        case .unsupported:
            throw scopeSelector == nil
                ? AgentPageReadError.unsupported
                : AgentPageReadError.scopedReadUnsupported
        }
        if let scopeSelector, handles.invalidSelector {
            throw AgentPageReadError.invalidSelector(scopeSelector)
        }

        // Leased (WS-U3) only for a document replacement: a navigation during the read flags
        // `documentChanged` instead of discarding the handles the caller already waited for.
        // A same-document URL move stays a refusal (the text read's rule).
        var documentChanged = false
        do {
            let now = tab.pageContextIdentity
            if now != identity {
                if now.documentVersion == identity.documentVersion { throw CooperationError.staleAuthority }
                documentChanged = true
            }
        }
        // Remember which document each handle came from, so `click`/`type_text` can re-enter it. A
        // top-frame handle has no entry and resolves to the main frame, exactly as before.
        for element in handles.elements {
            if let frame = element.frameID {
                handleFrames[element.handle] = frame
            } else {
                handleFrames.removeValue(forKey: element.handle)
            }
        }
        // An empty interactive read cannot tell "nothing to act on" from "nothing loaded yet". A
        // challenge is the one case where the page's own text can say which; the read is best-effort
        // and never turns a successful element read into a failed one (`FIELD-NOTES-16.md` §9).
        var challenge: PageChallenge?
        if handles.elements.isEmpty, frameID == nil, scopeSelector == nil,
           let text = await tab.requestPageText(
               frameID: nil, offset: 0, expectedMutationGen: nil, maxBytes: 4_096,
               includeOptionLists: false, timeout: timeout
           ) {
            do {
                let now = tab.pageContextIdentity
                if now != identity {
                    if now.documentVersion == identity.documentVersion { throw CooperationError.staleAuthority }
                    documentChanged = true
                }
            }
            challenge = PageChallengeDetector.detect(
                title: live(itemID).title, text: text.text, totalBytes: text.totalBytes
            )
        }
        // `mutationGen` passes through untouched: the page reported it, this seam's job is scope and
        // authority, and the change diff above compares what the page said, not a value we derived.
        // The viewport passes through for the same reason: it is the rect the page's own flags were
        // judged against, already converted to content-view points with the boxes beside it.
        let flags = didObserveAgentPageLeased(itemID, started: lease, documentChanged: documentChanged)
        return AgentPageElements(
            elements: handles.elements,
            isTruncated: handles.isTruncated,
            mutationGen: handles.mutationGen,
            viewport: handles.viewport,
            challenge: challenge,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// Reads a tab's bounded console buffer.
    ///
    /// The same scope rule as every other page read (`read:page`, the session's own or a shared tab,
    /// a real page with a live browser). There is no page script here: the engine already heard every
    /// message and kept a bounded ring, and this only fetches it — so a console read cannot perturb
    /// the page it describes.
    public func agentConsoleLog(
        itemID: SidebarItemID,
        limit: Int,
        level: EngineConsoleLevel?,
        timeout: Duration
    ) async throws -> EngineConsoleLog {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        let identity = tab.pageContextIdentity
        guard let log = tab.consoleLog(limit: limit, level: level) else {
            throw AgentPageReadError.unsupported
        }
        try Task.checkCancellation()
        guard tab.pageContextIdentity == identity else { throw CooperationError.staleAuthority }
        try didObserveAgentPage(itemID)
        return log
    }

    /// Reads one table's data rows from a tab's page.
    ///
    /// The same scope rule, kind check, frame check and "a read will not create a browser" decision as
    /// the reads above — none of them depends on whether the answer is prose, structure, a list of
    /// elements or a table's rows — plus the two refusals only a table read can produce: the selector
    /// matched no table, and the selector matched something that is not a table. Both are thrown rather
    /// than reported as an empty table, because an empty table reads as "this table has no rows", which
    /// sends a caller looking in the wrong place.
    ///
    /// The paging cursor is the engine's, passed through untouched. `nextOffset` is where the *page's
    /// script* stopped, and this seam has no business recomputing it: the script stops early when its
    /// byte budget runs out, so `offset + limit` would skip rows exactly when the answer was large.
    ///
    /// Row handles are registered in `handleFrames` exactly as element handles are, so a `click` on a
    /// handle from a sub-frame re-enters that frame instead of the top document.
    public func agentPageTable(
        itemID: SidebarItemID,
        query: EngineTableQuery,
        timeout: Duration
    ) async throws -> AgentTable {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(query.frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let documentVersion = tab.documentVersion
        guard let read = await tab.requestTable(query, timeout: timeout) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }
        let table: EngineTable
        switch read {
        case .table(let value):
            table = value
        case .unsupported:
            throw AgentPageReadError.unsupported
        }
        // The page's three refusals, in the vocabulary the caller repairs against. A selector the page
        // refused is named as whichever one the caller sent — the row filter first, because a table
        // selector that parsed is the common case and the row filter is the extra one — and an absent
        // selector is reported as absent rather than as an empty string a caller might read as "none".
        switch table.status {
        case .invalidSelector:
            throw AgentPageReadError.invalidSelector(query.rowSelector ?? query.selector ?? "")
        case .noSuchTable:
            throw AgentPageReadError.noSuchTable(query.selector ?? "")
        case .notATable:
            throw AgentPageReadError.notATable(query.selector ?? "")
        case .ok:
            break
        }

        let flags = didObserveAgentPageLeased(
            itemID, started: lease, documentChanged: tab.documentVersion != documentVersion
        )
        // Remember which document each row handle came from, so `click` can re-enter it. A top-frame
        // handle has no entry and resolves to the main frame, exactly as an element handle does.
        for row in table.rowHandles {
            if let frame = row.frameID {
                handleFrames[row.handle] = frame
            } else {
                handleFrames.removeValue(forKey: row.handle)
            }
        }
        return AgentTable(
            headers: table.headers,
            rows: table.rows,
            rowCount: table.rowCount,
            nextOffset: table.nextOffset,
            mutationGen: table.mutationGen,
            isTruncated: table.isTruncated,
            rowHandles: table.rowHandles,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// Searches one document's rendered text for a literal string.
    ///
    /// The same scope rule, kind check, frame check and "a read will not create a browser" decision as
    /// the reads above — none of them depends on whether the answer is prose, structure, a table or a
    /// list of occurrences — and the one decision this read adds is where the search runs: **in the
    /// page**. Returning a 100 KB document so this layer could grep it would defeat the verb and the
    /// byte cap, so `requestGrep` asks the page and only the bounded match list comes back.
    ///
    /// The match bound is passed through untouched: the script is what knows how much text it
    /// collected, and `total` is its count of the document's occurrences, not something this layer
    /// recomputes from the list it received.
    public func agentPageGrep(
        itemID: SidebarItemID,
        query: EngineGrepQuery,
        timeout: Duration
    ) async throws -> AgentGrep {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(query.frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let documentVersion = tab.documentVersion
        guard let read = await tab.requestGrep(query, timeout: timeout) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }
        let grep: EngineGrep
        switch read {
        case .grep(let value):
            grep = value
        case .unsupported:
            throw AgentPageReadError.unsupported
        }

        let flags = didObserveAgentPageLeased(
            itemID, started: lease, documentChanged: tab.documentVersion != documentVersion
        )
        return AgentGrep(
            matches: grep.matches, total: grep.total, isTruncated: grep.isTruncated,
            staleAuthority: flags.staleAuthority, documentChanged: flags.documentChanged
        )
    }

    /// Outlines the tab's top document.
    ///
    /// The same scope rule, kind check and "a read will not create a browser" decision as the three
    /// reads above; only the answer differs. `requestDOMOutline` shares the distilled read's channel and
    /// bound, so the difference really is the script, not a second transport.
    public func agentDOMOutline(
        itemID: SidebarItemID,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline {
        try await agentDOMOutline(itemID: itemID, frameID: nil, maxNodes: maxNodes, timeout: timeout)
    }

    public func agentDOMOutline(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let documentVersion = tab.documentVersion
        guard let outline = await tab.requestDOMOutline(frameID: frameID, maxNodes: maxNodes, timeout: timeout) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }
        try Task.checkCancellation()
        let flags = didObserveAgentPageLeased(
            itemID, started: lease, documentChanged: tab.documentVersion != documentVersion
        )
        return AgentDOMOutline(
            nodes: outline.outline ?? [],
            nodeCount: outline.nodeCount,
            isTruncated: outline.isTruncated,
            title: outline.title,
            url: outline.url,
            // Passed through untouched: the distilled report is not converted on this path, so the
            // nodes' coordinates and the rect they were judged against stay in one space — CSS pixels.
            // Converting this one alone would be the mismatch, not the fix.
            viewport: outline.viewport,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// Every frame in the tab's current tree, with the origin relation to the top document computed
    /// here rather than asserted by the page.
    public func agentPageFrames(
        itemID: SidebarItemID,
        maxFrames: Int,
        timeout: Duration
    ) async throws -> [AgentFrame] {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        guard let frames = tab.requestFrames() else { throw AgentPageReadError.unsupported }
        try Task.checkCancellation()
        let topURL = frames.first(where: { $0.isMain }).flatMap { URL(string: $0.url) }
        let bounded = frames.prefix(max(0, maxFrames))
        try didObserveAgentPage(itemID)
        return bounded.map { frame in
            AgentFrame(
                id: frame.id,
                parentID: frame.parentID,
                name: frame.name,
                url: frame.url,
                isMain: frame.isMain,
                isSameOriginAsTop: Self.sameOrigin(URL(string: frame.url), topURL)
            )
        }
    }

    /// A frame id that no longer exists is a typed refusal, never a silent read of the top document.
    private func validateReadFrame(_ frameID: String?, tab: any EngineTab) throws {
        guard let frameID else { return }
        guard let frames = tab.requestFrames(), frames.contains(where: { $0.id == frameID }) else {
            throw AgentPageReadError.noSuchFrame(frameID)
        }
    }

    private static func sameOrigin(_ candidate: URL?, _ top: URL?) -> Bool {
        guard let candidate, let top,
              let candidateScheme = candidate.scheme?.lowercased(),
              let topScheme = top.scheme?.lowercased(),
              candidateScheme == topScheme,
              let candidateHost = candidate.host?.lowercased(),
              let topHost = top.host?.lowercased(),
              candidateHost == topHost else { return false }
        return Self.effectivePort(candidate, scheme: candidateScheme) == Self.effectivePort(top, scheme: topScheme)
    }

    private static func effectivePort(_ url: URL, scheme: String) -> Int? {
        if let port = url.port { return port }
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    /// Reads exactly one form field, including a hidden one.
    ///
    /// The selector is the page's own; the engine enforces exactly-one and refuses password/file
    /// inputs. The byte cap is applied **here**, after the page reports the whole value, so
    /// `valueLength` is the field's real length and `isTruncated` is a fact rather than a guess.
    public func agentPageField(
        itemID: SidebarItemID,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField {
        try await agentPageField(
            itemID: itemID, frameID: nil, selector: selector, maxBytes: maxBytes, timeout: timeout
        )
    }

    public func agentPageField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        try validateReadFrame(frameID, tab: tab)

        let lease = readLeaseBaseline(itemID)
        let documentVersion = tab.documentVersion
        guard let report = await tab.requestField(frameID: frameID, selector: selector, timeout: timeout) else {
            try validateAgentOperation(itemID: itemID)
            markPageReadTimedOut(itemID)
            throw AgentPageReadError.timedOut(itemID)
        }
        try Task.checkCancellation()
        // Document replacement is `documentChanged` on the value (WS-U3), settled before the
        // report's refusals: a refusal the page stated about the field is still the field's
        // fact, and a replaced document only flags it.
        var documentChanged = tab.documentVersion != documentVersion

        switch report.status {
        case .noSuchField:
            throw AgentPageReadError.noSuchField(selector)
        case .ambiguousField:
            throw AgentPageReadError.ambiguousField(selector, report.count ?? 0)
        case .refused:
            throw AgentPageReadError.fieldRefused(report.reason ?? "the page refused this field")
        case .unsupported:
            throw AgentPageReadError.unsupported
        case .ok:
            break
        }

        let fullValue = report.value ?? ""
        let fullLength = report.valueLength ?? fullValue.utf8.count
        let bounded = Self.utf8Prefix(fullValue, maxBytes: max(1, maxBytes))
        let flags = didObserveAgentPageLeased(itemID, started: lease, documentChanged: documentChanged)
        return AgentPageField(
            selector: report.selector,
            tag: report.tag ?? "",
            type: report.type,
            value: bounded,
            valueLength: fullLength,
            isTruncated: bounded.utf8.count < fullLength,
            checked: report.checked,
            selected: report.selected,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// A UTF-8 prefix that never splits a grapheme cluster. The byte budget is a memory bound, not a
    /// reason to hand a caller half a character.
    static func utf8Prefix(_ value: String, maxBytes: Int) -> String {
        let bytes = Array(value.utf8)
        guard bytes.count > maxBytes else { return value }
        var end = maxBytes
        // Back off to a scalar boundary: UTF-8 continuation bytes are `10xxxxxx`.
        while end > 0, (bytes[end] & 0xC0) == 0x80 { end -= 1 }
        return String(decoding: bytes[0..<end], as: UTF8.self)
    }
}

// MARK: - AgentPageActing

/// The agent's **page action** — a click or a typing session, reached through the controller's own engine
/// tab. A sibling of the read conformance above rather than part of it: a page action has no undo entry and
/// no workspace effect, so it does not belong on the menu's mutating path (see ``AgentPageActing``).
///
/// It is still the controller that owns the gate. Every method here resolves the item against the model and
/// enforces the same per-profile scope the reads and the acting verbs enforce (SR-2), so a page action can
/// only ever reach a tab the session already owns — which is exactly why granting `act:page` by default
/// widens *what* a session may do to its own page, not *whose* pages it can reach.
extension BrowserController: AgentPageActing {

    /// How long a handle re-derivation may take before the action is reported as "the page did not answer".
    ///
    /// The same budget as the surface's page read (`AgentSurfaceHost.pageReadTimeout`) and for the same
    /// reason: the round trip is entirely local, so a loaded page answers in milliseconds, and five seconds
    /// distinguishes "slow" from "not coming" without turning a tool call into a hang. It lives here because
    /// the action seam does not take a timeout — unlike `wait_for_navigation`, a page action has no
    /// user-facing budget a caller would know how to set, so the seam owns a sensible one.
    private static let agentPageActionTimeout: Duration = .seconds(5)

    /// Writes exactly one form field and reports whether the page kept it.
    ///
    /// The same gate as every page action: the item must exist, be in this session's space, be a tab,
    /// and have a live browser. The value cap is checked before the page is touched, so an oversized
    /// write is refused rather than partially applied.
    public func agentSetField(
        itemID: SidebarItemID,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await agentSetField(
            itemID: itemID, frameID: nil, selector: selector, value: value, timeout: timeout
        )
    }

    public func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        try await agentSetField(
            itemID: itemID, frameID: frameID, selector: selector, value: value,
            commit: false, timeout: timeout
        )
    }

    public func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        commit: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        let tab = try agentActableTab(itemID)
        if let frameID, let frames = tab.requestFrames(),
           !frames.contains(where: { $0.id == frameID }) {
            throw AgentPageActionError.noSuchFrame(frameID)
        }
        let byteCount = value.utf8.count
        guard byteCount <= 256 * 1024 else {
            throw AgentPageActionError.fieldTooLarge(256 * 1024)
        }
        let documentVersion = tab.documentVersion
        guard let report = await tab.setField(
            frameID: frameID, selector: selector, value: value, commit: commit, timeout: timeout
        ) else {
            try validateAgentOperation(itemID: itemID, writing: true)
            throw AgentPageActionError.timedOut(itemID)
        }
        try Task.checkCancellation()
        guard tab.documentVersion == documentVersion else { throw CooperationError.staleAuthority }

        switch report.status {
        case .noSuchField:
            throw AgentPageActionError.noSuchField(selector)
        case .ambiguousField:
            throw AgentPageActionError.ambiguousField(selector, report.count ?? 0)
        case .refused:
            throw AgentPageActionError.fieldRefused(report.reason ?? "the page refused this field")
        case .unsupported:
            throw AgentPageActionError.unsupported
        case .written:
            break
        }

        try didObserveAgentPage(itemID)
        reportAgentAction(
            tool: "set_field",
            itemID: itemID,
            summary: report.verified
                ? "wrote a form field and read it back"
                : "wrote a form field; the page rewrote it"
        )
        return AgentPageFieldWrite(
            selector: report.selector,
            tag: report.tag ?? "",
            type: report.type,
            valueLength: report.valueLength ?? byteCount,
            events: report.events,
            verified: report.verified,
            reason: report.reason
        )
    }

    /// Sets a checkbox or radio's boolean state through the page's own events.
    ///
    /// The same authority and frame rules as ``agentSetField`` (which this deliberately does not call:
    /// the engine guard that refuses a non-checkbox before mutating is the whole reason for the verb).
    /// `verified` is the page's checked state read back after `input`/`change`, not the value asked for.
    public func agentCheck(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        checked: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        let tab = try agentActableTab(itemID)
        if let frameID, let frames = tab.requestFrames(),
           !frames.contains(where: { $0.id == frameID }) {
            throw AgentPageActionError.noSuchFrame(frameID)
        }
        let documentVersion = tab.documentVersion
        guard let report = await tab.setChecked(
            frameID: frameID, selector: selector, checked: checked, timeout: timeout
        ) else {
            try validateAgentOperation(itemID: itemID, writing: true)
            throw AgentPageActionError.timedOut(itemID)
        }
        try Task.checkCancellation()
        guard tab.documentVersion == documentVersion else { throw CooperationError.staleAuthority }

        switch report.status {
        case .noSuchField:
            throw AgentPageActionError.noSuchField(selector)
        case .ambiguousField:
            throw AgentPageActionError.ambiguousField(selector, report.count ?? 0)
        case .refused:
            throw AgentPageActionError.fieldRefused(report.reason ?? "the page refused this field")
        case .unsupported:
            throw AgentPageActionError.unsupported
        case .written:
            break
        }

        try didObserveAgentPage(itemID)
        reportAgentAction(
            tool: "check",
            itemID: itemID,
            summary: report.verified
                ? "set a checkbox and read its state back"
                : "set a checkbox; the page rewrote its state"
        )
        return AgentPageFieldWrite(
            selector: report.selector,
            tag: report.tag ?? "",
            type: report.type,
            valueLength: report.valueLength ?? 0,
            events: report.events,
            verified: report.verified,
            reason: report.reason
        )
    }

    /// Puts a file the person placed in the agent uploads inbox into a page's file input.
    ///
    /// The host has already resolved the name against the inbox and read the bytes; this method
    /// never sees a path. It is a scripted DOM write, like ``agentSetField``: no native panel opens,
    /// and `verified` is the page's own `input.files` read-back, not a claim that the site accepted
    /// the upload.
    public func agentUploadFile(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        fileName: String,
        mimeType: String,
        data: Data,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        let tab = try agentActableTab(itemID)
        if let frameID, let frames = tab.requestFrames(),
           !frames.contains(where: { $0.id == frameID }) {
            throw AgentPageActionError.noSuchFrame(frameID)
        }
        // A backstop, not the boundary: the host's inbox has already bounded the file. This keeps a
        // future caller from handing the engine an unbounded string.
        guard data.count <= 1 * 1024 * 1024 else {
            throw AgentPageActionError.fieldTooLarge(1 * 1024 * 1024)
        }
        let documentVersion = tab.documentVersion
        guard let report = await tab.uploadFile(
            frameID: frameID, selector: selector, fileName: fileName,
            mimeType: mimeType, data: data, timeout: timeout
        ) else {
            try validateAgentOperation(itemID: itemID, writing: true)
            throw AgentPageActionError.timedOut(itemID)
        }
        try Task.checkCancellation()
        guard tab.documentVersion == documentVersion else { throw CooperationError.staleAuthority }

        switch report.status {
        case .noSuchField:
            throw AgentPageActionError.noSuchField(selector)
        case .ambiguousField:
            throw AgentPageActionError.ambiguousField(selector, report.count ?? 0)
        case .refused:
            throw AgentPageActionError.fieldRefused(report.reason ?? "the page refused this file input")
        case .unsupported:
            throw AgentPageActionError.unsupported
        case .written:
            break
        }

        try didObserveAgentPage(itemID)
        reportAgentAction(
            tool: "upload_file",
            itemID: itemID,
            summary: report.verified
                ? "put a file into a file input and read it back"
                : "put a file into a file input; the page did not keep it"
        )
        return AgentPageFieldWrite(
            selector: report.selector,
            tag: report.tag ?? "input",
            type: report.type ?? "file",
            valueLength: report.valueLength ?? data.count,
            events: report.events,
            verified: report.verified,
            reason: report.reason
        )
    }

    /// Clicks the element a handle addresses.
    ///
    /// **The box is re-derived immediately before the click**, never taken from the read that handed out
    /// the handle: the page may have scrolled or re-laid-out in between, so re-deriving is the correctness
    /// step rather than an optimisation. The result carries the point that was clicked, so a mis-click is
    /// diagnosable from the answer instead of mysterious.
    public func agentClick(itemID: SidebarItemID, handle: String, clickCount: Int) async throws -> AgentPageClick {
        let tab = try agentActableTab(itemID)
        let element = try await actionableElement(tab: tab, itemID: itemID, handle: handle)
        let point = Self.centre(of: element.box)
        tab.sendClick(at: point, clickCount: clickCount)
        // The point is now known, so this is where §8's implicit cursor and its ordered event both fire:
        // the ring for the person at the screen, and `agent_action_completed` for a client that is driving.
        showAgentCursor(itemID: itemID, point: point, tool: "click")
        reportAgentAction(
            tool: "click",
            itemID: itemID,
            summary: "clicked the \(element.role) at (\(Int(point.x)), \(Int(point.y)))"
        )
        return AgentPageClick(handle: handle, role: element.role, point: point, clickCount: clickCount)
    }

    /// Clicks a viewport point rather than a handle-addressed element. See
    /// ``AgentPageActing/agentClickAt(itemID:point:clickCount:)`` for why this exists.
    public func agentClickAt(itemID: SidebarItemID, point: EnginePoint,
                             clickCount: Int) async throws -> AgentPageClick {
        let tab = try agentActableTab(itemID)
        if let viewport = tab.cssViewportSize {
            guard point.x >= 0, point.y >= 0,
                  point.x < viewport.width, point.y < viewport.height else {
                throw AgentPageActionError.outsideViewport(
                    x: point.x, y: point.y, width: viewport.width, height: viewport.height
                )
            }
        }
        // The same activation every other acting verb performs. Without it CEF's dispatcher drops the
        // event (`prepareProgrammaticInput()` is false) — which is why a point click used to work only
        // as a side effect of a handle click having run first in the same tab.
        try await beginAgentPageInput(tab: tab, itemID: itemID)
        let version = tab.documentVersion
        let hit = await tab.elementAtPoint(cssPoint: point, timeout: .seconds(2))
        try Task.checkCancellation()
        guard tab.documentVersion == version else { throw CooperationError.staleAuthority }
        try validateAgentOperation(itemID: itemID, writing: true)
        if let kind = hit?.element?.nativeControl { throw NativeControlError.picker(kind) }
        guard tab.sendClick(cssPoint: point, clickCount: clickCount) else {
            throw AgentPageActionError.notDisplayed(itemID)
        }
        showAgentCursor(itemID: itemID, point: point, tool: "click_at")
        reportAgentAction(tool: "click_at", itemID: itemID,
                          summary: "clicked at (\(Int(point.x)), \(Int(point.y)))")
        // `handle` is the conventional "eh_…" shape elsewhere; a point has no handle, and inventing
        // one would invite a caller to feed it back to `click`. It says what it is instead.
        return AgentPageClick(handle: "point", role: "point", point: point, clickCount: clickCount)
    }

    /// What sits under a viewport point. The read half of point addressing, so a client can look
    /// before it clicks and confirm what it hit afterwards.
    public func agentElementAtPoint(itemID: SidebarItemID,
                                    point: EnginePoint) async throws -> EngineElementAtPoint? {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        // Same scope rule as every other page read: `read:page` is bound to a profile.
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        let identity = tab.pageContextIdentity
        guard let report = await tab.elementAtPoint(cssPoint: point, timeout: .seconds(2)) else { return nil }
        guard tab.pageContextIdentity == identity else { throw CooperationError.staleAuthority }
        return report.element
    }

    /// Inserts text in the targeted browser and yields between characters for person takeover.
    public func agentTypeText(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping {
        let tab = try agentActableTab(itemID)
        let element = try await actionableElement(tab: tab, itemID: itemID, handle: handle)
        guard element.isEditable else { throw AgentPageActionError.notEditable }
        let point = Self.centre(of: element.box)
        tab.sendClick(at: point, clickCount: 1)

        let documentVersion = tab.documentVersion
        var sent = 0
        for character in text {
            await Task.yield()
            try Task.checkCancellation()
            guard tab.documentVersion == documentVersion else { throw CooperationError.staleAuthority }
            try validateAgentOperation(itemID: itemID, writing: true)
            if !character.isASCII && !Self.isControlCharacter(character) || (character.asciiValue.map { $0 >= 32 && $0 < 127 } ?? false) {
                tab.insertText(String(character))
                sent += 1
                continue
            }
            // Control characters use native key events; printable text uses the text-input client.
            let nativeKeyCode = Self.nativeKeyCode(for: character)
            // The sequence, and why it is this one: the backend builds an `NSEvent` and hands it to the
            // window, so what it needs is what a real keystroke carries — the pressed key's **platform**
            // code and the character it produced. `SendKeyEvent`, which took a DOM (`windows_key_code`)
            // code and a separate character phase, is not the path this browser's renderer listens on: it
            // was measured delivering nothing twice, once with an event built field-for-field like the
            // engine kit's own working path. So the key-down carries the character, and the key-up carries
            // **its own** — that is what a real AppKit key-up does, and a page's `keyup` listener derives
            // `event.key` from it. Leaving it out was measured too: the page reported `keyup
            // key=Unidentified`, which no real browser produces. AppKit derives the middle three of
            // `keydown → keypress → beforeinput → input → keyup` from the key-down.
            tab.sendKey(EngineKeyEvent(
                kind: .keyDown, character: String(character),
                nativeKeyCode: nativeKeyCode, modifiers: []
            ))
            tab.sendKey(EngineKeyEvent(
                kind: .keyUp, character: String(character),
                nativeKeyCode: nativeKeyCode, modifiers: []
            ))
            sent += 1
        }
        // Focus was taken by a real click at the element's centre, so this verb knows a point too — the same
        // implicit cursor and ordered event `click` produces. Emitted **once per call**, not per key event:
        // the event answers "the action completed", and an agent that typed ten characters took one action.
        showAgentCursor(itemID: itemID, point: point, tool: "type_text")
        reportAgentAction(
            tool: "type_text",
            itemID: itemID,
            summary: "typed \(sent) character\(sent == 1 ? "" : "s") into the \(element.role)"
        )
        return AgentPageTyping(handle: handle, role: element.role, characterCount: sent)
    }

    /// The platform key code (`native_key_code`) for a character being typed, or `0` when the character
    /// cannot place a key.
    ///
    /// This is the **inverse** of the conversion the engine kit performs on a real key event: where
    /// `CefKeyCodes` goes mac key code → DOM key code, this goes character → mac key code, because the
    /// character is all this path has. The codes are Apple's own `kVK_ANSI_*` constants (`Carbon.HIToolbox`'s
    /// `Events.h`) rather than hand-copied numbers, so each value is a documented fact about the layout
    /// rather than a guess: `kVK_ANSI_H` is 0x04, `kVK_ANSI_E` is 0x0E, `kVK_Space` is 0x31, `kVK_Return` is
    /// 0x24, `kVK_LeftArrow` is 0x7B and so on, exactly as the header defines them.
    ///
    /// **The assumption, stated rather than hidden:** these are ANSI/US *key positions*. A virtual key code
    /// names where a key sits on a US keyboard, so a character whose position differs on another layout — a
    /// `z` on a QWERTZ keyboard, say — would send the position for the US key, not the one the person's
    /// layout uses. That is a limit of deriving a key code from a character alone, and it is the same kind of
    /// limit the seam already documents for non-ASCII and IME input; it is not worth a keyboard-layout query
    /// that would still not answer for a page that never saw a real key. A character that is not a key on
    /// ANSI/US — a shifted symbol such as `!`, a letter outside ASCII, or a control character with no named
    /// key — yields `0`, which says "no platform code" rather than sending a wrong one.
    public func agentFill(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping {
        let tab = try agentActableTab(itemID)
        let element = try await actionableElement(tab: tab, itemID: itemID, handle: handle)
        guard element.isEditable else { throw AgentPageActionError.notEditable }
        tab.sendClick(at: Self.centre(of: element.box), clickCount: 1)
        tab.selectAllText()
        // Native IME insertion preserves Unicode and replaces the selected field content atomically.
        if text.isEmpty {
            tab.sendKey(EngineKeyEvent(kind: .keyDown, character: "\u{7F}", nativeKeyCode: kVK_Delete, modifiers: []))
            tab.sendKey(EngineKeyEvent(kind: .keyUp, character: "\u{7F}", nativeKeyCode: kVK_Delete, modifiers: []))
        } else { tab.insertText(text) }
        reportAgentAction(tool: "fill", itemID: itemID, summary: "replaced the text field contents")
        return AgentPageTyping(handle: handle, role: element.role, characterCount: text.count)
    }

    public func agentPressKey(itemID: SidebarItemID, handle: String, key: String) async throws -> AgentPageClick {
        try await agentPressKey(itemID: itemID, handle: handle, key: key, modifiers: "")
    }

    public func agentPressKey(
        itemID: SidebarItemID, handle: String, key: String, modifiers: String
    ) async throws -> AgentPageClick {
        let keys: [String: (String, Int)] = [
            "Enter": ("\r", kVK_Return), "Tab": ("\t", kVK_Tab), "Escape": ("\u{1B}", kVK_Escape),
            "Backspace": ("\u{7F}", kVK_Delete), "ArrowUp": ("\u{F700}", kVK_UpArrow),
            "ArrowDown": ("\u{F701}", kVK_DownArrow), "ArrowLeft": ("\u{F702}", kVK_LeftArrow),
            "ArrowRight": ("\u{F703}", kVK_RightArrow), "Home": ("\u{F729}", kVK_Home),
            "End": ("\u{F72B}", kVK_End), "PageUp": ("\u{F72C}", kVK_PageUp), "PageDown": ("\u{F72D}", kVK_PageDown)
        ]
        let character: String
        let code: Int
        if let pair = keys[key] {
            (character, code) = pair
        } else if key.unicodeScalars.count == 1,
                  let scalar = key.unicodeScalars.first,
                  scalar.isASCII, (32...126).contains(scalar.value) {
            // A printable single character — the site-shortcut form. `nativeKeyCode` names the
            // physical key; it is `0` for a character this Mac has no ANSI position for.
            let resolved = Self.nativeKeyCode(for: Character(key))
            guard resolved != 0 else { throw AgentPageActionError.unsupported }
            character = key
            code = resolved
        } else {
            throw AgentPageActionError.unsupported
        }
        guard let pressed = Self.keyModifiers(modifiers) else { throw AgentPageActionError.unsupported }
        let tab = try agentActableTab(itemID)
        let element = try await actionableElement(tab: tab, itemID: itemID, handle: handle)
        let point = Self.centre(of: element.box)
        tab.sendClick(at: point, clickCount: 1)
        tab.sendKey(EngineKeyEvent(kind: .keyDown, character: character, nativeKeyCode: code, modifiers: pressed))
        tab.sendKey(EngineKeyEvent(kind: .keyUp, character: character, nativeKeyCode: code, modifiers: pressed))
        return AgentPageClick(handle: handle, role: element.role, point: point, clickCount: 1)
    }

    /// The canonical modifier set from the wire's comma-separated names, or `nil` for an unknown
    /// token. The catalogue normalises aliases before this point; this is the second, defensive parse.
    private static func keyModifiers(_ raw: String) -> EngineKeyModifiers? {
        var result: EngineKeyModifiers = []
        for token in raw.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
            guard !token.isEmpty else { continue }
            switch token {
            case "cmd", "command": result.insert(.command)
            case "shift": result.insert(.shift)
            case "option", "alt": result.insert(.option)
            case "control", "ctrl": result.insert(.control)
            default: return nil
            }
        }
        return result
    }

    public func agentScroll(itemID: SidebarItemID, deltaX: Double, deltaY: Double) async throws -> AgentPageScroll {
        let tab = try agentActableTab(itemID)
        try await beginAgentPageInput(tab: tab, itemID: itemID)
        guard tab.scroll(by: EnginePoint(x: deltaX, y: deltaY)) else { throw AgentPageActionError.unsupported }
        // Delivery evidence only, unless the backend can also report the document's own offset. A
        // wheel event has no answer, so this read is what turns "sent 800 px" into "the document moved
        // 800 px" — or shows that it did not (`FIELD-NOTES-16.md` §3). Best effort: a backend with no
        // scroll read reports `nil` and the result keeps the old shape.
        let position = await tab.requestScrollPosition(timeout: Self.agentPageActionTimeout)
        return AgentPageScroll(deltaX: deltaX, deltaY: deltaY, position: position)
    }

    /// Scrolls a handle-addressed element into view by asking its **own document** to do it.
    ///
    /// The handle is re-derived first, and that re-derivation is also what scrolls: the page's box
    /// script runs `scrollIntoView` when the element is not already visible. Unlike a click, no
    /// actionability or viewport gate applies — a scroll is the thing that makes an out-of-view target
    /// reachable, so refusing it for being out of view would be circular. What comes back is the box
    /// measured *after* the scroll, which is the fact a following click needs.
    public func agentScrollIntoView(
        itemID: SidebarItemID,
        handle: String
    ) async throws -> AgentPageScrollIntoView {
        let tab = try agentActableTab(itemID)
        let element = try await reDeriveBox(tab: tab, itemID: itemID, handle: handle)
        let frameID = handleFrames[handle]
        // The position is read from the document that owns the handle, not the top document: a
        // frame's scroller is the one that moved.
        let position = await tab.requestScrollPosition(
            frameID: frameID, timeout: Self.agentPageActionTimeout
        )
        let isInViewport: Bool?
        if let viewport = tab.viewportSize {
            let point = Self.centre(of: element.box)
            isInViewport = point.x >= 0 && point.y >= 0
                && point.x < viewport.width && point.y < viewport.height
        } else {
            isInViewport = nil
        }
        return AgentPageScrollIntoView(
            handle: handle,
            role: element.role,
            box: element.box,
            isInViewport: isInViewport,
            frameID: frameID,
            position: position
        )
    }

    private static func isControlCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.contains { (0xF700...0xF8FF).contains($0.value) || $0.value < 32 || $0.value == 127 }
    }

    private static func nativeKeyCode(for character: Character) -> Int {
        switch character {
        case "a", "A": return kVK_ANSI_A
        case "b", "B": return kVK_ANSI_B
        case "c", "C": return kVK_ANSI_C
        case "d", "D": return kVK_ANSI_D
        case "e", "E": return kVK_ANSI_E
        case "f", "F": return kVK_ANSI_F
        case "g", "G": return kVK_ANSI_G
        case "h", "H": return kVK_ANSI_H
        case "i", "I": return kVK_ANSI_I
        case "j", "J": return kVK_ANSI_J
        case "k", "K": return kVK_ANSI_K
        case "l", "L": return kVK_ANSI_L
        case "m", "M": return kVK_ANSI_M
        case "n", "N": return kVK_ANSI_N
        case "o", "O": return kVK_ANSI_O
        case "p", "P": return kVK_ANSI_P
        case "q", "Q": return kVK_ANSI_Q
        case "r", "R": return kVK_ANSI_R
        case "s", "S": return kVK_ANSI_S
        case "t", "T": return kVK_ANSI_T
        case "u", "U": return kVK_ANSI_U
        case "v", "V": return kVK_ANSI_V
        case "w", "W": return kVK_ANSI_W
        case "x", "X": return kVK_ANSI_X
        case "y", "Y": return kVK_ANSI_Y
        case "z", "Z": return kVK_ANSI_Z
        case "0": return kVK_ANSI_0
        case "1": return kVK_ANSI_1
        case "2": return kVK_ANSI_2
        case "3": return kVK_ANSI_3
        case "4": return kVK_ANSI_4
        case "5": return kVK_ANSI_5
        case "6": return kVK_ANSI_6
        case "7": return kVK_ANSI_7
        case "8": return kVK_ANSI_8
        case "9": return kVK_ANSI_9
        // The unshifted punctuation keys, which sit at their own ANSI positions. Their *shifted* forms
        // (`!`, `@`, …) are deliberately absent: they are the same physical key plus Shift, and this path
        // sends no modifier, so naming the key without the shift would describe an event that never happened.
        case "-": return kVK_ANSI_Minus
        case "=": return kVK_ANSI_Equal
        case "[": return kVK_ANSI_LeftBracket
        case "]": return kVK_ANSI_RightBracket
        case "\\": return kVK_ANSI_Backslash
        case ";": return kVK_ANSI_Semicolon
        case "'": return kVK_ANSI_Quote
        case "`": return kVK_ANSI_Grave
        case ",": return kVK_ANSI_Comma
        case ".": return kVK_ANSI_Period
        case "/": return kVK_ANSI_Slash
        case " ": return kVK_Space
        // The named special keys, as the seam can express them as characters.
        case "\r", "\n": return kVK_Return
        case "\t": return kVK_Tab
        case "\u{1B}": return kVK_Escape
        case "\u{7F}": return kVK_Delete
        case "\u{F728}": return kVK_ForwardDelete
        case "\u{F700}": return kVK_UpArrow
        case "\u{F701}": return kVK_DownArrow
        case "\u{F702}": return kVK_LeftArrow
        case "\u{F703}": return kVK_RightArrow
        default: return 0
        }
    }

    /// The preconditions every page action shares, in the order that gives the most useful answer first:
    /// the item must exist, be the session's own, be a page, and have a live browser. It does **not**
    /// need to be displayed, and the app does not need to be frontmost: an agent's tabs live in the
    /// offscreen host, and CEF's host input API is addressed to the browser rather than the OS window.
    ///
    /// Extracted so the two verbs cannot drift apart in *which* tab they consider actable — the failure
    /// that would make typing reach somewhere clicking could not.
    private func agentActableTab(_ itemID: SidebarItemID, allowSurface: Bool = false) throws -> any EngineTab {
        guard let item = workspace.item(itemID) else { throw AgentPageActionError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID, writing: true, allowSurface: allowSurface)
        guard isAgentAccessible(itemID) else { throw AgentPageActionError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageActionError.notAPage(itemID) }
        // A tab with no browser is refused, not given one — the same decision the reads make, and for the
        // same reason: this capability does not include making the browser fetch anything.
        guard let tab = tabsByItem[itemID] else { throw AgentPageActionError.noBrowser(itemID) }
        // A defensive lookup: `isInAgentSpace` already resolved a space, so this should not fail. It is
        // reported rather than forced because a trap in a tool call is worse than a typed refusal.
        guard workspace.spaceContaining(item: itemID) != nil else {
            throw AgentPageActionError.foreignItem(itemID)
        }
        return tab
    }

    /// Re-derives the element's current box, or throws the typed error for whichever absence it is:
    /// no answer at all is ``AgentPageActionError/timedOut(_:)``, and an answered "no such element" —
    /// the staleness signal — is ``AgentPageActionError/noSuchHandle(_:)``.
    private func reDeriveBox(
        tab: any EngineTab,
        itemID: SidebarItemID,
        handle: String
    ) async throws -> EngineElementBox {
        try await beginAgentPageInput(tab: tab, itemID: itemID)
        let documentVersion = tab.documentVersion
        let frameID = handleFrames[handle]
        if let frameID, let frames = tab.requestFrames(),
           !frames.contains(where: { $0.id == frameID }) {
            throw AgentPageActionError.noSuchHandle(handle)
        }
        guard let report = await tab.requestElementBox(
            frameID: frameID, handle: handle, timeout: Self.agentPageActionTimeout
        ) else {
            throw AgentPageActionError.timedOut(itemID)
        }
        try Task.checkCancellation()
        guard tab.documentVersion == documentVersion else { throw CooperationError.staleAuthority }
        try validateAgentOperation(itemID: itemID, writing: true)
        guard var element = report.slot.element else { throw AgentPageActionError.noSuchHandle(handle) }
        // A frame's box is relative to that frame; CEF's input API addresses the top browser view.
        // Add the frame's measured offset so the click lands where the element actually is.
        if let frameID {
            guard let offset = await tab.frameOffset(frameID: frameID, timeout: Self.agentPageActionTimeout) else {
                throw AgentPageActionError.unsupported
            }
            element.box = EngineElementHandles.Box(
                x: element.box.x + offset.x,
                y: element.box.y + offset.y,
                width: element.box.width,
                height: element.box.height
            )
        }
        return element
    }

    /// Re-derives a handle and, if the element is not actionable **yet**, gives the page one chance to
    /// reveal it. The measured case is a video player's control bar: the fullscreen button exists and is
    /// in view, but the bar only becomes hit-testable on hover, so a check made before any pointer move
    /// called a clickable button "covered" (`FIELD-NOTES-4.md` F7's cousin).
    ///
    /// One hover, one short settle, one re-measure. A second refusal is reported with the preconditions
    /// that failed, which is the difference between an agent that retries intelligently and one that
    /// re-reads the page on a guess.
    private func actionableElement(
        tab: any EngineTab,
        itemID: SidebarItemID,
        handle: String
    ) async throws -> EngineElementBox {
        let first = try await reDeriveBox(tab: tab, itemID: itemID, handle: handle)
        if let kind = first.nativeControl { throw NativeControlError.picker(kind) }
        guard !first.isActionable else {
            return try Self.checkedInViewport(first, tab: tab)
        }
        _ = tab.sendPointerMove(at: Self.centre(of: first.box))
        try await Task.sleep(for: .milliseconds(140))
        try Task.checkCancellation()
        let second = try await reDeriveBox(tab: tab, itemID: itemID, handle: handle)
        if let kind = second.nativeControl { throw NativeControlError.picker(kind) }
        guard second.isActionable else {
            throw AgentPageActionError.notActionableDetail(Self.actionabilityDetail(second))
        }
        return try Self.checkedInViewport(second, tab: tab)
    }

    /// Refuses a target whose centre is outside the browser viewport, where input cannot land.
    ///
    /// A box is a document coordinate composed with its frame offset. On a long page, or an iframe
    /// below the fold, the centre can be hundreds of pixels past the bottom; sending the click
    /// anyway used to return `delivered` with no change, which reads exactly like a click the page
    /// ignored (`FIELD-NOTES-16.md` §1). A backend that cannot measure its viewport reports `nil`
    /// and keeps the old behaviour rather than inventing a bound.
    private static func checkedInViewport(
        _ element: EngineElementBox,
        tab: any EngineTab
    ) throws -> EngineElementBox {
        guard let viewport = tab.viewportSize else { return element }
        let point = centre(of: element.box)
        guard point.x >= 0, point.y >= 0,
              point.x < viewport.width, point.y < viewport.height else {
            throw AgentPageActionError.outsideViewport(
                x: point.x, y: point.y, width: viewport.width, height: viewport.height
            )
        }
        return element
    }

    /// The preconditions that failed, in the acting vocabulary. No page-authored text: these are the
    /// facts the puppeteer already owns. The vocabulary is `ElementActionability`, the same one the
    /// catalogue summary is derived from, so a new predicate cannot be enforced and unstated.
    private static func actionabilityDetail(_ element: EngineElementBox) -> String {
        let failed = ElementActionability.allCases
            .filter { !$0.isSatisfied(by: element) }
            .map(\.failure)
        return failed.isEmpty ? "not actionable" : failed.joined(separator: ", ")
    }

    /// Renderer activation can cross a process boundary. It must finish before input and must never
    /// turn an old authorization into a deferred write after person takeover or navigation.
    private func beginAgentPageInput(tab: any EngineTab, itemID: SidebarItemID) async throws {
        let documentVersion = tab.documentVersion
        let ready = await tab.beginProgrammaticInput(timeout: Self.agentPageActionTimeout)
        try Task.checkCancellation()
        guard tab.documentVersion == documentVersion else { throw CooperationError.staleAuthority }
        try validateAgentOperation(itemID: itemID, writing: true)
        guard ready else { throw AgentPageActionError.timedOut(itemID) }
    }

    /// The centre of a box: the point a click is aimed at.
    private static func centre(of box: EngineElementHandles.Box) -> EnginePoint {
        EnginePoint(x: box.x + box.width / 2, y: box.y + box.height / 2)
    }
}

// MARK: - Native page controls

extension BrowserController: AgentNativeControlling {
    /// Person-owned, blocking surfaces across every live tab, for the cooperation panel. Non-blocking
    /// permission notices stay in the settings list they already belong to; dialogs have their own
    /// sheet and are not repeated here.
    public var pendingNativeSurfaces: [NativeSurfaceNotice] {
        _ = nativeSurfaceRevision
        var notices: [NativeSurfaceNotice] = []
        for (itemID, tab) in tabsByItem {
            guard let surfaces = tab.nativeSurfaces else { continue }
            let title = item(itemID)?.title ?? ""
            for surface in surfaces where surface.owner == .person && surface.isBlocking {
                notices.append(NativeSurfaceNotice(itemID: itemID, title: title, surface: surface))
            }
        }
        return notices.sorted { $0.surface.id < $1.surface.id }
    }

    /// A person cancels a waiting chooser or sign-in prompt from the panel. Same path as the sheet's
    /// Cancel button; kept here so both controls cannot drift.
    @discardableResult
    public func cancelPendingSurface(_ notice: NativeSurfaceNotice) -> Bool {
        guard let tab = tabsByItem[notice.itemID],
              tab.cancelNativeSurface(id: notice.surface.id) else { return false }
        nativeSurfaceRevision &+= 1
        return true
    }

    public func agentPageDialog(itemID: SidebarItemID) throws -> EnginePageDialogState {
        guard workspace.item(itemID) != nil else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID, allowSurface: true)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        guard let state = tab.pageDialogState else { throw AgentPageActionError.unsupported }
        // Reading the pending native dialog is a fresh observation for a dialog-only handoff.
        if state.dialog != nil { try didObserveAgentPage(itemID) }
        return state
    }

    public func agentHandleDialog(itemID: SidebarItemID, dialogID: String, accept: Bool, promptText: String?) throws {
        let tab = try agentActableTab(itemID, allowSurface: true)
        guard let dialog = tab.pageDialogState?.dialog, dialog.id == dialogID else { throw NativeControlError.staleDialog(dialogID) }
        if let promptText, (promptText.utf8.count > 4_096 || dialog.kind != .prompt || !accept) { throw NativeControlError.invalidDialogResponse }
        guard tab.handlePageDialog(id: dialogID, accept: accept, promptText: promptText) else { throw NativeControlError.staleDialog(dialogID) }
        cooperation.documentChanged(itemID: itemID)
        reportAgentAction(tool: "handle_dialog", itemID: itemID, summary: accept ? "accepted a page dialog" : "dismissed a page dialog")
    }

    public func agentNativeSurfaces(itemID: SidebarItemID) throws -> [EngineNativeSurface] {
        guard workspace.item(itemID) != nil else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID, allowSurface: true)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }
        let engine = tab.nativeSurfaces ?? tab.pageDialogState?.dialog.map { [EngineNativeSurface($0)] } ?? []
        return engine + permissionSurfaces(itemID)
    }

    public func agentCancelNativeSurface(itemID: SidebarItemID, surfaceID: String) throws -> Bool {
        let tab = try agentActableTab(itemID, allowSurface: true)
        guard let surface = (tab.nativeSurfaces ?? []).first(where: { $0.id == surfaceID }) else {
            throw NativeControlError.staleSurface(surfaceID)
        }
        guard surface.owner == .person, !surface.kind.isDialog else {
            throw NativeControlError.notCancellable(surfaceID)
        }
        guard tab.cancelNativeSurface(id: surfaceID) else { throw NativeControlError.staleSurface(surfaceID) }
        cooperation.documentChanged(itemID: itemID)
        reportAgentAction(tool: "cancel_surface", itemID: itemID,
            summary: "cancelled the person-owned \(surface.kind.label.lowercased())")
        nativeSurfaceRevision &+= 1
        return true
    }

    /// A site permission is a person-owned surface too, even though it is not raised by the engine's
    /// dialog machinery: the request was dismissed until the person decides, so it is visible but not
    /// blocking. Its id is a stable digest rather than the notice key, which names the profile.
    private func permissionSurfaces(_ itemID: SidebarItemID) -> [EngineNativeSurface] {
        pendingSitePermissions.filter { $0.itemID == itemID }.map { notice in
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in notice.id.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            return EngineNativeSurface(
                id: "ns_perm_" + String(hash, radix: 16),
                kind: .permission,
                owner: .person,
                origin: notice.origin,
                detail: notice.displayPermission,
                isBlocking: false
            )
        }
    }

    public func agentSelectOption(itemID: SidebarItemID, frameID: String?, request: EngineSelectOptionRequest,
                                  timeout: Duration) async throws -> EngineSelectOptionReport {
        let tab = try agentActableTab(itemID)
        let frame: String?
        if case .handle(let handle) = request.target {
            if let known = handleFrames[handle], let frameID, known != frameID {
                throw NativeControlError.selectionRefused("handle belongs to a different frame")
            }
            frame = handleFrames[handle] ?? frameID
        } else { frame = frameID }
        if let frame, let frames = tab.requestFrames(), !frames.contains(where: { $0.id == frame }) { throw AgentPageActionError.noSuchFrame(frame) }
        let version = tab.documentVersion
        guard let report = await tab.selectOption(frameID: frame, request: request, timeout: timeout) else {
            try validateAgentOperation(itemID: itemID, writing: true)
            throw AgentPageActionError.timedOut(itemID)
        }
        try Task.checkCancellation()
        guard tab.documentVersion == version else { throw CooperationError.staleAuthority }
        try validateAgentOperation(itemID: itemID, writing: true)
        guard report.status == .selected else {
            throw NativeControlError.selectionRefused(report.reason ?? "\(report.status.rawValue) (matches: \(report.count ?? 0))")
        }
        reportAgentAction(tool: "select_option", itemID: itemID,
            summary: report.verified ? "selected a form option" : "attempted a selection; read-back differed")
        return report
    }
}

// MARK: - Pixels

extension BrowserController {
    /// Captures the pixels a tab is showing, bounded to `maxPixelSize` on the long edge.
    ///
    /// Every guard here is the text read's, deliberately: `read:page` is the same authority whether the
    /// page answers in prose, structure or pixels, and a scope rule that held for two of the three
    /// would be a rule with a hole in it. The one addition is the refusal: a tab with no view attached
    /// has **no pixels**, and this throws rather than returning a blank image a caller cannot tell from
    /// a genuinely white page.
    ///
    /// The title and address come from the page's own report, not from the model, exactly as they do for
    /// the distilled read — a screenshot is evidence, and evidence should not carry a stale address.
    public func agentPageScreenshot(
        itemID: SidebarItemID,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot {
        try await agentPageScreenshot(
            itemID: itemID, fullPage: false, maxPixelSize: maxPixelSize, timeout: timeout
        )
    }

    public func agentPageScreenshot(
        itemID: SidebarItemID,
        fullPage: Bool,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot {
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        try validateAgentOperation(itemID: itemID)
        guard isAgentAccessible(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }

        let lease = readLeaseBaseline(itemID)
        let documentVersion = tab.documentVersion
        guard let capture = await tab.capturePNG(fullPage: fullPage, timeout: timeout) else {
            throw AgentPageReadError.noPixels(itemID)
        }
        try Task.checkCancellation()
        // A navigation mid-capture would blend two documents into one image, which is worse than a
        // refusal because it looks like a single coherent page. Leased (WS-U3): the image still
        // returns — better to know which document it was shot from (`documentChanged`) than to
        // drop the evidence entirely.
        let documentChanged = tab.documentVersion != documentVersion
        guard let bounded = Self.downscaledPNG(capture.png, maxPixelSize: max(1, maxPixelSize)) else {
            throw AgentPageReadError.noPixels(itemID)
        }
        let flags = didObserveAgentPageLeased(itemID, started: lease, documentChanged: documentChanged)
        return AgentPageScreenshot(
            png: bounded.png,
            pixelWidth: bounded.width,
            pixelHeight: bounded.height,
            title: live(itemID).title,
            url: item.url?.absoluteString ?? live(itemID).url?.absoluteString,
            pageHeight: capture.pageHeight,
            capturedHeight: capture.capturedHeight,
            isTruncated: capture.isTruncated,
            cssWidth: capture.cssWidth,
            cssHeight: capture.cssHeight,
            staleAuthority: flags.staleAuthority,
            documentChanged: flags.documentChanged
        )
    }

    /// Shrinks an image so its long edge fits `maxPixelSize`, never enlarging it.
    ///
    /// Downscaling happens here rather than in the engine because it is a *delivery* decision — how big
    /// a picture the wire can carry — not a fact about what the page rendered.
    private static func downscaledPNG(
        _ data: Data,
        maxPixelSize: Int
    ) -> (png: Data, width: Int, height: Int)? {
        guard let source = NSBitmapImageRep(data: data) else { return nil }
        let width = source.pixelsWide
        let height = source.pixelsHigh
        guard width > 0, height > 0 else { return nil }
        let longest = max(width, height)
        guard longest > maxPixelSize else { return (data, width, height) }

        let scale = Double(maxPixelSize) / Double(longest)
        let targetWidth = max(1, Int((Double(width) * scale).rounded()))
        let targetHeight = max(1, Int((Double(height) * scale).rounded()))
        guard let target = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetWidth,
            pixelsHigh: targetHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let context = NSGraphicsContext(bitmapImageRep: target) else { return nil }
        NSGraphicsContext.current = context
        source.draw(in: NSRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        context.flushGraphics()
        guard let png = target.representation(using: .png, properties: [:]) else { return nil }
        return (png, targetWidth, targetHeight)
    }
}

// MARK: - Agent page-session routing (WS-H H3)

extension BrowserController: AgentPageSessionRouting {

    /// Binds this transport to one page's chat.
    ///
    /// Page/tab identifiers require existing browser access. An addressed `pt_…` request selects
    /// only the conversation and captured context the person explicitly sent to this recipient.
    /// That route never shares the tab or exposes its live address/title after navigation.
    public func agentSelectPageSession(
        sessionID: String,
        identifier: String
    ) throws -> AgentPageSessionSummary {
        guard agentActivity.sessions.contains(where: { $0.id == sessionID }) else {
            throw PersonTurnError.noSession
        }

        let itemID: SidebarItemID
        let addressedTurn = identifier.hasPrefix("pt_") ? personTurns.turns.first {
            $0.id == identifier && Self.chatRequestIsAvailable($0, for: sessionID)
        } : nil
        if identifier.hasPrefix("pt_") {
            guard let turn = addressedTurn,
                  let page = pageSessionRouter.session(forTab: turn.context.tabID),
                  page.conversationID == turn.conversationID else {
                throw AgentPageSessionError.unknownIdentifier(identifier)
            }
            itemID = turn.context.tabID
        } else if identifier.hasPrefix("ps_") {
            let pageID = PageSessionID(rawValue: identifier)
            guard let page = pageSessionRouter.sessions.first(where: { $0.id == pageID }) else {
                throw AgentPageSessionError.unknownPageSession(pageID)
            }
            itemID = page.tabID
        } else if identifier.hasPrefix("si_") {
            itemID = SidebarItemID(rawValue: identifier)
        } else if identifier.hasPrefix("tb_") {
            guard let mapped = itemByTab[EngineTabID(rawValue: identifier)] else {
                throw AgentPageSessionError.unknownIdentifier(identifier)
            }
            itemID = mapped
        } else {
            throw AgentPageSessionError.unknownIdentifier(identifier)
        }

        guard let item = workspace.item(itemID), case .tab = item.content else {
            throw AgentPageSessionError.unknownTab(itemID)
        }
        guard let space = workspace.spaceContaining(item: itemID),
              let profile = workspace.profile(space.profileID) else {
            throw AgentPageSessionError.unknownTab(itemID)
        }
        guard addressedTurn != nil || !(profile.isIncognito && !profile.isAgentProfile) else {
            throw AgentPageSessionError.privatePage(itemID)
        }
        guard addressedTurn != nil || isAgentAccessible(itemID)
                || cooperation.sharedTabs[itemID]?.sessionID == sessionID else {
            throw AgentPageSessionError.foreignTab(itemID)
        }
        guard let page = ensurePageSession(for: itemID) else {
            throw AgentPageSessionError.unknownTab(itemID)
        }

        guard let summary = Self.agentSummary(page, item: item, controller: self, sessionID: sessionID) else {
            throw AgentPageSessionError.foreignTab(itemID)
        }
        try pageSessionRouter.attach(transportID: sessionID, to: page.id)
        return summary
    }

    public func agentCurrentPageSession(sessionID: String) -> AgentPageSessionSummary? {
        guard let page = pageSessionRouter.pageSession(forTransport: sessionID),
              let item = workspace.item(page.tabID) else { return nil }
        return Self.agentSummary(page, item: item, controller: self, sessionID: sessionID)
    }

    public func agentRequirePageSession(sessionID: String) throws -> AgentPageSessionSummary {
        guard let page = agentCurrentPageSession(sessionID: sessionID) else {
            throw AgentPageSessionError.noPageSession
        }
        return page
    }

    private static func chatRequestIsAvailable(_ turn: PersonTurn, for sessionID: String) -> Bool {
        guard turn.sessionID == sessionID else { return false }
        if turn.state == .answered { return true }
        return [.pending, .received].contains(turn.state)
            && Date().timeIntervalSince(turn.createdAt) < PersonTurnModel.timeout
    }

    private static func agentSummary(
        _ page: PageSession,
        item: SidebarItem,
        controller: BrowserController,
        sessionID: String
    ) -> AgentPageSessionSummary? {
        let canReadLivePage = controller.isAgentAccessible(page.tabID)
            || controller.cooperation.sharedTabs[page.tabID]?.sessionID == sessionID
        let sent = controller.personTurns.turns.last {
            Self.chatRequestIsAvailable($0, for: sessionID) && $0.conversationID == page.conversationID
                && $0.context.tabID == page.tabID
        }
        guard canReadLivePage || sent != nil else { return nil }
        // A conversation-only recipient sees the address they were sent, never a later navigation
        // or a live title from the person's browser. Reading/acting on the page stays separately gated.
        return AgentPageSessionSummary(
            pageSessionID: page.id,
            tabID: page.tabID,
            profileID: page.profileID,
            url: canReadLivePage ? (controller.live(page.tabID).url ?? item.url)?.absoluteString ?? "" : sent?.context.url ?? "",
            title: canReadLivePage ? controller.displayTitle(for: item) : "Shared excerpt",
            isPrivate: canReadLivePage ? page.isPrivate : sent?.context.isPrivate ?? page.isPrivate,
            sharedContextCount: canReadLivePage ? page.sharedContexts.count : 0
        )
    }
}

// MARK: - Shared page context (WS-H H4)

extension BrowserController {

    /// The page session whose chat is active, if any.
    public var activePageSessionID: PageSessionID? {
        pageSessionRouter.session(forConversation: personTurns.activeConversationID)?.id
    }

    /// The snapshots explicitly attached to the active chat. Stale ones are kept and labelled; the
    /// text is never presented as the page's current content.
    public var activePageSessionSharedContexts: [SharedPageContext] {
        guard let id = activePageSessionID,
              let session = pageSessionRouter.sessions.first(where: { $0.id == id }) else { return [] }
        return session.sharedContexts
    }

    /// Shares the active page's rendered text into its chat.
    public func shareActivePageWithChat() async {
        guard let itemID = activePane?.itemID else { return }
        await sharePage(itemID: itemID)
    }

    /// Shares one tab's rendered text into a page chat. Explicit and person-initiated: nothing is
    /// shared because an agent happened to read the page.
    public func sharePage(itemID: SidebarItemID, into pageSessionID: PageSessionID? = nil) async {
        guard let item = workspace.item(itemID), case .tab = item.content,
              let tab = tab(for: itemID) else {
            pageSessionError = "This tab has no page to share."
            return
        }
        guard let target = pageSessionID ?? activePageSessionID
                ?? (activePane?.itemID).flatMap({ ensurePageSession(for: $0)?.id }) else { return }
        guard pageSessionRouter.sessions.contains(where: { $0.id == target }) else { return }

        if let profileID = workspace.spaceContaining(item: itemID)?.profileID,
           isPrivateProfile(profileID) {
            pageSessionError = "A private page cannot be shared into a chat."
            auditPageContext(.share, pageSessionID: target, sourceTabID: itemID, allowed: false)
            return
        }

        let identity = tab.pageContextIdentity
        guard let report = await tab.requestPageText(maxBytes: 8_192, timeout: .seconds(2)) else {
            pageSessionError = "The page did not answer, so nothing was shared."
            return
        }
        // A navigation mid-read would attach the old document's text under a new version — and a
        // same-document route change would attach it under a new address without moving the version.
        // Comparing the full context identity catches both.
        guard tab.pageContextIdentity == identity else {
            pageSessionError = "The page changed while it was being read. Share it again."
            return
        }

        let context = SharedPageContext(
            sourceTabID: itemID,
            documentVersion: identity.documentVersion,
            url: identity.url ?? "",
            text: report.text
        )
        do {
            try pageSessionRouter.share(context, into: target)
        } catch {
            pageSessionError = String(describing: error)
            auditPageContext(.share, pageSessionID: target, sourceTabID: itemID, allowed: false)
            return
        }
        persistPageSessions()
        auditPageContext(.share, pageSessionID: target, sourceTabID: itemID, allowed: true)
        note("Shared \(displayTitle(for: item)) with this chat")
    }

    /// Removes one page's snapshot from a chat. The explicit counterpart of a navigation marking it
    /// stale.
    public func removeSharedContext(sourceTabID: SidebarItemID, from pageSessionID: PageSessionID? = nil) {
        guard let target = pageSessionID ?? activePageSessionID,
              pageSessionRouter.sessions.contains(where: { $0.id == target }) else { return }
        pageSessionRouter.removeSharedContext(sourceTabID: sourceTabID, from: target)
        persistPageSessions()
        auditPageContext(.remove, pageSessionID: target, sourceTabID: sourceTabID, allowed: true)
        note("Removed shared context")
    }

    /// Marks snapshots of a tab stale after its context moved. Returns how many were newly marked.
    ///
    /// The comparison is the full ``PageContextIdentity`` — generation **and** address — because a
    /// same-document navigation moves only the address and would otherwise leave a snapshot of `/a`
    /// presented as current at `/b`.
    @discardableResult
    public func invalidateSharedContexts(forTab tabID: SidebarItemID, current: PageContextIdentity) -> Int {
        let affected = pageSessionRouter.sessions.filter { session in
            session.sharedContexts.contains {
                $0.sourceTabID == tabID && !$0.matches(current) && !$0.isStale
            }
        }
        guard !affected.isEmpty else { return 0 }
        pageSessionRouter.invalidateSharedContexts(forTab: tabID, current: current)
        persistPageSessions()
        for session in affected {
            auditPageContext(.invalidate, pageSessionID: session.id, sourceTabID: tabID, allowed: true)
        }
        return affected.reduce(0) { total, session in
            total + session.sharedContexts.filter {
                $0.sourceTabID == tabID && !$0.matches(current)
            }.count
        }
    }

    private func auditPageContext(
        _ action: PageContextAuditAction,
        pageSessionID: PageSessionID,
        sourceTabID: SidebarItemID,
        allowed: Bool
    ) {
        agentSurface?.recordPageContextEvent(
            pageSessionID: pageSessionID,
            sourceTabID: sourceTabID,
            action: action,
            allowed: allowed
        )
    }
}
