import AgentSurface
import AppKit
import BaseKit
import CefEngine
import CefSwiftUI
import EngineBridge
import Features
import SwiftUI
import UI

/// Composition root — the **only** target allowed to choose an engine.
///
/// It conforms to `CefSwiftApp` rather than `SwiftUI.App` because CEF must install its own
/// `NSApplication` subclass before anything touches `NSApp`. `CefSwiftApp.main()` does exactly
/// that, then initialises the runtime, then hands off to SwiftUI. That ordering cannot be
/// hidden behind `EngineBridge` without pretending otherwise — which is precisely why
/// `EngineBackend` has no `bootstrap`.
///
/// Ordering in practice: `main()` installs `CEFApplication` → initialises CEF with
/// ``cefConfiguration`` → launches SwiftUI → SwiftUI runs `init()` (where the engine is
/// installed and the controller is built) → views are built.
@main
struct CrabMain: CefSwiftApp {
    @MainActor static var cefConfiguration: CefConfiguration {
        CefBackend.makeCefConfiguration(
            .development(remoteDebugging: resolvedRemoteDebugging)
        )
    }

    /// Resolved once, so the engine configuration and the agent surface cannot disagree about whether
    /// CDP is on — a disagreement shows up as a client waiting twenty seconds for a file that is
    /// never going to be written.
    @MainActor static var resolvedRemoteDebugging: EngineConfiguration.RemoteDebugging {
        .optedIn(settingsEnabled: cdpRequestedInSettings)
    }

    /// Whether the persisted setting asks for CDP. Read directly here rather than through the
    /// controller, because CEF is configured **before** `init()` runs — the engine is up before
    /// there is a controller to ask.
    @MainActor private static var cdpRequestedInSettings: Bool {
        SettingsStore.load(from: supportDirectory.appendingPathComponent("settings.json"))
            .settings.remoteDebuggingEnabled
    }

    /// Built in `init()`, *not* as a property default.
    ///
    /// The controller reaches the engine, which traps if no backend is installed. A
    /// stored-property default is evaluated before the init body runs, so it would trap before
    /// `Engine.install` had a chance to execute. Assigning in the body is the fix.
    private let controller: BrowserController

    /// The tier-1 agent surface. Held so it outlives `init` — a released listener stops listening.
    private let agentSurface: AgentSurfaceHost?

    init() {
        Engine.install(CefBackend.makeApplication(), identifier: CefBackend.identifier)

        let support = Self.supportDirectory

        let built = BrowserController.make(
            engine: Engine.application,
            store: WorkspaceStore(url: support.appendingPathComponent("workspace.json")),
            history: HistoryStore.load(from: support.appendingPathComponent("history.json")),
            downloads: DownloadStore.load(from: support.appendingPathComponent("downloads.json")),
            settings: SettingsStore.load(from: support.appendingPathComponent("settings.json"))
        )
        controller = built

        // The read-only tools answer from the same state the UI shows, so they come up after the
        // controller exists. `built` is captured rather than `self`, because `self` is not fully
        // initialised until `agentSurface` is assigned.
        let host = AgentSurfaceHost(
            configuration: .init(
                supportDirectory: support,
                // With CDP off there is no port to wait for, and CEF writes nothing — so waiting would
                // delay the *socket* path by the full timeout, making the MCP surface undiscoverable
                // for twenty seconds for no reason at all.
                waitForCDPPort: Self.resolvedRemoteDebugging != .disabled
            ),
            stateProvider: {
                AgentSurfaceState(
                    workspace: built.workspace,
                    history: built.history,
                    downloads: built.downloads,
                    activeWindowID: built.windowID
                )
            }
        )
        agentSurface = host

        // Started on the next main-queue turn, not inline. `start()` binds a socket that accepts
        // immediately, and a tool call reads main-actor state with a `sync` hop — so accepting
        // before the run loop is draining could block a fast client on a main thread still inside
        // `init`. One turn of the queue removes that window entirely.
        DispatchQueue.main.async { host.start() }
    }

    var body: some Scene {
        WindowGroup("crab") {
            BrowserRootView(controller: controller)
        }
        // Explicit: a stack of CEF views reports no intrinsic size, so `.frame(minWidth:)` alone
        // leaves the window at macOS's tiny default (observed: 320×144).
        .defaultSize(width: 1280, height: 800)
        // The menu bar is a projection of the command registry. Nothing here names a command.
        .commands {
            CommandMenuBar(
                registry: controller.registry,
                context: controller.commandContext,
                perform: { controller.perform($0) }
            )
        }
    }
}

extension CrabMain {
    /// Where everything this app persists lives: workspace, cache, settings, discovery files. One
    /// definition, because the CEF configuration and the controller must agree about it and two
    /// copies of a path literal is how they stop agreeing.
    /// `nonisolated` because the CEF configuration is built before the app is running: it is read by
    /// `CrabMain.cefConfiguration` from a nonisolated context, and the path has nothing actor-bound
    /// about it.
    nonisolated static var supportDirectory: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("crab-browser", isDirectory: true)
    }
}

extension EngineConfiguration {
    /// Development defaults for the M0–M3 build.
    ///
    /// `remoteDebugging` is a parameter with no default rather than a hard-coded `.ephemeral`: the
    /// decision belongs to the opt-in, and a default here would be one more place for it to drift
    /// back on without anyone asking.
    static func development(remoteDebugging: RemoteDebugging) -> EngineConfiguration {
        let support = CrabMain.supportDirectory

        return EngineConfiguration(
            // Off unless asked for. When it *is* asked for it is ephemeral — never 9222, because a
            // fixed port is "whoever gets there first" and on this machine a real Chrome held
            // 127.0.0.1:9222 while crab held [::1]:9222, so a client pointed at IPv4 drove Chrome.
            remoteDebugging: remoteDebugging,
            cacheRoot: support,
            persistSessionCookies: false,
            // Ad-hoc signed development builds cannot use the sandbox, and cannot use the real
            // keychain without a modal prompt blocking launch. Both are consequences of the
            // missing signing identity — see SIGNING.md.
            sandboxEnabled: false,
            credentialStorage: .ephemeral,
            userAgentProduct: "crab-browser/0.1"
        )
    }
}
