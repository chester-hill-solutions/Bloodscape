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
            .development(
                remoteDebugging: resolvedRemoteDebugging,
                persistSessionCookies: persistSessionCookiesRequested
            )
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

    /// Whether the persisted setting asks the engine to keep cookies and sessions across launches.
    ///
    /// Read here rather than through the controller for the same reason CDP is: CEF is configured
    /// **before** `init()` runs, so the engine is up before there is a controller to ask. Defaults
    /// to `true` for a settings file that predates the key — a browser that forgets logins is not
    /// one a person can use daily.
    @MainActor private static var persistSessionCookiesRequested: Bool {
        SettingsStore.load(from: supportDirectory.appendingPathComponent("settings.json"))
            .settings.persistSessionCookies
    }

    /// Whether the tier-2 agent HTTP listener runs: the environment asked for it, or the persisted
    /// setting did. Off unless asked for, and fail-closed on an unrecognised value — see
    /// `AgentHTTPOptIn`, which makes the same two promises CDP's opt-in makes.
    @MainActor static var resolvedAgentHTTP: Bool {
        AgentHTTPOptIn.enabled(settingsEnabled: agentHTTPRequestedInSettings)
    }

    /// A token supplied by the environment, for a shell driving the surface. `nil` in the product
    /// path, where a token is minted and shown once.
    @MainActor static var agentHTTPTokenOverride: String? {
        AgentHTTPOptIn.tokenOverride()
    }

    @MainActor private static var agentHTTPRequestedInSettings: Bool {
        SettingsStore.load(from: supportDirectory.appendingPathComponent("settings.json"))
            .settings.agentHTTPEnabled
    }

    /// The bundle's version, for the launch line. A log that cannot say which build produced it is
    /// not a log a support engineer can act on.
    @MainActor private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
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
        // A disabled CDP endpoint leaves no file. Remove one a previous launch wrote, so a client
        // keyed on `DevToolsActivePort` cannot find a dead port: `agent-surface.json` already says
        // `cdpPort: 0`, and this closes the other discovery path the docs name.
        if Self.resolvedRemoteDebugging == .disabled {
            AgentSurfaceDiscovery.removeDevToolsActivePort(cacheDirectory: Self.supportDirectory)
        }

        Engine.install(CefBackend.makeApplication(), identifier: CefBackend.identifier)

        let support = Self.supportDirectory

        let built = BrowserController.make(
            engine: Engine.application,
            store: WorkspaceStore(url: support.appendingPathComponent("workspace.json")),
            history: HistoryStore.load(from: support.appendingPathComponent("history.json")),
            downloads: DownloadStore.load(from: support.appendingPathComponent("downloads.json")),
            settings: SettingsStore.load(from: support.appendingPathComponent("settings.json")),
            conversationStore: ConversationStore(url: support.appendingPathComponent("conversations.json")),
            commandUsageStore: CommandUsageStore(url: support.appendingPathComponent("command-usage.json"))
        )
        controller = built

        // The launch line says what the app is and which optional surfaces came up. Counts and
        // booleans only: the workspace also holds page-authored titles and URLs, and none of them
        // belong in a log.
        AppLog.launch.notice("launch version=\(Self.appVersion, privacy: .public) cdp=\(Self.resolvedRemoteDebugging != .disabled, privacy: .public) agentHTTP=\(Self.resolvedAgentHTTP, privacy: .public) windows=\(built.workspace.windows.count, privacy: .public) profiles=\(built.workspace.profiles.count, privacy: .public)")

        #if DEBUG
        // Demo scaffolding: no effect unless CRAB_DEMO_SCENE is set. Deferred until the window is on
        // screen — splitting panes before the first layout re-hosts browsers that have not been sized.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            await built.prepareDemoScene()
        }
        #endif

        // The read-only tools answer from the same state the UI shows, so they come up after the
        // controller exists. `built` is captured rather than `self`, because `self` is not fully
        // initialised until `agentSurface` is assigned.
        let host = AgentSurfaceHost(
            configuration: .init(
                supportDirectory: support,
                // With CDP off there is no port to wait for, and CEF writes nothing — so waiting would
                // delay the *socket* path by the full timeout, making the MCP surface undiscoverable
                // for twenty seconds for no reason at all.
                waitForCDPPort: Self.resolvedRemoteDebugging != .disabled,
                // Tier 2 is off unless asked for, by the environment or by the setting — the same
                // fail-closed rule as CDP, because it is the same kind of decision (a port every
                // local process can reach).
                agentHTTPEnabled: Self.resolvedAgentHTTP,
                agentHTTPToken: Self.agentHTTPTokenOverride
            ),
            stateProvider: {
                AgentSurfaceState(
                    workspace: built.workspace,
                    history: built.history,
                    downloads: built.downloads,
                    activeWindowID: built.windowID,
                    expandedPaneID: built.expandedPaneID
                )
            },
            // The controller is the agent's hands as well as its eyes. Passing it here is what makes
            // an agent's `close_tab` the same call as the menu's ⌘W, rather than a second mutation
            // path that would drift from it.
            actionPerformer: built,
            // And its *page* reader, which is a separate seam because it is a separate kind of act:
            // it asks the page rather than the model, rather than reading the model's projection.
            pageReader: built,
            // And its *page actor* — clicks and typing. A second page seam because a page action changes
            // no browser state and so is not a controller mutation: it reaches the engine tab directly,
            // behind the same per-profile scope the reads enforce.
            pageActor: built,
            // And the navigation observer — still the way to wait inside one call, now that a
            // connected stdio session receives events on its own socket.
            navigationObserver: built,
            // The live-engine half of `get_tab`: loading, history availability, zoom and mute are
            // knowable only from the engine, and only for a tab that has a browser.
            tabObserver: built
        )
        agentSurface = host

        // The controller announces browser-level changes to the surface (`AGENT-SURFACE.md` §5) — the
        // other direction of the same seam, so an agent can *wait* for a navigation rather than poll.
        // Set here, after the host exists, because the host needs the controller for its tools.
        built.eventReporter = host

        // And the person's half: the surface reports what an agent is doing, and what it is asking the
        // person, into the app's activity model (`AGENT-SURFACE.md` §13). The reference is **weak** —
        // the controller owns the host — so this is a one-way report, never a cycle.
        host.activityReporter = built

        // The chrome reaches the listener through `BaseKit`'s protocol rather than through this
        // type: `AgentSurface` is a leaf (§9), so the window must not be able to name it.
        built.attachAgentSurface(host)

        // Started on the next main-queue turn, not inline. `start()` binds a socket that accepts
        // immediately, and a tool call reads main-actor state with a `sync` hop — so accepting
        // before the run loop is draining could block a fast client on a main thread still inside
        // `init`. One turn of the queue removes that window entirely.
        DispatchQueue.main.async { host.start() }
        #if DEBUG
        FullScreenSmoke.startIfRequested(controller: built, supportDirectory: support)
        CooperationSmoke.startIfRequested(controller: built, supportDirectory: support)
        PaneWorkspaceSmoke.startIfRequested(controller: built, supportDirectory: support)
        HillClimbCapture.startIfRequested(controller: built, supportDirectory: support)
        #endif
    }

    var body: some Scene {
        WindowGroup("CrabScape") {
            BrowserRootView(controller: controller)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    controller.personTurns.flushSavedConversations()
                }
                .onDisappear { controller.personTurns.flushSavedConversations() }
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

        // The agent's presence outside the window. A second scene rather than a floating panel, so
        // macOS owns its placement and it survives the window being closed or minimised.
        AgentMenuBarExtra(controller: controller)
    }
}

