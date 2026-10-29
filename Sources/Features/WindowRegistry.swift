import AppKit
import BaseKit
import EngineBridge
import SwiftUI

/// One process-wide owner for the windows, over one shared `WorkspaceDocument`.
///
/// The controller is per window; the workspace is not. This is DEC-5 shape 1: a tab added in one
/// window exists in the other, one save path owns the document, and the agent surface still has one
/// socket and one policy. The registry is the only place that knows which controller is key.
@MainActor
@Observable
public final class WindowRegistry {
    public let document: WorkspaceDocument
    public let engine: any EngineApplication
    public let store: WorkspaceStore?
    /// One history, download and settings source for every window.
    ///
    /// The values behind them are value types, so handing the same value to each controller gave
    /// each its own copy and a change in one window never reached the other. These boxes are the
    /// single owner; a controller's properties read and write through them.
    public let historyStore: SharedHistory
    public let downloadsStore: SharedDownloads
    public let settingsStore: SharedSettings
    public let conversationStore: ConversationStore?
    public let commandUsageStore: CommandUsageStore?
    public let pageSessionStore: PageSessionStore?
    public let diagnostics: DiagnosticsService?
    /// One activity model for every window: there is one agent surface, so there is one session
    /// registry and one pending-question list. The controllers share it rather than each holding a
    /// copy, which is what lets a page session selected for a tab in the second window pass the
    /// session check on the controller that owns the tab.
    public let agentActivity: AgentActivityModel

    public private(set) var controllers: [WindowID: BrowserController] = [:]
    public private(set) var keyWindowID: WindowID?
    /// Test seam: a registry test supplies a no-op instead of creating AppKit windows.
    @ObservationIgnored public var windowPresenter: ((BrowserController) -> Void)?
    /// The surface's event sink, shared by every window's controller.
    ///
    /// Before this, only the first controller reported navigations, so an agent waiting on a tab in a
    /// second window saw nothing. The reporter is set once by the composition root; `wire` attaches it
    /// to every controller the registry creates, including the ones made later.
    @ObservationIgnored public var agentEventReporter: (any AgentEventReporting)?
    private var windows: [WindowID: NSWindow] = [:]
    private var coordinators: [WindowID: WindowCloseCoordinator] = [:]

    public init(
        document: WorkspaceDocument,
        engine: any EngineApplication,
        store: WorkspaceStore? = nil,
        history: HistoryStore,
        downloads: DownloadStore,
        settings: SettingsStore? = nil,
        conversationStore: ConversationStore? = nil,
        commandUsageStore: CommandUsageStore? = nil,
        pageSessionStore: PageSessionStore? = nil,
        diagnostics: DiagnosticsService? = nil,
        agentActivity: AgentActivityModel,
        sharedHistory: SharedHistory? = nil,
        sharedDownloads: SharedDownloads? = nil,
        sharedSettings: SharedSettings? = nil
    ) {
        self.document = document
        self.engine = engine
        self.store = store
        self.historyStore = sharedHistory ?? SharedHistory(history)
        self.downloadsStore = sharedDownloads ?? SharedDownloads(downloads)
        self.settingsStore = sharedSettings ?? SharedSettings(store: settings)
        self.conversationStore = conversationStore
        self.commandUsageStore = commandUsageStore
        self.pageSessionStore = pageSessionStore
        self.diagnostics = diagnostics
        self.agentActivity = agentActivity
    }

    public var keyController: BrowserController? {
        keyWindowID.flatMap { controllers[$0] }
    }

    /// The controller the app-level surfaces (the menu bar) act on: the key window's, or the last
    /// live one when the key window is being torn down. Never a controller that has already left.
    public var activeController: BrowserController? {
        keyController ?? controllers.values.first
    }

    /// The command context of the window the person is looking at, so menu enablement follows the key
    /// window rather than whichever window happened to be built first.
    public var commandContext: CommandContext {
        activeController?.commandContext ?? CommandContext()
    }

    public var activeItem: SidebarItem? { activeController?.activeItem }

