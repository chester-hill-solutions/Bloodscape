import AppKit
import BaseKit
import Carbon.HIToolbox
import EngineBridge
import Foundation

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

        public init() {}
    }

    public private(set) var workspace: Workspace
    public let windowID: WindowID
    public let registry: CommandRegistry = CommandCatalog.registry

    public var isPalettePresented = false
    /// The find bar's visibility. A separate overlay flag like the others, and added **first** to
    /// ``dismissTopmostOverlay()`` because it is drawn above every other overlay — see there.
    public var isFindPresented = false
    public var isSidebarVisible = true
    /// Whether the omnibox bar is showing. Its own flag rather than a fold of the sidebar's,
    /// because the two are independent surfaces and a person may want either without the other.
    public var isToolbarVisible = true
    /// Bumped when a command asks the sidebar to scroll to the active row.
    ///
    /// A counter rather than a stored item id, and for the same reason ``omniboxFocusRequest`` is
    /// one: the active tab is *already* the active tab, so nothing about the state changes when you
    /// ask to reveal it. Only a fresh request can move the sidebar, and only a counter can tell a
    /// second reveal apart from the first.
    public private(set) var revealRequestToken = 0
    public var isHistoryPresented = false
    public var isDownloadsPresented = false
    /// The cheat-sheet's visibility — an overlay flag like the rest, so it opens and closes on the
    /// same paths (`perform`, `dismissTopmostOverlay`, the Escape monitor) rather than a fourth way.
    public var isShortcutsPresented = false
    public var historyQuery = ""
    public var statusMessage: String?
    public var omniboxText = ""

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

    /// Settings are a plain `var` because the settings view binds to them directly, and the
    /// `didSet` is the single place a change becomes its side effects: persist it, and recompile
    /// the blocklist. Routing that through one observer rather than through each call site means
    /// a field added later cannot forget to take effect.
    public var settings: BrowserSettings {
        didSet { settingsDidChange(from: oldValue) }
    }

    public var isSettingsPresented = false

    // MARK: The agent surface (tier 2)

    /// Handed over by the composition root, and owned there — `CrabMain` outlives the controller and
    /// the surface must outlive the window.
    ///
    /// `weak`, and that is not tidiness: the host already reaches the controller through its state
    /// provider, so a strong reference back would be a retain *cycle* rather than a second owner.
    /// The surface going away while the window stays open is the state `agentStatus` describes.
    public weak var agentSurface: (any AgentSurfaceControlling)?

    /// The last state the surface reported, as a value, so the UI cannot render a listener that is
    /// being switched off underneath it.
    public private(set) var agentStatus = AgentHTTPStatusSnapshot(
        isEnabled: false, isListening: false, port: 0, sessionCount: 0, tokenHex: nil
    )

    /// The token, held only until the person acknowledges it.
    ///
    /// "Shown once" is a promise about *the browser*, not about a dialog: the token is never written
    /// anywhere, so this copy is the only one that will ever exist, and dismissing it makes it
    /// unrecoverable on purpose.
    public private(set) var revealedAgentToken: String?

    public func attachAgentSurface(_ surface: any AgentSurfaceControlling) {
        agentSurface = surface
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
        let ended = agentSurface?.disconnectAllAgentClients() ?? 0
        refreshAgentStatus()
        return ended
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
    public let agentActivity = AgentActivityModel()

    public private(set) var history: HistoryStore
    public private(set) var downloads: DownloadStore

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
    /// **It does not expire.** An earlier version cleared it after 1.1 s, and a person watching six clicks in
    /// a row missed every one of them: a marker that is gone before somebody looks does not make an agent's
    /// activity *visible*, which is the whole of §8. It is therefore cleared only where keeping it would
    /// **mislead** — a navigation replaces the DOM the point referred to, so the mark would point at nothing.
    public private(set) var agentCursor: AgentCursorState?

    /// The ring's position for a pane, or `nil` when the agent has not acted in it.
    ///
    /// A pure question about state, with **no clock in it**: the ring persists until something changes the
    /// state — another action moves it, or a navigation clears it — so there is no timer to leak, no sleep to
    /// take, and a test asks exactly the question the view asks.
    public func agentCursorPoint(for itemID: SidebarItemID) -> EnginePoint? {
        guard let cursor = agentCursor, cursor.itemID == itemID else { return nil }
        return cursor.point
    }

    /// Records where an agent just acted. The ring stays there until the agent acts again, or until the page
    /// it acted on is replaced.
    ///
    /// Called only by verbs that know a point (`click`, `type_text`). `pin_tab` and `move_tab` do not call
    /// it: they change the model, not a place on a page, so there is nothing to draw a ring on — the
    /// sidebar's own treatment is what makes them visible.
    private func showAgentCursor(itemID: SidebarItemID, point: EnginePoint, tool: String) {
        agentCursor = AgentCursorState(itemID: itemID, point: point, tool: tool)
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

    public func openHistoryEntry(_ entry: HistoryEntry) {
        isHistoryPresented = false
        navigateActive(to: entry.url)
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

    private let engine: any EngineApplication
    private let store: WorkspaceStore?
    /// A `var`, because `SettingsStore.update(_:)` is mutating.
    private var settingsStore: SettingsStore?
    private let defaultProfileID: EngineProfileID

    private let undoStack = UndoStack()
    /// The compiled blocklist: the bundled list plus the person's additions, minus their
    /// exceptions, or nothing at all when blocking is switched off.
    ///
    /// Compiled once per settings change and then only *read*, because the read happens for every
    /// iframe a page loads. Assembling the list on the navigation path would allocate on a hot
    /// path for no reason.
    private var filterList = FilterList()

    /// Tabs whose browser lives in the background host rather than in a pane.
    private var backgroundTabs: Set<SidebarItemID> = []
    /// The offscreen window that hosts those browsers. See `ensureBackgroundHost()`.
    private var backgroundHostWindow: NSWindow?
    private var backgroundHost: NSView?
    private var tabsByItem: [SidebarItemID: any EngineTab] = [:]
    private var itemByTab: [EngineTabID: SidebarItemID] = [:]

    /// Which agent session opened each tab, **in memory**.
    ///
    /// Deliberately not persisted: a session id names a live connection, and a relaunch cannot
    /// resurrect it. The map is the whole of "who owns this tab" for reclaim, so an entry is dropped
    /// as soon as its tab closes.
    private var agentTabSessions: [SidebarItemID: String] = [:]
    private var liveState: [SidebarItemID: LiveTabState] = [:]

    public init(
        engine: any EngineApplication,
        workspace: Workspace,
        windowID: WindowID,
        store: WorkspaceStore? = nil,
        history: HistoryStore? = nil,
        downloads: DownloadStore? = nil,
        settings: SettingsStore? = nil
    ) {
        // Read before any `self` access so the blocklist can be compiled in the initialiser
        // rather than lazily — the first navigation can arrive before the first run loop tick.
        let loadedSettings = settings?.settings ?? .default

        self.engine = engine
        self.workspace = workspace
        self.windowID = windowID
        self.store = store
        self.settingsStore = settings
        self.settings = loadedSettings
        self.history = history ?? HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        self.downloads = downloads ?? DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null"))
        self.defaultProfileID = workspace.defaultProfileID
            ?? engine.makeProfile(name: "Default", incognito: false)
        self.filterList = Self.compileFilter(settings: loadedSettings)
        self.omniboxText = Omnibox.displayString(for: workspace.window(windowID)?.activeItem.flatMap(\.url))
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
    public var paneArrangement: PaneArrangement { activeSpace?.arrangement ?? .row }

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

    public var commandContext: CommandContext {
        let state = activeItem.map { live($0.id) }
        return CommandContext(
            hasActiveTab: activeTab != nil,
            canGoBack: state?.canGoBack ?? false,
            canGoForward: state?.canGoForward ?? false,
            isLoading: state?.isLoading ?? false,
            archiveCount: workspace.archive.count,
            hasEditableTextFocus: isEditingText,
            supportsSplitView: panes.count > 1,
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
        // A tab that was given a background browser — so an agent could drive it while nothing was
        // displaying it — gets a *fresh* browser here rather than having its view moved between
        // windows. Reparenting a windowed CEF browser across NSWindows is not something the kit
        // supports, and a controlled reload is the honest trade: the address is already in the
        // model, and the alternative is a pane that may never paint.
        retireBackgroundTab(itemID)

        if let existing = tabsByItem[itemID] { return existing }
        return createTab(for: itemID, in: container, bounds: bounds, background: false)
    }

    /// Gives an item a live browser whether or not anything is displaying it.
    ///
    /// This is the entry point the agent surface needs: it makes *drive tab X* work for a tab that
    /// is not the active pane, and for one whose window is not even open. Such a tab gets its
    /// browser in the background host, because windowed CEF requires a parent view that is already
    /// in *a* window — and "no pane view" would otherwise mean "no browser", which means nothing to
    /// drive.
    ///
    /// Any tab may be created here, displayed or not. If a pane is showing the item, its host view
    /// will create *its* browser when the view lands in a window — and `makeTab` retires this one
    /// first, so a tab never ends up with two browsers. Creating one anyway is what makes this the
    /// recovery path for a tab whose browser is gone while its pane still exists: the agent has
    /// something to drive again without needing the user's window to come back.
    ///
    /// Returns `nil` for an item that cannot have a browser at all — an easel, a document.
    @discardableResult
    public func ensureTab(for itemID: SidebarItemID) -> (any EngineTab)? {
        if let existing = tabsByItem[itemID] { return existing }
        let host = ensureBackgroundHost()
        return createTab(for: itemID, in: host, bounds: host.bounds, background: true)
    }

    /// The engine tab for an item, if one exists. Does not create anything.
    public func tab(for itemID: SidebarItemID) -> (any EngineTab)? { tabsByItem[itemID] }

    private func createTab(
        for itemID: SidebarItemID,
        in container: NSView,
        bounds: CGRect,
        background: Bool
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
        if background { backgroundTabs.insert(itemID) }
        liveState[itemID] = LiveTabState()
        setEngineTabID(tab.id, for: itemID)
        return tab
    }

    /// Closes an item's background browser so a pane can create its own.
    private func retireBackgroundTab(_ itemID: SidebarItemID) {
        guard backgroundTabs.contains(itemID), let tab = tabsByItem[itemID] else { return }
        backgroundTabs.remove(itemID)
        tabsByItem[itemID] = nil
        itemByTab[tab.id] = nil
        tab.close()
    }

    /// The offscreen window that hosts browsers for tabs nothing is displaying.
    ///
    /// Created once, lazily, and deliberately never ordered front: CEF needs a parent view that is
    /// *in a window*, not a *visible* window. It is transparent, ignores mouse events, is outside
    /// the window cycle and cannot become key — so it can neither flash on screen nor take focus
    /// from the person. That is the property that makes this safe: driving a background tab does
    /// not involve the user's window at all, which is exactly why it works when that window has
    /// been closed and CDP is the only thing still listening.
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

        if let existing = panes.first(where: { $0.itemID == itemID && $0.id != target }) {
            workspace.updateSpace(spaceID) { $0.activePaneID = existing.id }
            omniboxText = Omnibox.displayString(for: item(itemID)?.url)
            return
        }

        // Written into the space, because the space owns the pane. Asking the window to do it would
        // be asking a different object to edit one it no longer holds.
        workspace.updateSpace(spaceID) { space in
            guard let index = space.content.firstIndex(where: { $0.id == target }) else { return }
            space.content[index].itemID = itemID
            space.activePaneID = target
        }
        omniboxText = Omnibox.displayString(for: item(itemID)?.url)
    }

    public func activate(pane paneID: PaneID) {
        guard let spaceID = activeSpace?.id else { return }
        workspace.updateSpace(spaceID) { $0.activePaneID = paneID }
        omniboxText = Omnibox.displayString(for: activeItem?.url)
    }

    /// Activates the pane a click at `point` (in **window** coordinates) landed in.
    ///
    /// Hit-tested against each pane's *engine* view rather than the SwiftUI wrapper, because that view
    /// is the thing occupying the pane — and the thing that swallows the click, which is why the
    /// `.onTapGesture` in the view never ran. See `ActivatePaneOnClick`.
    ///
    /// Returns early when the click is already in the active pane, so a normal click in the pane you
    /// are using does not churn the model — or rewrite the omnibox text — on every mouse-down.
    public func activatePane(at point: CGPoint, in window: NSWindow?) {
        // One pane means there is nothing to activate, and returning early keeps a single-pane window
        // from doing this work on every click.
        guard let window, panes.count > 1 else { return }

        for pane in panes {
            guard let view = tabsByItem[pane.itemID]?.view, view.window === window else { continue }
            // `convert(_:to: nil)` yields window coordinates with the same bottom-left origin as
            // `NSEvent.locationInWindow`, so the two are directly comparable.
            guard view.convert(view.bounds, to: nil).contains(point) else { continue }
            if pane.id != activePane?.id { activate(pane: pane.id) }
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
    public func navigate(itemID: SidebarItemID, to url: URL) {
        // Record first, so the address is durable whichever happens next. The model is what a later
        // browser creation reads, and that is why this works regardless of ordering.
        setURL(url, for: itemID)

        if let tab = tabsByItem[itemID] {
            tab.load(url)
        } else {
            ensureTab(for: itemID)?.load(url)
        }

        if itemID == activePane?.itemID {
            omniboxText = Omnibox.displayString(for: url)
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
        navigateActive(to: url)
    }

    /// Puts the address bar back to the address the active tab is *actually* showing.
    ///
    /// Chrome does this when you click away from a half-typed address, and it is not cosmetic: without
    /// it the bar keeps your abandoned typing, so the next ⌘L reads as though the page changed — the
    /// field is lying about where you are, which is the one thing an address bar must never do. It is
    /// also what Escape means while the field has focus.
    public func revertOmnibox() {
        omniboxText = Omnibox.displayString(for: activeItem?.url)
    }

    /// Whether the address bar has focus, mirrored here by the view.
    ///
    /// Focus is a view concern — a `FocusState` cannot live in an observable model — but Escape has to be
    /// decided *before* the key reaches either the menu or the page, and only the model is reachable from
    /// an event monitor. So the view mirrors its focus here and the monitor reads it.
    public var isOmniboxEditing = false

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

    // MARK: Find in page

    /// Opens the find bar and asks its field to take focus — what ⌘F performs.
    ///
    /// Focus is a request rather than a write, exactly as for the address bar: the view owns focus, and
    /// a second ⌘F while the bar is already open must still move the cursor into the field, so the
    /// counter is bumped unconditionally rather than guarded on `isFindPresented`.
    public func showFindBar() {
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

        case "cmd.preferences":
            isSettingsPresented = true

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

        // Minimize was shadowing a *working* SwiftUI item with an inert one: SwiftUI's Window menu
        // already offers it (⌘M), and our File-menu declaration comes first, so ours won the key and
        // did nothing. Implementing it is the fix that keeps the registry authoritative, and it is
        // trivially reversible.
        case "cmd.minimize":
            NSApp.keyWindow?.miniaturize(nil)

        // ⌃⌘F is deliberately absent — and this time *not* because it is trivially reversible. The
        // measured effect of `toggleFullScreen(nil)` on this window is `1 → 2 → 0` windows: it never
        // comes back, and macOS persists that state, so the breakage survives a relaunch and the app
        // opens windowless from then on. So the command is declared unimplemented (the item is drawn
        // disabled, which is honest) **and** the window is made non-fullscreenable by `FullScreenGuard`
        // in `UI` — that second half is what stops SwiftUI's *own* View-menu item, which we cannot
        // edit, from doing the same thing. See ROADMAP, "⌃⌘F".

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
                persist()
                note("Undid \(undoStack.redoName ?? "change")")
            } else {
                note("Nothing to undo")
            }

        case "cmd.redo":
            if undoStack.redo(on: &workspace) {
                persist()
                note("Redid \(undoStack.undoName ?? "change")")
            } else {
                note("Nothing to redo")
            }

        case "cmd.newSpace":
            newSpace()
        case "cmd.newIncognitoWindow":
            newPrivateSpace()
        case "cmd.nextSpace": cycleSpace(by: 1)
        case "cmd.previousSpace": cycleSpace(by: -1)

        case "cmd.toggleSidebar":
            isSidebarVisible.toggle()
            note(isSidebarVisible ? "Sidebar shown" : "Sidebar hidden")

        case "cmd.toggleToolbar":
            isToolbarVisible.toggle()
            note(isToolbarVisible ? "Toolbar shown" : "Toolbar hidden")

        case "cmd.revealCurrentTab":
            revealActiveTab()

        case "cmd.viewHistory":
            historyQuery = ""
            isHistoryPresented = true

        case "cmd.viewDownloads":
            isDownloadsPresented = true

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

    /// Flips the space **showing `itemID`** between a row and a column.
    ///
    /// This is the reason `Space.arrangement` exists now rather than with the draggable divider: a
    /// field nothing writes is dead code, and this repo deletes that class of thing rather than
    /// storing it "for later". The divider slice still owns *sizing* the split; this owns *which way*
    /// it runs.
    ///
    /// **Addressed by the item, not the active pane.** Unlike the pane verbs beside it, this one's
    /// unit is the *space* — the arrangement is the space's, so every pane flips together — which is
    /// why the target resolves to a space rather than to a pane. The sidebar only ever lists the
    /// active space's items, so this is the active space in every case today; the lookup is here so
    /// the verb's subject is the row that was clicked *by construction* rather than by the accident
    /// that only one space is ever on screen, and so a future surface that lists another space's tabs
    /// cannot toggle the wrong one. `nil` (the menu bar and palette path) falls back to the active
    /// space, which is what every non-context caller means.
    ///
    /// Deliberately **not** an undo entry, matching `cyclePaneWidth`: rearranging the view has no
    /// destructive effect, and a layout change on the undo stack would make ⌘Z undo a toggle before
    /// it undid the thing you actually did. The way back is the same command, which is always
    /// available — so nothing needs a history entry.
    ///
    /// It refuses below two panes and says why. A single pane is genuinely both a row and a column,
    /// so "toggled" would be a change no one could see; the command's `supportsSplitView` requirement
    /// already greys it out, and this guard is the backstop for a palette invocation that raced the
    /// requirement — the same two-layer posture `canClosePane` takes for the last pane.
    public func toggleSplitOrientation(inSpaceOf itemID: SidebarItemID?) {
        guard let space = (itemID.flatMap { workspace.spaceContaining(item: $0) }) ?? activeSpace,
              space.content.count > 1
        else {
            note("Split a tab first")
            return
        }
        let next = space.arrangement.toggled
        workspace.updateSpace(space.id) { $0.arrangement = next }
        persist()
        note(next.label)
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
    private func closePane(paneID: PaneID, enforcingLastPaneRule: Bool = true) {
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
        if let closing { agentTabSessions[closing] = nil }

        // The browser goes with the pane. Undo re-creates it from the stored address rather than
        // resurrecting a torn-down one, which is why `ClosePaneEdit.revert` clears the handle.
        if let itemID = closing, let tab = tabsByItem[itemID] {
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
        guard let archived = workspace.archive.last, let spaceID = activeSpace?.id else { return }
        // A private space must not adopt a tab from the archive: the restored tab would be dropped
        // on quit (private spaces are never persisted), so the archive entry would be consumed and
        // the tab lost. Refuse instead of silently destroying it.
        guard !isPrivateProfile(workspace.space(spaceID)?.profileID ?? defaultProfileID) else {
            note("Cannot restore a tab into a private space")
            return
        }
        if workspace.restoreArchived(archived.id, into: spaceID) {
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

    /// Opens (or reuses) the private space.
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

        workspace.updateWindow(windowID) { $0.activeSpaceID = spaceID }
        // The address bar has to follow, or it keeps showing the previous space's tab — which is
        // exactly the tell that nothing switched.
        omniboxText = Omnibox.displayString(for: activeItem?.url)
        persist()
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

    /// Sets one pane's width mode.
    ///
    /// Takes the pane rather than acting on the active one, because the settings overlay offers the
    /// choice for the pane you are looking at and a pane is addressable without being active.
    public func setPaneWidth(_ mode: PaneWidthMode, for paneID: PaneID) {
        guard let space = workspace.spaceContaining(pane: paneID) else { return }
        workspace.updateSpace(space.id) { space in
            guard let index = space.content.firstIndex(where: { $0.id == paneID }) else { return }
            space.content[index].widthMode = mode
        }
        persist()
        note("Pane width: \(mode.label)")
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
        guard let itemID = activePane?.itemID else { return }
        let clamped = max(-2.0, min(2.0, level))
        liveState[itemID, default: LiveTabState()].zoom = clamped
        tabsByItem[itemID]?.setZoom(clamped)
        note("Zoom \(Int((clamped + 1) * 100))%")
    }

    // MARK: Settings

    public func dismissSettings() {
        isSettingsPresented = false
    }

    /// How many rules the compiled blocklist is actually enforcing.
    ///
    /// Zero when blocking is switched off even with hosts listed, because the toggle is a master
    /// switch. A caption that claimed otherwise would be a lie about a privacy control.
    public var blockedRuleCount: Int { filterList.ruleCount }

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

    /// The single observer for a settings change.
    ///
    /// Two side effects, in this order: recompile the blocklist so the change is live, then
    /// persist it. `didSet` fires even when the assigned value is *equal*, so the equality guard
    /// stops a bound text field from rewriting the file on every keystroke that changes nothing.
    private func settingsDidChange(from previous: BrowserSettings) {
        filterList = Self.compileFilter(settings: settings)
        guard settings != previous else { return }
        saveSettings()
    }

    private func saveSettings() {
        do {
            // `update` mutates and persists in one step; there is no separate save to call.
            try settingsStore?.update(settings)
        } catch {
            // Never silent — a preference that does not persist is worse than one that fails loudly.
            note("Could not save settings: \(error)")
        }
    }

    /// Assembles the blocklist from settings.
    ///
    /// The master switch short-circuits first: with blocking off the list is empty, so the
    /// person's own host entries do not keep silently blocking after they turned the feature off.
    /// Exceptions are carried as rules rather than as a second list the matcher consults, because
    /// that is what lets them win *inside* the matcher — a separate check is something a later
    /// code path can forget to make.
    private static func compileFilter(settings: BrowserSettings) -> FilterList {
        guard settings.blocksAdsAndTrackers else { return FilterList() }
        var rules = FilterList.bundled().rules

        // Every stored host is re-validated through the same function the settings field uses.
        // The lists are ordinary JSON on disk, so a hand-edit could otherwise put `"com"` here and
        // silently turn one line into "block the entire .com TLD" — the highest-consequence way
        // this feature can be wrong, and the one a person is least likely to connect to the cause.
        rules += settings.additionalBlockedHosts.compactMap(BrowserSettings.normaliseHost).map {
            FilterRule(kind: .hostSuffix($0), isException: false)
        }
        rules += settings.allowedHosts.compactMap(BrowserSettings.normaliseHost).map {
            FilterRule(kind: .hostSuffix($0), isException: true)
        }
        return FilterList(rules: rules)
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

    /// The workspace as it may be written to disk: **private spaces are dropped**.
    ///
    /// A private space's whole promise is that its URLs do not survive the session, and the
    /// workspace file is exactly where they would survive. The agent's space is incognito too, but
    /// it is not private — it is a visible surface whose tabs are meant to be restored — so it is
    /// kept. Removing a space can leave the window's `activeSpaceID` naming it, so the persisted
    /// copy re-points at the first space that remains.
    private var persistableWorkspace: Workspace {
        let privateProfileIDs = Set(
            workspace.profiles
                .filter { $0.isIncognito && !$0.isAgentProfile }
                .map(\.id)
        )
        guard !privateProfileIDs.isEmpty else { return workspace }

        var copy = workspace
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

    private func persist() {
        guard let store else { return }
        do {
            try store.save(persistableWorkspace)
        } catch {
            // Never silent: a browser that forgets your tabs without saying so is worse than
            // one that tells you it failed.
            note("Could not save: \(error)")
        }
    }

    private func note(_ message: String) {
        statusMessage = message
    }
}

extension BrowserController: EngineTabDelegate {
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
        live.title = state.title
        live.url = state.url
        live.isLoading = state.isLoading
        live.progress = state.progress
        live.canGoBack = state.canGoBack
        live.canGoForward = state.canGoForward
        live.faviconURL = state.faviconURL
        liveState[itemID] = live

        // The ring marks a place in a DOM. A load starting replaces that DOM, so a mark left behind would be
        // pointing at nothing — the one case where no ring is more honest than a ring. This is the load-started
        // edge, not the settle edge: by the time a load settles the old mark has been wrong for a while.
        if !wasLoading, state.isLoading, agentCursor?.itemID == itemID {
            agentCursor = nil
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
            omniboxText = Omnibox.displayString(for: state.url)
        }
    }

    public func engineTab(_ tab: any EngineTab, didFail failure: EngineLoadFailure) {
        guard let itemID = itemByTab[tab.id] else { return }
        liveState[itemID, default: LiveTabState()].failure = failure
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
        openTab(url: request.url)
        return true
    }

    public func engineTab(
        _ tab: any EngineTab,
        decidePermission request: EnginePermissionRequest
    ) -> EnginePermissionDecision {
        // Nothing can answer a permission request yet, so the honest response is still `.prompt`
        // (which the backend maps to "not decided" rather than a hard denial). But doing that in
        // silence made a page that wants location or a microphone look simply broken. Saying so
        // costs one line and turns a mystery into a fact.
        note("\(request.requestingOrigin?.host() ?? "This site") asked for \(request.permission.rawValue) — crab cannot answer yet")
        return .prompt
    }

    /// Dismisses whichever overlay is open. Returns whether it closed anything.
    ///
    /// Exists so a key monitor can close an overlay no matter where the keyboard focus is — the CEF
    /// view holds first responder, so SwiftUI's own `.keyboardShortcut(.escape)` never fires, which
    /// is why Escape did nothing even though the button advertised it.
    @discardableResult
    public func dismissTopmostOverlay() -> Bool {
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
        if isDownloadsPresented { isDownloadsPresented = false; return true }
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
        guard filterList.shouldBlock(request.url) else { return .allow }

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
        settings: SettingsStore?
    ) -> BrowserController {
        // A **placeholder** identity, deliberately: `bootstrap` needs *an* id, but a real engine
        // profile can only be minted from the profile's *name*, which is a property of the model. Both
        // paths below then go through `alignProfiles`, so a fresh workspace and a loaded one take the
        // same route and exactly one engine profile exists either way — minting one here as well would
        // leave a second, unreferenced profile with its own request context and directory on disk.
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        var loadError: String?
        var isFreshStart = true

        if settings?.settings.restoreSessionOnLaunch == false {
            // Honour the setting rather than merely storing it. A switch that does nothing is
            // worse than no switch at all: it claims a behaviour the product does not have.
            loadError = "Started fresh — session restore is off in settings"
        } else if let store, let loaded = try? store.load() {
            if loaded.windows.isEmpty {
                loadError = "Saved workspace had no windows; started fresh"
            } else {
                workspace = loaded
                isFreshStart = false
            }
        }

        // Always, and that is the fix for a silent bug rather than tidiness. Ids are minted per launch
        // while the workspace persists them, so from the second launch onwards every persisted id names
        // nothing, `makeTab(profile:)` looks it up and finds `nil`, and every tab runs in the *global*
        // request context — no failure, no log, and per-profile isolation quietly absent. See
        // `alignProfiles`.
        Self.alignProfiles(&workspace, with: engine)
        // And the agent's own surface, which nothing used to create: a profile and a space for the
        // agent's tabs to live in. Order matters — after alignment, so the profile it creates is one
        // this launch's engine actually has.
        Self.ensureAgentSurface(&workspace, with: engine)

        func controller(with workspace: Workspace, windowID: WindowID, isFreshStart: Bool) -> BrowserController {
            let controller = BrowserController(
                engine: engine, workspace: workspace, windowID: windowID,
                store: store, history: history, downloads: downloads, settings: settings
            )
            controller.statusMessage = loadError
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

        return controller(with: workspace, windowID: window.id, isFreshStart: isFreshStart)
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
        with engine: any EngineApplication
    ) {
        var agentProfileID = workspace.agentProfileID
        if agentProfileID == nil {
            let fresh = engine.makeProfile(name: Self.agentProfileName, incognito: true)
            workspace.profiles.append(
                Profile(id: fresh, name: Self.agentProfileName, isIncognito: true, isAgentProfile: true)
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
    static func alignProfiles(_ workspace: inout Workspace, with engine: any EngineApplication) {
        var minted: [EngineProfileID: EngineProfileID] = [:]
        for profile in workspace.profiles {
            minted[profile.id] = engine.makeProfile(name: profile.name, incognito: profile.isIncognito)
        }
        guard !minted.isEmpty else { return }

        // `Profile.id` is a `let`, deliberately — an identity that could be reassigned in place is one
        // that can disagree with the `Space.profileID` next to it — so the value is rebuilt rather
        // than mutated.
        workspace.profiles = workspace.profiles.map { profile in
            guard let fresh = minted[profile.id] else { return profile }
            return Profile(
                id: fresh,
                name: profile.name,
                isIncognito: profile.isIncognito,
                isAgentProfile: profile.isAgentProfile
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
        // The agent opens tabs in **its own space**, and a `space_id` naming any other is refused rather
        // than honoured. That is the boundary decision 4 describes, made structural: a tab placed in the
        // user's space would be a tab in the user's *profile*, sharing their logged-in identity — which
        // is exactly what the dedicated profile exists to prevent. Honouring the argument would make the
        // profile boundary advisory, and a boundary that can be argued around is not one.
        guard let agentSpace = agentSpaceID else { throw AgentActionError.noAgentSpace }
        if let requested = spaceID, requested != agentSpace {
            throw AgentActionError.foreignSpace(requested)
        }
        let spaceID = agentSpace
        // Checked before opening, not after: `prev` diffing against a space that does not exist would
        // find the wrong item rather than fail, which is the kind of success worth refusing.
        guard let space = workspace.space(spaceID) else { throw AgentActionError.noSuchSpace(spaceID) }
        let before = Set(space.allItems.map(\.id))
        openTab(url: url, spaceID: spaceID)

        // `openTab` returns nothing, because it is a UI action and the UI does not need the id back —
        // while `Workspace.openTab` *does* return one, so the value exists and is simply dropped one
        // layer down. Recovered by diffing the space here, which is a wart: if `OpenTabEdit` ever
        // carries its id out through `UndoStack.perform`, this should use that instead of guessing.
        guard let created = workspace.space(spaceID)?.allItems.map(\.id).first(where: { !before.contains($0) }) else {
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

    public func agentNavigate(itemID: SidebarItemID, to url: URL) throws {
        try requireAgentItem(itemID)
        navigate(itemID: itemID, to: url)
    }

    public func agentCloseTab(itemID: SidebarItemID) throws {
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
        closePane(paneID: pane.id, enforcingLastPaneRule: enforcement)
    }

    // MARK: Session reclaim (§8)

    public func agentAttributeTab(_ itemID: SidebarItemID, toSession sessionID: String) {
        agentTabSessions[itemID] = sessionID
    }

    public func agentReclaimTabs(sessionID: String) {
        let itemIDs = agentTabSessions.filter { $0.value == sessionID }.map(\.key)
        for itemID in itemIDs {
            agentTabSessions[itemID] = nil
            guard let space = workspace.spaceContaining(item: itemID),
                  let pane = space.content.first(where: { $0.itemID == itemID })
            else { continue }
            // Not the person's close: the last-pane rule is about what the window shows, and an
            // agent's space is normally shown by nothing. The same close path still archives, so the
            // tab is recoverable rather than destroyed.
            closePane(paneID: pane.id, enforcingLastPaneRule: false)
        }
    }

    public func agentSetPinned(itemID: SidebarItemID, pinned: Bool) throws {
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
        try requireAgentItem(itemID)
        guard workspace.spaceContaining(item: itemID)?.tier(of: itemID) != tier else { return }
        guard move(itemID: itemID, to: tier) else { throw AgentActionError.moveFailed }
        // The summary deliberately does not name the tier: the model's spelling (`topApp`) is not the
        // tool's (`favourites`), and the controller does not know which word the caller used.
        reportAgentAction(tool: "move_tab", itemID: itemID, summary: "moved the tab")
    }

    /// Whether an item lives in the agent's **own** space — `act:tabs(own)`'s `(own)`, as a predicate.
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
        guard let agentSpace = agentSpaceID else { return false }
        return workspace.spaceContaining(item: itemID)?.id == agentSpace
    }

    /// The two-step every acting verb performs: the item must exist, and it must be the agent's.
    private func requireAgentItem(_ itemID: SidebarItemID) throws {
        guard workspace.item(itemID) != nil else { throw AgentActionError.noSuchItem(itemID) }
        guard isInAgentSpace(itemID) else { throw AgentActionError.foreignItem(itemID) }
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
        // The same scope rule as the acting verbs and the page read (SR-2): a wait is a read of a tab,
        // and a session may not read a tab it may not touch.
        guard isInAgentSpace(itemID) else { throw AgentNavigationWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentNavigationWaitError.notATab(itemID) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while live(itemID).isLoading, clock.now < deadline {
            // Yields the main actor, so the engine's callbacks can run and actually settle the load.
            try? await Task.sleep(for: .milliseconds(25))
        }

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
        guard let item = workspace.item(itemID) else { throw AgentWaitError.noSuchItem(itemID) }
        // The same scope rule as the acting verbs and the page read (SR-2): a wait is an observation of a
        // tab, and a session may not observe a tab it may not touch.
        guard isInAgentSpace(itemID) else { throw AgentWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentWaitError.notATab(itemID) }
        // A tab with no browser is refused, not given one: the same decision the page reads make, because
        // this capability does not include making the browser fetch anything. There is genuinely nothing to
        // ask until a person or a `navigate` has displayed it.
        guard let tab = tabsByItem[itemID] else { throw AgentWaitError.noBrowser(itemID) }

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
            if let report = await tab.requestSelectorMatch(selector: selector, timeout: budget) {
                if report.match.invalid { throw AgentWaitError.invalidSelector(selector) }
                let at = Date()
                last = (report.match, at)
                if report.match.found {
                    return Self.selectorObservation(itemID: itemID, selector: selector, match: report.match,
                                                    pageAnswered: true, at: at, timedOut: false)
                }
            }
            if clock.now >= deadline { break }
            // Yields the main actor, so the page can render the thing being waited for.
            try? await Task.sleep(for: .milliseconds(25))
        }

        // One final probe, so the evidence describes the state at the deadline rather than the last state
        // seen before it. Bounded by a fraction of a second, because the caller's budget has already run.
        if let report = await tab.requestSelectorMatch(selector: selector, timeout: .milliseconds(250)) {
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
        guard isInAgentSpace(itemID) else { throw AgentWaitError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentWaitError.notATab(itemID) }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while Self.loadState(of: live(itemID)) != state, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }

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
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        // Same scope rule as the acting verbs: `read:page` is bound to a profile, so the user's tab
        // is off limits to a read exactly as it is to a navigate. Checked before the item's *kind*,
        // because "not yours" is the more useful answer for a foreign item whatever it is.
        guard isInAgentSpace(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        // An easel, a note or a document has no page and never will. Distinguished from "no browser"
        // because it is a different fact with a different response: stop asking, versus give it one.
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }

        guard let page = await tab.requestPageText(maxBytes: maxBytes, timeout: timeout) else {
            throw AgentPageReadError.timedOut(itemID)
        }

        return AgentPageText(
            text: page.text,
            isTruncated: page.isTruncated,
            // The *engine's* title, not `displayTitle` — that one prefers a person's rename, which is
            // app state. A caller reading a page wants what the page calls itself.
            title: live(itemID).title,
            url: item.url?.absoluteString ?? live(itemID).url?.absoluteString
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
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        guard isInAgentSpace(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }

        guard let dom = await tab.requestDistilledDOM(maxNodes: maxNodes, timeout: timeout) else {
            throw AgentPageReadError.timedOut(itemID)
        }

        return AgentDistilledPage(
            title: dom.title,
            lang: dom.lang,
            url: dom.url,
            headings: dom.headings,
            links: dom.links,
            nodeCount: dom.nodeCount,
            isTruncated: dom.isTruncated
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
        guard let item = workspace.item(itemID) else { throw AgentPageReadError.noSuchItem(itemID) }
        guard isInAgentSpace(itemID) else { throw AgentPageReadError.foreignItem(itemID) }
        guard case .tab = item.content else { throw AgentPageReadError.notAPage(itemID) }
        guard let tab = tabsByItem[itemID] else { throw AgentPageReadError.noBrowser(itemID) }

        guard let handles = await tab.requestElementHandles(maxHandles: maxHandles, timeout: timeout) else {
            throw AgentPageReadError.timedOut(itemID)
        }

        return AgentPageElements(elements: handles.elements, isTruncated: handles.isTruncated)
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

    /// Clicks the element a handle addresses.
    ///
    /// **The box is re-derived immediately before the click**, never taken from the read that handed out
    /// the handle: the page may have scrolled or re-laid-out in between, so re-deriving is the correctness
    /// step rather than an optimisation. The result carries the point that was clicked, so a mis-click is
    /// diagnosable from the answer instead of mysterious.
    public func agentClick(itemID: SidebarItemID, handle: String, clickCount: Int) async throws -> AgentPageClick {
        let tab = try agentActableTab(itemID)
        let element = try await reDeriveBox(tab: tab, itemID: itemID, handle: handle)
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

    /// Types `text` into the element a handle addresses, one character at a time.
    ///
    /// Focus is taken by clicking the element's re-derived box before anything is typed, because a key is
    /// delivered to whatever the window's first responder is and an unfocused page drops it. Each character
    /// of `text` then becomes **one key-down, carrying that character, and one key-up** — which is a real
    /// keystroke's shape, and the shape the backend can actually deliver: a key press and the text it
    /// inserts are a single event in AppKit, so there is no separate character event to send (see
    /// ``EngineKeyEvent``). Sending one, as this verb used to, was a call that asked a backend for a phase
    /// the platform does not have.
    /// The count actually sent is carried back, and the limits of the character-carrying path are
    /// documented on ``AgentPageActing`` rather than enforced here.
    public func agentTypeText(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping {
        let tab = try agentActableTab(itemID)
        let element = try await reDeriveBox(tab: tab, itemID: itemID, handle: handle)
        let point = Self.centre(of: element.box)
        tab.sendClick(at: point, clickCount: 1)

        var sent = 0
        for character in text {
            // Non-ASCII is sent as characters too — the limit is documented, not enforced by dropping or
            // folding what the caller asked to type, which would be the silent mangling to avoid. The
            // **platform** key code is derived from the character so the key-down names a real key instead
            // of 0; see `nativeKeyCode(for:)`. There is no DOM key code alongside it: the delivered
            // `NSEvent` has no field for one, and Chromium derives the DOM key from the platform code (see
            // ``EngineKeyEvent``).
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
    private func agentActableTab(_ itemID: SidebarItemID) throws -> any EngineTab {
        guard let item = workspace.item(itemID) else { throw AgentPageActionError.noSuchItem(itemID) }
        guard isInAgentSpace(itemID) else { throw AgentPageActionError.foreignItem(itemID) }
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
        guard let report = await tab.requestElementBox(handle: handle, timeout: Self.agentPageActionTimeout) else {
            throw AgentPageActionError.timedOut(itemID)
        }
        guard let element = report.slot.element else { throw AgentPageActionError.noSuchHandle(handle) }
        return element
    }

    /// The centre of a box: the point a click is aimed at.
    private static func centre(of box: EngineElementHandles.Box) -> EnginePoint {
        EnginePoint(x: box.x + box.width / 2, y: box.y + box.height / 2)
    }
}