extension CrabMain {
    /// Where everything this app persists lives: workspace, cache, settings, discovery files.
    ///
    /// The definition lives in `BaseKit.SupportDirectory` — so that `crab-mcp`, which has no
    /// composition root, resolves the *same* directory, and so the `CRAB_SUPPORT_DIR` override for a
    /// risky verification launch relocates the app and its client together. This is a computed alias
    /// rather than a second copy, because two copies of a path literal is how they stop agreeing (the
    /// CEF configuration and the controller must agree about it).
    /// `nonisolated` because the CEF configuration is built before the app is running: it is read by
    /// `CrabMain.cefConfiguration` from a nonisolated context, and the path has nothing actor-bound
    /// about it.
    nonisolated static var supportDirectory: URL { SupportDirectory.resolved }
}

extension EngineConfiguration {
    /// Whether this is a distribution build. Only `release.sh` sets the flag; it is what enables
    /// CEF's renderer sandbox.
    private static var isDistributionBuild: Bool {
        Bundle.main.object(forInfoDictionaryKey: "CrabDistribution") as? Bool == true
    }

    /// Whether the engine should use the system keychain instead of CEF's mock one.
    ///
    /// Read from an explicit `CrabSystemKeychain` key — written by `bundle.sh` when it signs with a
    /// real identity — and falling back to the distribution flag so release builds keep the
    /// behaviour they had before the two concerns were separated.
    private static var usesSystemKeychain: Bool {
        if let explicit = Bundle.main.object(forInfoDictionaryKey: "CrabSystemKeychain") as? Bool {
            return explicit
        }
        return isDistributionBuild
    }