    public func isAgentDriven(_ itemID: SidebarItemID) -> Bool {
        activeController?.isAgentDriven(itemID) ?? false
    }

    public var isAgentPaused: Bool { activeController?.cooperation.isPaused ?? false }

    /// Dispatches a menu command to the live key controller — one command path, whichever window is
    /// in front. A menu item invoked while the last window is closing is a no-op, not a crash.
    public func perform(_ command: CommandID) {
        activeController?.perform(command)
    }

    /// Brings the key window forward. Used by the menu bar's "Show CrabScape", which must not pick an
    /// arbitrary window: the person means the one they were last in.
    public func showKeyWindow() {
        NSApp.activate(ignoringOtherApps: true)
        (keyController ?? activeController)?.hostWindow?.makeKeyAndOrderFront(nil)
    }

    public func controller(for windowID: WindowID) -> BrowserController? {
        controllers[windowID]
    }

    public func activate(_ windowID: WindowID) {
        guard controllers[windowID] != nil else { return }
        keyWindowID = windowID
        windows[windowID]?.makeKeyAndOrderFront(nil)
    }

    /// Registers a controller built by the composition root (the first window).
    public func register(_ controller: BrowserController) {
        controllers[controller.windowID] = controller
        keyWindowID = controller.windowID
        wire(controller)
    }

    private func wire(_ controller: BrowserController) {
        controller.windowCreator = { [weak self] in _ = self?.newWindow() }
        controller.eventReporter = agentEventReporter
        let windowID = controller.windowID
        controller.hostWindowCloseRequest = { [weak self] in _ = self?.closeWindow(windowID) }
    }

    /// Gives the surface one event sink for **every** window, not just the first one built.
    public func attachAgentEventReporter(_ reporter: any AgentEventReporting) {
        agentEventReporter = reporter
        for controller in controllers.values {
            controller.eventReporter = reporter
        }
    }

    /// Creates a window with one **empty space in the same profile** as the key window, per DEC-5.
    @discardableResult
    public func newWindow() -> BrowserController? {
        let profileID = keyController?.activeSpace?.profileID
            ?? document.workspace.defaultProfileID
        guard let profileID else { return nil }

        var workspace = document.workspace
        let space = Space(title: Self.newSpaceTitle(in: workspace), profileID: profileID)
        var spaces = [space]
        // Every window owns an agent space, so the agent's `open_tab` has somewhere of its own to go
        // in the window it opens into. `ensureAgentSurface` runs only at launch, so a window created
        // now has to get one here — from the profile that already exists, never a second one.
        if let agentProfileID = workspace.agentProfileID,
           !spaces.contains(where: { $0.profileID == agentProfileID }) {
            spaces.append(Space(title: BrowserController.agentSpaceTitle, profileID: agentProfileID))
        }
        let window = Window(spaces: spaces)
        workspace.windows.append(window)
        document.workspace = workspace

        let controller = BrowserController(
            engine: engine, document: document, windowID: window.id,
            store: store, conversationStore: conversationStore, commandUsageStore: commandUsageStore,
            pageSessionStore: pageSessionStore, diagnostics: diagnostics,
            agentActivity: agentActivity, sharedHistory: historyStore,
            sharedDownloads: downloadsStore, sharedSettings: settingsStore
        )
        controllers[window.id] = controller
        keyWindowID = window.id
        wire(controller)
        if let windowPresenter { windowPresenter(controller) } else { presentWindow(for: controller) }
        controller.persistNow()
        return controller
    }

