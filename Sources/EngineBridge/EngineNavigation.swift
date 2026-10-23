import Foundation

/// Immutable snapshot of a tab's navigation state.
///
/// Value type on purpose: the engine reports changes, the domain model stores them, SwiftUI
/// observes them. Nothing about the engine leaks through.
public struct EngineNavigationState: Sendable, Equatable {
    public var url: URL?
    public var title: String
    public var isLoading: Bool
    public var progress: Double
    public var canGoBack: Bool
    public var canGoForward: Bool
    /// Where the page's icon lives, if the engine reported one. A URL rather than image data:
    /// the engine may offer several, and fetching is the UI's business.
    public var faviconURL: URL?

    public init(
        url: URL? = nil,
        title: String = "",
        isLoading: Bool = false,
        progress: Double = 0,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        faviconURL: URL? = nil
    ) {
        self.url = url
        self.title = title
        self.isLoading = isLoading
        self.progress = progress
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.faviconURL = faviconURL
    }

    public static let empty = EngineNavigationState()

    /// The label a sidebar or tab strip should show, with a sane fallback chain.
    public var displayTitle: String {
        if !title.isEmpty { return title }
        if let host = url?.host() { return host }
        return url?.absoluteString ?? "New Tab"
    }
}

/// A failed load, in engine-neutral terms.
public struct EngineLoadFailure: Sendable, Equatable {
    public var code: Int
    public var message: String
    public var url: String

    public init(code: Int, message: String, url: String) {
        self.code = code
        self.message = message
        self.url = url
    }
}
