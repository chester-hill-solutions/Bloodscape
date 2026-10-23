import Foundation

/// A navigation about to start, offered to the product before anything is fetched.
///
/// This is the seam's *request* half, in the same shape as `EngineDownload`: the engine proposes,
/// the product decides. It exists so that blocking policy — ad and tracker filtering — lives
/// above the seam rather than inside the CEF backend, which is what keeps the engine swappable
/// (`ARCHITECTURE.md` §1).
///
/// What it is asked about is worth being precise on, because the difference matters to anyone
/// reading this expecting uBlock Origin. CEF raises the corresponding callback for **top-level
/// and sub-frame** navigations, so a page navigating to a tracker *and* an ad *iframe* being
/// loaded both arrive here. It is **not** raised for a subresource inside a document that is
/// already loaded, so an inline `<img>` or `<script>` served from a blocked host never reaches
/// this decision — that would require `get_resource_request_handler`, which `CefSwift`
/// deliberately does not surface. The boundary is recorded in `ROADMAP.md` rather than implied
/// away here.
public struct EngineNavigationRequest: Sendable, Equatable {
    public var url: URL

    /// Whether CEF reports this as the target of a redirect.
    ///
    /// Carried even though the first policy does not branch on it: a tracking hop is very often
    /// a redirect, so it is the field a future policy will most want.
    public var isRedirect: Bool

    /// Whether a person's gesture (a link click) caused this, rather than a script.
    public var userGesture: Bool

    public init(url: URL, isRedirect: Bool, userGesture: Bool) {
        self.url = url
        self.isRedirect = isRedirect
        self.userGesture = userGesture
    }
}

/// The verdict for an `EngineNavigationRequest`.
public enum EngineNavigationDecision: Sendable, Equatable {
    case allow
    case cancel
}
