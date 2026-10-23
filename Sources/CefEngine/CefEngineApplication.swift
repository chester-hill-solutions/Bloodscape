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
        // CEF profiles are request contexts: `persistent` gives isolated on-disk storage,
        // `incognito` is ephemeral. That isolation is what makes an agent's dedicated profile
        // (locked decision 4) a real boundary rather than a label.
        //
        // The on-disk **directory** name is prefixed so our profiles cannot collide with Chromium's own
        // names inside a user-data directory (`Default`, `Profile 1`, …), and path separators are
        // replaced for the reason CefSwift sanitises them too — a name must not escape `Profiles/`.
        //
        // That prefix is a guard for a case that does not currently work, and it is **not** the cause of
        // the failure: measured the other way round first, and wrongly — renaming away from `Default`
        // *looked* like it removed CEF's `Cannot create profile at path …` line, but that reading was
        // taken before any page had loaded, so nothing had tried to create the context yet. The line
        // names this prefixed path too. See `ARCHITECTURE.md` §1 for what is actually in force.
        let directory = "crab-" + name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        profiles[id] = incognito ? CefProfile.incognito() : CefProfile.persistent(name: directory)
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
        return cef
    }
}
