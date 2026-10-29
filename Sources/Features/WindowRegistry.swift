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
    public let history: HistoryStore
    public let downloads: DownloadStore
    public let settings: SettingsStore?
    public let conversationStore: ConversationStore?
    public let commandUsageStore: CommandUsageStore?
    public let pageSessionStore: PageSessionStore?
    public let diagnostics: DiagnosticsService?

    public private(set) var controllers: [WindowID: BrowserController] = [:]
    public private(set) var keyWindowID: WindowID?
    /// Test seam: a registry test supplies a no-op instead of creating AppKit windows.
    @ObservationIgnored public var windowPresenter: ((BrowserController) -> Void)?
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
        diagnostics: DiagnosticsService? = nil
    ) {
        self.document = document
        self.engine = engine
        self.store = store
        self.history = history
        self.downloads = downloads
        self.settings = settings
        self.conversationStore = conversationStore
        self.commandUsageStore = commandUsageStore
        self.pageSessionStore = pageSessionStore
        self.diagnostics = diagnostics
    }

    public var keyController: BrowserController? {
        keyWindowID.flatMap { controllers[$0] }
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
        let windowID = controller.windowID
        controller.hostWindowCloseRequest = { [weak self] in _ = self?.closeWindow(windowID) }
    }

    /// Creates a window with one **empty space in the same profile** as the key window, per DEC-5.
    @discardableResult
    public func newWindow() -> BrowserController? {
        let profileID = keyController?.activeSpace?.profileID
            ?? document.workspace.defaultProfileID
        guard let profileID else { return nil }

        var workspace = document.workspace
        let space = Space(title: Self.newSpaceTitle(in: workspace), profileID: profileID)
        let window = Window(spaces: [space])
        workspace.windows.append(window)
        document.workspace = workspace

        let controller = BrowserController(
            engine: engine, document: document, windowID: window.id,
            store: store, history: history, downloads: downloads, settings: settings,
            conversationStore: conversationStore, commandUsageStore: commandUsageStore,
            pageSessionStore: pageSessionStore, diagnostics: diagnostics
        )
        controllers[window.id] = controller
        keyWindowID = window.id
        wire(controller)
        if let windowPresenter { windowPresenter(controller) } else { presentWindow(for: controller) }
        controller.persistNow()
        return controller
    }

    /// Presents a controller's window. The first window is SwiftUI's `WindowGroup`; every later
    /// window is an AppKit window owned here so its close can remove the model window too.
    public func presentWindow(for controller: BrowserController) {
        guard windows[controller.windowID] == nil else {
            windows[controller.windowID]?.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CrabScape"
        let root = BrowserRootView(controller: controller)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                controller.personTurns.flushSavedConversations()
            }
            .onDisappear { controller.personTurns.flushSavedConversations() }
        window.contentView = NSHostingView(rootView: root)
        let coordinator = WindowCloseCoordinator(registry: self, windowID: controller.windowID)
        window.delegate = coordinator
        coordinators[controller.windowID] = coordinator
        windows[controller.windowID] = window
        window.center()
        window.makeKeyAndOrderFront(nil)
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

    /// Creates controllers and windows for every model window that is not the SwiftUI first window.
    /// Called once after launch, so a two-window session restores as two windows.
    public func restoreAdditionalWindows() {
        for window in document.workspace.windows where controllers[window.id] == nil {
            let controller = BrowserController(
                engine: engine, document: document, windowID: window.id,
                store: store, history: history, downloads: downloads, settings: settings,
                conversationStore: conversationStore, commandUsageStore: commandUsageStore,
                pageSessionStore: pageSessionStore, diagnostics: diagnostics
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
        registry?.requestClose(windowID)
        return false
    }
}