    /// Development defaults for the M0–M3 build.
    ///
    /// `remoteDebugging` is a parameter with no default rather than a hard-coded `.ephemeral`: the
    /// decision belongs to the opt-in, and a default here would be one more place for it to drift
    /// back on without anyone asking.
    static func development(
        remoteDebugging: RemoteDebugging,
        persistSessionCookies: Bool
    ) -> EngineConfiguration {
        let support = CrabMain.supportDirectory

        return EngineConfiguration(
            // Off unless asked for. When it *is* asked for it is ephemeral — never 9222, because a
            // fixed port is "whoever gets there first" and on this machine a real Chrome held
            // 127.0.0.1:9222 while crab held [::1]:9222, so a client pointed at IPv4 drove Chrome.
            remoteDebugging: remoteDebugging,
            cacheRoot: support,
            // On by default: a daily browser has to remember logins. The private space uses an
            // in-memory profile regardless, so this only governs the ordinary profile.
            persistSessionCookies: persistSessionCookies,
            // Ad-hoc signed development builds cannot use the renderer sandbox. That is a property of
            // distribution, and only `release.sh` sets `CrabDistribution` — see SIGNING.md.
            sandboxEnabled: isDistributionBuild,
            // Keychain use is a *separate* question from distribution, and conflating the two kept
            // the real keychain off long after a stable identity existed. A development bundle signed
            // with a valid certificate can use the system keychain perfectly well; it simply is not
            // a distribution build. `bundle.sh` writes `CrabSystemKeychain` when it signs with an
            // identity, and leaves it unset for ad-hoc builds, where CEF's mock keychain is the only
            // thing that does not block launch behind a modal prompt.
            credentialStorage: usesSystemKeychain ? .systemKeychain : .ephemeral,
            // What servers see.
            //
            // CEF's `user_agent_product` does not *append* to Chromium's product token — it
            // **replaces** it (`cef_types.h`, `user_agent_product`). Setting it to "CrabScape/0.1"
            // therefore drops `Chrome/<version>` from the User-Agent entirely, so the browser
            // announces itself as an unknown engine: UA-sniffing sites misfire and bot defenses
            // challenge a perfectly human session. Measured: the header read
            //   ... AppleWebKit/537.36 (KHTML, like Gecko) CrabScape/0.1 Safari/537.36
            // with no Chrome version anywhere.
            //
            // So the default is Chromium's own token — the exact UA a real Chrome sends. The
            // product name leaves the machine only when explicitly asked for, which is still the
            // honest option for anyone who wants it:
            //   CRAB_USER_AGENT_PRODUCT=CrabScape/0.1
            userAgentProduct: ProcessInfo.processInfo.environment["CRAB_USER_AGENT_PRODUCT"]
        )
    }
}
