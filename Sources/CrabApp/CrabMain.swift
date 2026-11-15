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
/// Multi-window needs one AppKit fact the SwiftUI default gets wrong: closing the last *scene*
/// window must not quit while an AppKit-owned window is still open. The registry decides when the
/// last window is really gone and calls `NSApp.terminate` itself.
@MainActor
final class CrabAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct CrabMain: CefSwiftApp {
    @NSApplicationDelegateAdaptor(CrabAppDelegate.self) private var appDelegate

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
    /// to `false` for a settings file that predates the key; an explicit saved opt-in is preserved.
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

    /// `CRAB_AGENT_CATALOGUE=slim` opts this launch into the reduced catalogue.
    ///
    /// Only the exact value selects it. A typo must not silently change what every agent is offered,
    /// so anything else — including an empty value — is the full profile, which is also the default
    /// and the surface this project has always had. It is launch-wide rather than per session because
    /// the stdio server is built once per connection with its list fixed at accept: a per-session
    /// switch that could not reach that list would be a promise the transport cannot keep.
    static var resolvedCatalogueProfile: ToolCatalog.CatalogueProfile {
        .resolve(environment: ProcessInfo.processInfo.environment["CRAB_AGENT_CATALOGUE"])
    }

    /// Test-only: `CRAB_AGENT_UPLOAD=1` pre-grants `upload:file` for the real-browser gate, which
    /// has no person to approve `request_permission`. The variable does nothing in a release build:
    /// the branch is compiled out, so the shipped grant still needs the person's approval.
    static var debugUploadGrantRequested: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["CRAB_AGENT_UPLOAD"] == "1"
        #else
        false
        #endif
    }

    /// The bundle's version, for the launch line. A log that cannot say which build produced it is
    /// not a log a support engineer can act on.
    @MainActor private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    /// The bundle's build number. A support archive names both the marketing version and the build,
    /// because two builds can share a version during development.
    @MainActor private static var buildVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }

    /// Built in `init()`, *not* as a property default.
    ///
    /// The controller reaches the engine, which traps if no backend is installed. A
    /// stored-property default is evaluated before the init body runs, so it would trap before
    /// `Engine.install` had a chance to execute. Assigning in the body is the fix.
    private let controller: BrowserController

    /// The one object that knows which controller is key. The menu bar is a projection of this rather
    /// than of the first window's controller: closing the first window must not leave the menu bar
    /// pointing at a controller that no longer owns a window.
    private let registry: WindowRegistry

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
        let settingsStore = SettingsStore.load(from: support.appendingPathComponent("settings.json"))
        let diagnostics: DiagnosticsService
        if let directory = ProcessInfo.processInfo.environment["CRAB_DIAGNOSTICS_DIR"] {
            diagnostics = DiagnosticsService(
                supportDirectory: support,
                downloadsDirectory: URL(fileURLWithPath: directory, isDirectory: true)
            )
        } else {
            diagnostics = DiagnosticsService(supportDirectory: support)
        }

        // Crash collection is opt-in and local. The marker must be written before the first
        // window, so a crash during launch is still attributable to this build.
        if settingsStore.settings.crashReportsEnabled {
            // Collect first: the marker still names the **previous** launch, so an OS report
            // written by that crash is newer than it. Beginning the new session before collecting
            // would move the cutoff past the crash we are trying to find.
            try? diagnostics.collectPendingCrashReports()
            try? diagnostics.beginCrashSession(
                appVersion: Self.appVersion, build: Self.buildVersion
            )
        }

        let workspaceStore = WorkspaceStore(url: support.appendingPathComponent("workspace.json"))
        let history = HistoryStore.load(from: support.appendingPathComponent("history.json"))
        let bookmarks = BookmarkStore.load(from: support.appendingPathComponent("bookmarks.json"))
        let feedback = AgentFeedbackStore.load(from: support.appendingPathComponent("agent-feedback.json"))
        let downloads = DownloadStore.load(from: support.appendingPathComponent("downloads.json"))
        let conversations = ConversationStore(url: support.appendingPathComponent("conversations.json"))
        let usage = CommandUsageStore(url: support.appendingPathComponent("command-usage.json"))
        let pageSessions = PageSessionStore(url: support.appendingPathComponent("page-sessions.json"))
        // One activity model for the whole app: one surface, one session registry. The controllers
        // share it so a session is known to the window that owns its tab, not only to the first one.
        let agentActivity = AgentActivityModel()
        // One history, download and settings source for every window. The values are structs, so
        // passing them to each controller would give each its own copy; the boxes are the owner.
        let sharedHistory = SharedHistory(history)
        let sharedDownloads = SharedDownloads(downloads)
        let sharedSettings = SharedSettings(store: settingsStore)
        let sharedBookmarks = SharedBookmarks(bookmarks)
        let sharedFeedback = SharedFeedback(feedback)
        let built = BrowserController.make(
            engine: Engine.application,
            store: workspaceStore,
            history: history,
            downloads: downloads,
            settings: settingsStore,
            conversationStore: conversations,
            commandUsageStore: usage,
            pageSessionStore: pageSessions,
            diagnostics: diagnostics,
            agentActivity: agentActivity,
            sharedHistory: sharedHistory,
            sharedDownloads: sharedDownloads,
            sharedSettings: sharedSettings,
            sharedBookmarks: sharedBookmarks,
            sharedFeedback: sharedFeedback
        )
        // DEC-5 shape 1: one shared document, one controller per window. Every window is AppKit-owned
        // by the registry; SwiftUI provides only the menu bar and Settings.
        let registry = WindowRegistry(
            document: built.document, engine: Engine.application,
            store: workspaceStore, history: history, downloads: downloads,
            settings: settingsStore, conversationStore: conversations,
            commandUsageStore: usage, pageSessionStore: pageSessions, diagnostics: diagnostics,
            agentActivity: agentActivity, sharedHistory: sharedHistory,
            sharedDownloads: sharedDownloads, sharedSettings: sharedSettings,
            sharedBookmarks: sharedBookmarks, sharedFeedback: sharedFeedback
        )
        registry.register(built)
        controller = built
        self.registry = registry

        // Wire the AppleScript surface into the registry so `open URL` can drive navigation.
        // Installed once here so the bridge is live before the run loop drains.
        AppleScriptBridge.installScriptingBridge(registry: registry)

        // The launch line says what the app is and which optional surfaces came up. Counts and
        // booleans only: the workspace also holds page-authored titles and URLs, and none of them
        // belong in a log.
        AppLog.launch.notice("launch version=\(Self.appVersion, privacy: .public) cdp=\(Self.resolvedRemoteDebugging != .disabled, privacy: .public) agentHTTP=\(Self.resolvedAgentHTTP, privacy: .public) windows=\(built.workspace.windows.count, privacy: .public) profiles=\(built.workspace.profiles.count, privacy: .public)")

        #if DEBUG
        // Diagnostics smoke hooks: no effect unless the named variable is set. They live beside the
        // demo scene because both are capture/test scaffolding, not product paths.
        if ProcessInfo.processInfo.environment["CRAB_CLOSE_SECOND_WINDOW"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2_000))
                registry.restoreAdditionalWindows()
                if let second = registry.controllers.keys.first(where: { $0 != built.windowID }) {
                    _ = registry.closeWindow(second)
                }
            }
        }
        if ProcessInfo.processInfo.environment["CRAB_NEW_WINDOW"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                _ = registry.newWindow()
            }
        }
        // Live check for the update installer: stage and (optionally) install a locally built
        // archive, so the signature/version/replace path is exercised against a real signed bundle.
        // It never downloads — the network half is covered by the digest tests and a real feed.
        if let archivePath = ProcessInfo.processInfo.environment["CRAB_UPDATE_SMOKE_ARCHIVE"] {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1_500))
                let appURL = Bundle.main.bundleURL
                let team = UpdateSignature.teamIdentifier(ofAppAt: appURL)
                let installer = UpdateInstaller(
                    currentAppURL: appURL, currentVersion: Self.appVersion,
                    expectedBundleIdentifier: Bundle.main.bundleIdentifier ?? "",
                    expectedTeamIdentifier: team
                )
                do {
                    let staged = try installer.stage(
                        UpdateArchive(
                            fileURL: URL(fileURLWithPath: archivePath),
                            sha256: "", byteCount: 0
                        )
                    )
                    print("UPDATE-STAGE version=\(staged.version) team=\(team ?? "none")")
                    if ProcessInfo.processInfo.environment["CRAB_UPDATE_SMOKE_INSTALL"] == "1" {
                        try installer.install(staged)
                        print("UPDATE-INSTALLED version=\(staged.version) at=\(appURL.lastPathComponent)")
                        if ProcessInfo.processInfo.environment["CRAB_UPDATE_SMOKE_RELAUNCH"] == "1" {
                            registry.keyController?.scheduleRelaunchForUpdate()
                        }
                    } else {
                        staged.discard()
                    }
                } catch {
                    print("UPDATE-REFUSED \(error)")
                }
            }
        }
        // Live check for the feed half: run the real `checkForUpdates` against whatever feed the
        // bundle carries (bundle.sh injects CRAB_UPDATE_FEED_URL) and print what the panel would say.
        // No UI read is needed, which is what makes this usable while the screen is locked.
        if ProcessInfo.processInfo.environment["CRAB_UPDATE_CHECK_SMOKE"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1_500))
                guard let controller = registry.keyController else { return }
                controller.checkForUpdates()
                for _ in 0..<120 where controller.isCheckingUpdates {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                print("UPDATE-CHECK status=\(controller.updateStatus) "
                    + "version=\(controller.availableRelease?.version ?? "none")")
            }
        }
        // Live check for the download half: fetch a real HTTPS URL. The default digest is wrong, so
        // the refusal path is the default; setting CRAB_UPDATE_DOWNLOAD_SMOKE_SHA256 exercises the
        // accepting path against deterministic bytes.
        if let urlString = ProcessInfo.processInfo.environment["CRAB_UPDATE_DOWNLOAD_SMOKE_URL"],
           let url = URL(string: urlString) {
            Task { @MainActor in
                let digest = ProcessInfo.processInfo.environment["CRAB_UPDATE_DOWNLOAD_SMOKE_SHA256"]
                    ?? String(repeating: "0", count: 64)
                do {
                    let release = try BrowserRelease(
                        version: "9.9.9", downloadURL: url, sha256: digest
                    )
                    let archive = try await UpdateDownloader().download(release)
                    print("DOWNLOAD-ACCEPTED bytes=\(archive.byteCount) sha256=\(archive.sha256)")
                    archive.discard()
                } catch {
                    print("DOWNLOAD-REFUSED \(error)")
                }
            }
        }
        // Live check for E12: a little window is visible to `list_windows` and to the person, but it
        // is not in the saved workspace. The print is the evidence; nothing reads it in production.
        if ProcessInfo.processInfo.environment["CRAB_NEW_LITTLE_WINDOW"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                guard let little = registry.newLittleWindow() else { return }
                let mode = little.window?.mode.rawValue ?? "none"
                let size = little.hostWindow?.contentLayoutRect.size
                    ?? WindowRegistry.littleWindowSize
                print("LITTLE-WINDOW mode=\(mode) size=\(Int(size.width))x\(Int(size.height)) "
                    + "sidebar=\(little.isSidebarVisible) windows=\(registry.controllers.count)")
            }
        }
        if ProcessInfo.processInfo.environment["CRAB_CLOSE_FIRST_WINDOW"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2_500))
                _ = registry.closeWindow(built.windowID)
            }
        }
        // Proves the production composition root passes **one** settings source to every window: the
        // second window changes a value, the first reads it. The unit tests cover the same rule; this
        // is the live check that the boxes are wired, not merely constructible.
        if ProcessInfo.processInfo.environment["CRAB_SHARED_STORES_SMOKE"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2_000))
                _ = registry.newWindow()
                guard let second = registry.controllers.values.first(where: { $0.windowID != built.windowID })
                else {
                    FileHandle.standardError.write(Data("SHARED-STORES no second window\n".utf8))
                    return
                }
                let before = second.settings.blocksAdsAndTrackers
                second.settings.blocksAdsAndTrackers = !before
                let observed = built.settings.blocksAdsAndTrackers
                FileHandle.standardError.write(Data(
                    "SHARED-STORES settings second=\(!before) first=\(observed) shared=\(observed == !before)\n".utf8
                ))
                second.settings.blocksAdsAndTrackers = before
            }
        }
        if ProcessInfo.processInfo.environment["CRAB_EXPORT_DIAGNOSTICS"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                await built.exportDiagnostics()
            }
        }
        if ProcessInfo.processInfo.environment["CRAB_FORCE_CRASH"] == "1" {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(800))
                fatalError("forced crash for diagnostics smoke")
            }
        }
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
                remoteDebuggingEnabled: Self.resolvedRemoteDebugging != .disabled,
                // Tier 2 is off unless asked for, by the environment or by the setting — the same
                // fail-closed rule as CDP, because it is the same kind of decision (a port every
                // local process can reach).
                agentHTTPEnabled: Self.resolvedAgentHTTP,
                agentHTTPToken: Self.agentHTTPTokenOverride,
                appVersion: Self.appVersion,
                buildVersion: Self.buildVersion,
                // Named so a stale-bundle warning can say *which* `.app` is stale; several
                // development bundles share one identifier and `open`ing another just activates
                // the running one (`FIELD-NOTES-16.md` §8).
                bundlePath: Bundle.main.bundlePath,
                catalogueProfile: Self.resolvedCatalogueProfile,
                debugUploadGrant: Self.debugUploadGrantRequested,
                // The idle lease (WS-U2): off unless `CRAB_IDLE_TIMEOUT` names seconds.
                idleTimeout: AgentSurfaceHost.Configuration.idleTimeout(
                    from: ProcessInfo.processInfo.environment
                ),
                notificationRelayBindingsURL: support.appendingPathComponent("notification-relay.json")
            ),
            stateProvider: {
                let key = registry.keyWindowID ?? built.windowID
                let keyController = registry.controller(for: key) ?? built
                return AgentSurfaceState(
                    workspace: registry.document.workspace,
                    history: keyController.history,
                    downloads: keyController.downloads,
                    activeWindowID: key,
                    expandedPaneID: keyController.expandedPaneID
                )
            },
            // The **registry**, not the first controller, is the agent's hands as well as its eyes.
            // The workspace is shared, so an item the agent can see may live in any window; the
            // registry is the only object that resolves item → window → controller, and forwarding
            // through it keeps every call on the controller that owns the tab. Passing `built` here
            // made a tab in the second window answer `noBrowser`/`foreignItem`.
            actionPerformer: registry,
            // And its *page* reader, which is a separate seam because it is a separate kind of act:
            // it asks the page rather than the model, rather than reading the model's projection.
            pageReader: registry,
            // And its *page actor* — clicks and typing. A second page seam because a page action changes
            // no browser state and so is not a controller mutation: it reaches the engine tab directly,
            // behind the same per-profile scope the reads enforce.
            pageActor: registry,
            // And the navigation observer — still the way to wait inside one call, now that a
            // connected stdio session receives events on its own socket.
            navigationObserver: registry,
            // The live-engine half of `get_tab`: loading, history availability, zoom and mute are
            // knowable only from the engine, and only for a tab that has a browser.
            tabObserver: registry
        )
        agentSurface = host

        // The controller announces browser-level changes to the surface (`AGENT-SURFACE.md` §5) — the
        // other direction of the same seam, so an agent can *wait* for a navigation rather than poll.
        // Every window reports through the registry, not only the first one built.
        registry.attachAgentEventReporter(host)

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
        // Restore every model window beyond the first one. The workspace is the source of
        // truth; the registry is what turns a second `Window` into a second live controller.
        DispatchQueue.main.async {
            registry.presentWindow(for: built)
            registry.restoreAdditionalWindows()
        }
        #if DEBUG
        FullScreenSmoke.startIfRequested(controller: built, supportDirectory: support)
        CooperationSmoke.startIfRequested(controller: built, supportDirectory: support)
        PaneWorkspaceSmoke.startIfRequested(controller: built, supportDirectory: support)
        HillClimbCapture.startIfRequested(controller: built, supportDirectory: support)
        DownloadSmoke.startIfRequested(controller: built, supportDirectory: support)
        #endif
    }

    var body: some Scene {
        // **No `WindowGroup`.** A SwiftUI scene window owns the app's lifecycle: closing it quits
        // even when an AppKit-owned window is still open, which is exactly wrong for multi-window.
        // The registry owns every window; SwiftUI is kept for the menu bar and Settings only.
        Settings {
            EmptyView()
        }
        // The menu bar is a projection of the command registry. Nothing here names a command.
        // It resolves through the window registry for the same reason the agent menu does: the app
        // menu outlives any one window, so its context and actions follow the live key window.
        .commands {
            CommandMenuBar(
                registry: controller.registry,
                context: registry.commandContext,
                perform: { registry.perform($0) }
            )
        }

        // The agent's presence outside the window. A second scene rather than a floating panel, so
        // macOS owns its placement and it survives the window being closed or minimised.
        AgentMenuBarExtra(registry: registry)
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
