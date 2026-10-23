import EngineBridge
import Foundation

/// What a blocking wait **observed** (`AGENT-SURFACE.md` §5: return evidence, not a bare boolean).
///
/// The doc is explicit that a helper must hand back the state and a timestamp rather than `true`,
/// because "it finished" and "we gave up while it was still going" are different facts a caller acts on
/// differently — and a boolean cannot tell them apart. `timedOut` is carried beside `isLoading` for the
/// same reason `get_page_text` reports `truncated` beside its byte count: the caller should never have
/// to infer the *reason* for a result from the shape of its data.
///
/// `url` and `title` are page-authored, so the result carries `provenance: pageContent` exactly as
/// `get_tab`'s does.
public struct NavigationObservation: Sendable, Equatable {
    public var tabID: SidebarItemID
    /// The address the engine last reported, which is where the page navigated **itself** to.
    public var url: String?
    public var title: String
    /// Whether the tab was still loading when the wait ended. With `timedOut`, this is the whole point.
    public var isLoading: Bool
    /// When this state was read.
    public var observedAt: Date
    /// `true` when the wait ended because its budget elapsed rather than because the page settled.
    public var timedOut: Bool

    public init(
        tabID: SidebarItemID,
        url: String?,
        title: String,
        isLoading: Bool,
        observedAt: Date,
        timedOut: Bool
    ) {
        self.tabID = tabID
        self.url = url
        self.title = title
        self.isLoading = isLoading
        self.observedAt = observedAt
        self.timedOut = timedOut
    }
}

/// Why a wait could not be started.
///
/// Typed and separate from both `ToolCallError` and `AgentPageReadError`, exactly as those are separate
/// from each other: this is the model's vocabulary, and each case is a *distinguishable fact* so a
/// caller retries the right thing — a tab that is not the agent's is a scope error, not "try again".
public enum AgentNavigationWaitError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSuchItem(SidebarItemID)
    /// The item is in someone else's space — in practice, the user's. The same scope rule the acting
    /// verbs enforce (`SECURITY-REVIEW.md` SR-2): a session may not wait on a tab it may not touch.
    case foreignItem(SidebarItemID)
    /// The item is an easel, a note or a document: it will never load anything, so waiting is a
    /// question about something that does not exist.
    case notATab(SidebarItemID)

    public var description: String {
        switch self {
        case .noSuchItem(let id):
            "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .foreignItem(let id):
            "Tab \(id) is not in this session's own space, so its navigation cannot be waited on."
        case .notATab(let id):
            "Item \(id) is not a web page, so it has no navigation to wait for."
        }
    }
}

/// The agent surface's **blocking-observation** seam — the third one, after the acting seam and the
/// page-read seam, and for the same §9 reason: `AgentSurface` is a leaf and cannot name the controller.
///
/// This is what gives a **tier-1 (stdio) client** the act loop. A client on the loopback port can
/// subscribe to `GET /mcp` and be *told* when a navigation finishes, but stdio has no event channel at
/// all — so for that client the only way to "navigate and wait" is a call that blocks until the fact is
/// true. The stream is the better mechanism where it exists; this is the one that exists everywhere.
@MainActor
public protocol AgentNavigationObserving: AnyObject {
    /// Waits until the tab settles, or until `timeout` elapses, and reports what was observed either
    /// way. Throws only when the wait *cannot be attempted* — an unknown id, a foreign tab, a not-a-page
    /// — never merely because time ran out: a timeout is an observation (`timedOut`), not an error.
    func agentWaitForNavigation(itemID: SidebarItemID, timeout: Duration) async throws -> NavigationObservation
}
