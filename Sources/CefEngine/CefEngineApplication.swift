import AppKit
import CefKit
import EngineBridge

/// CEF-backed ``EngineApplication``.
///
/// Owns profile identity mapping and tab creation. Deliberately thin — anything that isn't
/// strictly "talk to CEF" belongs above the seam.
@MainActor
public final class CefEngineApplication: EngineApplication {
    private var profiles: [EngineProfileID: CefProfile] = [:]

    /// Nothing to install, and that is now the honest description rather than an omission.
    ///
    /// This initialiser used to register CefSwift's JS bridge function, because the bridge injects its
    /// shim into a page when that page finishes loading and only while at least one function is
    /// registered — so registration had to precede the first browser or the shim would never appear.
    /// The bridge turned out to be **unusable for our tabs**: it registers its scheme handler against
    /// the global request context (`CefRuntime.swift:222`) while our tabs use a per-profile
    /// `cef_request_context_t` (`CefProfile.swift:128`), and CEF does not lend a global factory to a
    /// custom context. Measured both ways in one run — the same fetch returns 200 from a global-context
    /// page and `TypeError: Failed to fetch` from a tab of ours; the full record is in
    /// `CefPageTextRelay`.
    ///
    /// The replacement channel is the page's console, which needs no registration and has no ordering
    /// requirement to get wrong. That is one of the reasons it is the better mechanism.
    public init() {}

    public func makeProfile(name: String, incognito: Bool) -> EngineProfileID {
        let id = EngineProfileID.mint()
        if incognito {
            profiles[id] = CefProfile.incognito()
        } else if name == "Agent" {
            profiles[id] = CefProfile.persistent(name: "crab-agent")
        } else if name == "Default" {
            // The original profile keeps the runtime's global storage. That is deliberate: changing
            // it would strand every existing cookie and login on upgrade.
            profiles[id] = CefProfile.default
        } else {
            // Every other named profile gets its own on-disk request context. The name passed here is
            // the profile's stable `storageID`, not its display name, so a rename cannot move its
            // cookies to a different directory.
            profiles[id] = CefProfile.persistent(name: name)
        }
        return id
    }

    public func makeTab(
        in container: NSView,
        bounds: CGRect,
        profile: EngineProfileID,
        initialURL: URL?
    ) -> any EngineTab {
        return CefEngineTab(
            container: container,
            bounds: bounds,
            profile: profiles[profile],
            profileID: profile,
            initialURL: initialURL ?? URL(string: "about:blank")!
        )
    }

    public func shutdown() {
        CefRuntime.shared.shutdown()
    }
}

/// Namespace for the CEF backend: the one place the product chooses an engine.
public enum CefBackend: EngineBackend {
    public static var identifier: String { "cef" }

    public static func makeApplication() -> any EngineApplication {
        CefEngineApplication()
    }

    /// Translates our engine-neutral configuration into CEF's.
    ///
    /// Returns a CEF type by necessity, so only the composition root may call it — which is
    /// exactly where the engine choice is allowed to be visible.
    public static func makeCefConfiguration(_ configuration: EngineConfiguration) -> CefConfiguration {
        var cef = CefConfiguration.default

        // Loopback only. CDP is unauthenticated by design (AGENT-SURFACE.md §7), so this port
        // must never be reachable off-box.
        //
        // Ephemeral is reached through the command-line *switch*, not the settings field. CEF's own
        // header is explicit that the struct field takes 1024–65535 to enable a fixed port, while
        // `0` **via the switch** selects an ephemeral one and publishes it to
        // `<cache-dir>/DevToolsActivePort`. So the field stays unset and the switch does the work.
        switch configuration.remoteDebugging {
        case .disabled:
            cef.remoteDebuggingPort = nil
        case .ephemeral:
            cef.remoteDebuggingPort = nil
            cef.extraCommandLineSwitches["remote-debugging-port"] = "0"
        case .fixed(let port):
            cef.remoteDebuggingPort = port
        }

        cef.rootCachePath = configuration.cacheRoot
        if let root = configuration.cacheRoot {
            cef.cachePath = root.appendingPathComponent("cache", isDirectory: true)
        }
        cef.persistSessionCookies = configuration.persistSessionCookies

        // `noSandbox` is inverted relative to our flag so the product-facing name reads the way
        // a person would say it.
        cef.noSandbox = !configuration.sandboxEnabled

        // Without a stable signing identity the real keychain produces a *modal* prompt that
        // blocks launch, because the ad-hoc ACL can never match the next rebuild. Development
        // builds therefore use the mock key; production (with a real identity) uses the
        // keychain, Chrome-style.
        switch configuration.credentialStorage {
        case .systemKeychain: cef.safeStorage = .keychain
        case .ephemeral: cef.safeStorage = .mockKeychain
        }

        cef.userAgentProduct = configuration.userAgentProduct
        cef.locale = configuration.locale
        cef.logFile = configuration.logFile
        // The Chrome runtime handles an HTTP auth challenge with Chrome's own login bubble and
        // never calls `CefRequestHandler::GetAuthCredentials` (chromiumembedded/cef#3603). This
        // browser draws the prompt itself so the person-owned `http_auth` surface exists at all;
        // the switch only disables Chrome's competing prompt, not the request.
        // A valueless switch is `.some(nil)`; assigning `nil` to this dictionary would remove the
        // key instead of storing it (the value itself is optional).
        cef.extraCommandLineSwitches.updateValue(nil, forKey: "disable-chrome-login-prompt")
        return cef
    }
}
