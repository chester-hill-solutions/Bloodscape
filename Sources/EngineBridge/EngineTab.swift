import AppKit
import Foundation

/// A page open in a live engine.
///
/// Note what is *not* here: no CEF types, no `CefBrowser`, no runtime-style concepts. The only
/// non-`Foundation` type crossing the seam is `NSView`, and AppKit is deliberately allowed —
/// the seam exists to keep the *engine* swappable (`ARCHITECTURE.md` §1), not to be
/// platform-agnostic.
@MainActor
public protocol EngineTab: AnyObject, Identifiable {
    var id: EngineTabID { get }
    var profileID: EngineProfileID { get }
    var state: EngineNavigationState { get }
    var delegate: (any EngineTabDelegate)? { get set }

    /// The view the engine renders into.
    ///
    /// Callers may only add it to a hierarchy and size it. They must not assume its class, or
    /// who created it — the engine may hand back a child view it manages itself.
    var view: NSView { get }

    func load(_ url: URL)
    func reload(ignoringCache: Bool)
    func stopLoading()
    func goBack()
    func goForward()
    func setZoom(_ level: Double)
    func toggleDevTools()

    /// Fire-and-forget script execution.
    ///
    /// Deliberately *not* `async -> String?`: the underlying kit exposes no completion form, so
    /// a returning variant would silently yield nil and every caller would have to distrust it.
    /// Result-returning evaluation goes through CDP until the JS bridge lands — see
    /// `AGENT-SURFACE.md` §3 on why evaluation is the last resort anyway.
    func evaluateJavaScript(_ script: String)

    func close()
}

/// A request from a page to open something new (`target=_blank`, `window.open`, ⌘-click).
public struct EngineNewTabRequest: Sendable, Equatable {
    public enum Disposition: String, Sendable, Codable {
        case foregroundTab
        case backgroundTab
        case newWindow
    }

    public var url: URL?
    public var disposition: Disposition
    public var isUserInitiated: Bool

    public init(url: URL?, disposition: Disposition, isUserInitiated: Bool = true) {
        self.url = url
        self.disposition = disposition
        self.isUserInitiated = isUserInitiated
    }
}

/// Engine → product callbacks.
///
/// Every requirement has a default, so a feature only implements what it cares about. The
/// defaults are chosen to be *safe*: unknown permissions prompt rather than silently grant.
@MainActor
public protocol EngineTabDelegate: AnyObject {
    func engineTab(_ tab: any EngineTab, didUpdate state: EngineNavigationState)
    func engineTab(_ tab: any EngineTab, didFail failure: EngineLoadFailure)
    func engineTabDidClose(_ tab: any EngineTab)
    func engineTab(_ tab: any EngineTab, didRequestNewTab request: EngineNewTabRequest) -> Bool
    func engineTab(_ tab: any EngineTab, decidePermission request: EnginePermissionRequest) -> EnginePermissionDecision
    /// Asked before a navigation starts — top-level **or** sub-frame.
    func engineTab(_ tab: any EngineTab, decideNavigation request: EngineNavigationRequest) -> EngineNavigationDecision
    /// Asked before anything is written to disk.
    func engineTab(_ tab: any EngineTab, decideDownload download: EngineDownload) -> EngineDownloadDecision
    /// Progress, completion and cancellation for a download already allowed.
    func engineTab(_ tab: any EngineTab, didUpdateDownload download: EngineDownload)
}

extension EngineTabDelegate {
    public func engineTab(_ tab: any EngineTab, didUpdate state: EngineNavigationState) {}
    public func engineTab(_ tab: any EngineTab, didFail failure: EngineLoadFailure) {}
    public func engineTabDidClose(_ tab: any EngineTab) {}

    /// Default: honour popups as new tabs. A browser that silently swallows `target=_blank`
    /// looks broken, and the window layer can still refuse.
    public func engineTab(_ tab: any EngineTab, didRequestNewTab request: EngineNewTabRequest) -> Bool { true }

    /// Default: never auto-grant. Fail safe.
    public func engineTab(_ tab: any EngineTab, decidePermission request: EnginePermissionRequest) -> EnginePermissionDecision { .prompt }

    /// Default: **allow**.
    ///
    /// Note this default is the *opposite* of `decideDownload`'s, deliberately. A forgotten
    /// download policy produces no file; a forgotten navigation policy that denied by default
    /// would produce a browser that loads nothing, which is a far worse failure. The risk this
    /// hook guards against — reaching a tracker — is smaller than the risk of the product
    /// looking broken, so blocking is opt-in from a list the person can see and edit.
    public func engineTab(_ tab: any EngineTab, decideNavigation request: EngineNavigationRequest) -> EngineNavigationDecision { .allow }

    /// Default: **deny**.
    ///
    /// CEF's own default here is `.allow(destination: nil)`, which writes into `~/Downloads`
    /// without anyone being asked. That is the wrong default for a browser — any page could
    /// fill the user's disk — and it is doubly wrong once an agent can drive navigation
    /// (`AGENT-SURFACE.md` §6 names downloads as a consent-required verb). Failing safe means a
    /// forgotten policy produces a download that does not happen, which is visible, rather than
    /// a file nobody asked for, which is not.
    public func engineTab(_ tab: any EngineTab, decideDownload download: EngineDownload) -> EngineDownloadDecision { .deny }

    public func engineTab(_ tab: any EngineTab, didUpdateDownload download: EngineDownload) {}
}