    /// Presents a controller's window. Every window is an AppKit window owned here, so its close can
    /// remove the model window too; SwiftUI provides only the menu bar and Settings.
    public func presentWindow(for controller: BrowserController) {
        guard windows[controller.windowID] == nil else {
            windows[controller.windowID]?.makeKeyAndOrderFront(nil)
            return
        }
        let window = makeWindow(for: controller)
        windows[controller.windowID] = window
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// Builds the window and its close coordinator **without** showing it.
    ///
    /// Split from `presentWindow` so a test can assert the close policy (and the crash it fixed)
    /// without flashing a window during the suite.
    func makeWindow(for controller: BrowserController) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CrabScape"
        // The registry owns every window strongly and releases it when the controller goes. AppKit's
        // historical "release on close" must not also release it: that double release crashed inside
        // the engine's view teardown (`EXC_BAD_ACCESS` from an autorelease-pool pop) whenever a
        // window with a live browser was closed while another window remained. Measured, not guessed.
        window.isReleasedWhenClosed = false
        let root = BrowserRootView(controller: controller)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                controller.personTurns.flushSavedConversations()
            }
            .onDisappear { controller.personTurns.flushSavedConversations() }
        window.contentView = NSHostingView(rootView: root)
        let coordinator = WindowCloseCoordinator(registry: self, windowID: controller.windowID)
        window.delegate = coordinator
        coordinators[controller.windowID] = coordinator
        return window
    }

    /// A person closed a window. The controller archives its tabs and removes the window from the
    /// shared document; the registry then releases the AppKit window. The last window quits.
    @discardableResult
    public func closeWindow(
        _ windowID: WindowID,
        terminate: () -> Void = { NSApp.terminate(nil) }
    ) -> Bool {
        guard let controller = controllers[windowID] else { return false }
        coordinators[windowID]?.allowsProgrammaticClose = true
        let outcome = controller.closeWindow(terminate: terminate)
        guard outcome == .closed(windowID) else {
            coordinators[windowID]?.allowsProgrammaticClose = false
            return false
        }
        controllers[windowID] = nil
        windows[windowID]?.close()
        windows[windowID] = nil
        coordinators[windowID] = nil
        if keyWindowID == windowID { keyWindowID = controllers.keys.first }
        return true
    }

    /// Creates controllers and windows for every model window that is not the first window.
    /// Called once after launch, so a two-window session restores as two windows.
    public func restoreAdditionalWindows() {
        for window in document.workspace.windows where controllers[window.id] == nil {
            let controller = BrowserController(
                engine: engine, document: document, windowID: window.id,
                store: store, conversationStore: conversationStore, commandUsageStore: commandUsageStore,
                pageSessionStore: pageSessionStore, diagnostics: diagnostics,
                agentActivity: agentActivity, sharedHistory: historyStore,
                sharedDownloads: downloadsStore, sharedSettings: settingsStore
            )
            controllers[window.id] = controller
            wire(controller)
            presentWindow(for: controller)
        }
    }

    /// Called by the AppKit delegate before a person's close.
    func requestClose(_ windowID: WindowID) {
        _ = closeWindow(windowID)
    }

    private static func newSpaceTitle(in workspace: Workspace) -> String {
        let used = workspace.windows.flatMap { $0.spaces.map(\.title) }
        var index = 1
        while used.contains("Space \(index)") { index += 1 }
        return "Space \(index)"
    }
}

/// The close button asks the registry, so a person's close is the same path as `cmd.closeWindow`.
@MainActor
private final class WindowCloseCoordinator: NSObject, NSWindowDelegate {
    weak var registry: WindowRegistry?
    let windowID: WindowID
    /// Set only while the registry itself is closing the window; without it, the controller's
    /// `hostWindow?.close()` would re-enter `windowShouldClose` forever.
    var allowsProgrammaticClose = false

    init(registry: WindowRegistry, windowID: WindowID) {
        self.registry = registry
        self.windowID = windowID
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowsProgrammaticClose { return true }
        // **Deferred, not inline.** Closing the window from inside `windowShouldClose` re-enters
        // AppKit while it is still asking whether the close may proceed, and tears the CEF view down
        // underneath that question — measured as a SIGSEGV inside Chromium Embedded Framework when a
        // second window was open. Returning `false` and doing the real close on the next main-queue
        // turn keeps AppKit's close query and the teardown in separate turns.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.registry?.requestClose(self.windowID)
            }
        }
        return false
    }
}
