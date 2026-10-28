import AppKit
import Foundation

/// Engine-agnostic launch configuration.
public struct EngineConfiguration: Sendable {
    /// How (or whether) the DevTools Protocol endpoint is exposed.
    ///
    /// **Loopback only, and that is not negotiable.** CDP is unauthenticated by design, so it is
    /// not a security boundary and must never face a network (`AGENT-SURFACE.md` §7, "The second
    /// port nobody remembers").
    ///
    /// A *fixed* port is the wrong default for a browser, and this project has the scar to prove
    /// it: on a normal dev machine a real Chrome held `127.0.0.1:9222` (IPv4) while crab held
    /// `[::1]:9222` (IPv6). Both binds succeeded, so a client pointed at IPv4 silently drove Chrome
    /// and every conclusion drawn from it was about the wrong browser. Asking for a specific port
    /// means "whoever gets there first", which is not a thing to build a contract on.
    public enum RemoteDebugging: Sendable, Equatable {
        case disabled
        /// Let the engine choose, then read the choice back from the file it publishes
        /// (`AgentSurfaceDiscovery.DevToolsActivePort`). No probe-to-bind race, no ambiguity about
        /// which address family won.
        case ephemeral
        /// A specific port. For tests, and for tooling that cannot read a file.
        case fixed(Int)

        /// Whether CDP was actually **asked for**, from an explicit opt-in. Off is the default, and
        /// that default is the whole point.
        ///
        /// CDP is unauthenticated by design and **cannot be made otherwise**: `remote_debugging_port`
        /// is process-wide, DevTools targets span every request context, and the protocol has no
        /// authentication mechanism at all. So its only real boundary is "was it switched on".
        ///
        /// That matters because the alternative default was measured, not theorised. With CDP on and
        /// the port published to a discoverable file, an uninvited local process found it, read a
        /// logged-in Google session and wrote to a live document — with no grant, no capability check
        /// and no profile escalation. Locked decision 4 ("the agent gets a dedicated profile") held
        /// for the MCP surface and could not hold here, because in-process CDP has no profile scope.
        ///
        /// Turning this off does **not** make the browser undrivable: the MCP surface remains, and it
        /// is the authorized path because it is granted per session. The change is that the default
        /// drivable path becomes the authorized one.
        ///
        /// Fails closed: an unrecognised value leaves it off, because a typo must never be the thing
        /// that exposes a session.
        public static func optedIn(
            environment: [String: String] = ProcessInfo.processInfo.environment,
            settingsEnabled: Bool = false,
            variable: String = "CRAB_CDP"
        ) -> RemoteDebugging {
            guard let raw = environment[variable]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
                !raw.isEmpty
            else {
                return settingsEnabled ? .ephemeral : .disabled
            }
            switch raw {
            case "0", "off", "no", "false": return .disabled
            case "1", "on", "yes", "true", "ephemeral": return .ephemeral
            default:
                // A plausible port selects a fixed one. CEF accepts 1024–65535 and treats 0 as
                // "disabled", so anything outside that range is not a port request.
                if let port = Int(raw), (1024...65535).contains(port) { return .fixed(port) }
                return .disabled
            }
        }
    }
    public var remoteDebugging: RemoteDebugging = .disabled

    /// Root for profile storage (cookies, cache, localStorage).
    public var cacheRoot: URL?

    /// Whether profile storage survives relaunch.
    public var persistSessionCookies: Bool

    /// How cookies and other credentials are encrypted at rest.
    public enum CredentialStorage: String, Sendable {
        /// Chrome-like: a key stored in the user's login keychain. Requires a **stable signing
        /// identity** — with ad-hoc signing the ACL can never match the next build, so macOS
        /// re-prompts on every rebuild. That prompt is modal and drawn by `securityd`, so it
        /// blocks launch until someone clicks it. See SIGNING.md.
        case systemKeychain

        /// A fixed mock key, no keychain access, no prompt. Correct for development, CI and
        /// kiosks. The at-rest encryption is *decorative*, so never use this for a profile
        /// holding real logins.
        case ephemeral
    }

    /// Engine-level renderer sandbox. Off for ad-hoc signed development builds; see SIGNING.md.
    public var sandboxEnabled: Bool

    public var credentialStorage: CredentialStorage

    public var userAgentProduct: String?
    public var locale: String?
    public var logFile: URL?

    public init(
        remoteDebugging: RemoteDebugging = .disabled,
        cacheRoot: URL? = nil,
        persistSessionCookies: Bool = false,
        sandboxEnabled: Bool = false,
        credentialStorage: CredentialStorage = .systemKeychain,
        userAgentProduct: String? = nil,
        locale: String? = nil,
        logFile: URL? = nil
    ) {
        self.remoteDebugging = remoteDebugging
        self.cacheRoot = cacheRoot
        self.persistSessionCookies = persistSessionCookies
        self.sandboxEnabled = sandboxEnabled
        self.credentialStorage = credentialStorage
        self.userAgentProduct = userAgentProduct
        self.locale = locale
        self.logFile = logFile
    }
}

/// The engine, as the product sees it.
@MainActor
public protocol EngineApplication: AnyObject {
    /// Creates a browsing profile. Incognito profiles are ephemeral; named profiles persist
    /// under the configured cache root and are isolated from each other — that isolation is
    /// what makes the agent's dedicated profile (locked decision 4) meaningful rather than
    /// cosmetic.
    func makeProfile(name: String, incognito: Bool) -> EngineProfileID

    /// Creates a tab in `container`.
    ///
    /// - Important: windowed Chromium requires `container` to already be attached to a window.
    ///   Call this from `viewDidMoveToWindow`, never from an initialiser — the engine will
    ///   otherwise create a browser that never paints.
    func makeTab(
        in container: NSView,
        bounds: CGRect,
        profile: EngineProfileID,
        initialURL: URL?
    ) -> any EngineTab

    func shutdown()
}

/// A backend implementation. Exactly one is chosen, in the composition root.
///
/// Note there is deliberately **no `bootstrap`**: engine *initialisation* cannot live behind
/// this protocol. CEF requires its own `NSApplication` subclass installed before anything
/// touches `NSApp`, which forces the ordering into the process entry point. So the composition
/// root initialises the engine and then calls ``makeApplication()`` — see `CrabApp/CrabMain.swift`.
@MainActor
public protocol EngineBackend {
    static var identifier: String { get }
    static func makeApplication() -> any EngineApplication
}

/// The installed engine.
///
/// A single main-actor slot, rather than threading an `EngineApplication` through every view:
/// the engine is process-global (CEF can only be initialised once per process), so pretending
/// otherwise would be a lie that costs constructor noise everywhere.
@MainActor
public enum Engine {
    private static var installed: (any EngineApplication)?
    private static var backendName = "none"

    public static var isReady: Bool { installed != nil }

    /// Which backend is installed, for display and diagnostics. The engine choice is allowed to
    /// be visible *here* — it is a fact about the process — but nothing should branch on it.
    public static var backendIdentifier: String { backendName }

    public static var application: any EngineApplication {
        guard let installed else {
            fatalError(
                """
                Engine used before bootstrap. The composition root must install a backend \
                before any view requests a tab. See CrabApp/CrabMain.swift.
                """
            )
        }
        return installed
    }

    public static func install(_ application: any EngineApplication, identifier: String) {
        installed = application
        backendName = identifier
    }
}
