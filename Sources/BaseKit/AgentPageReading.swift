import EngineBridge
import Foundation

/// What a read of a page came back with.
///
/// Every field here is page-authored — the text obviously, but the title and the address too: a
/// page writes its own `<title>` and a page decides where it navigates (one redirect is enough).
/// That is why the tool result built from this carries `provenance: pageContent`, and why `note`
/// (which is ours) is the only place a caller should look for an instruction.
public struct AgentPageText: Sendable, Equatable {
    /// The page's rendered text, capped at the byte budget the caller asked for.
    public var text: String
    /// Whether the page had more text than the cap allowed, so `text` is a **prefix**.
    ///
    /// Carried explicitly because a bare string cannot express it, and the difference matters: an
    /// agent told "4 000 characters" when the page said "we stopped at 4 000" will conclude the page
    /// was short.
    public var isTruncated: Bool
    /// The page's own title, as the engine last reported it. Empty while a page is loading.
    public var title: String
    /// The address the engine last reported, which is what the page navigated *itself* to.
    public var url: String?

    public init(text: String, isTruncated: Bool, title: String, url: String?) {
        self.text = text
        self.isTruncated = isTruncated
        self.title = title
        self.url = url
    }
}

/// Why a page read could not be completed.
///
/// Typed and separate from `ToolCallError`, exactly as ``AgentActionError`` is: this is the
/// vocabulary of the model, and the surface maps it to whatever it tells a caller. All four cases
/// are *distinguishable facts*, which is the point — an agent that cannot tell "this tab has no page"
/// from "the page never answered" will retry the wrong thing forever.
public enum AgentPageReadError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSuchItem(SidebarItemID)
    /// The item exists but is in **someone else's** space — in practice, the user's. The read
    /// counterpart of `AgentActionError.foreignItem`: `read:page` is scoped to a profile, so reading
    /// the user's tab is the same violation as navigating it. See `SECURITY-REVIEW.md` SR-2.
    case foreignItem(SidebarItemID)
    /// The item exists but is not a page — an easel, a note, a document. Nothing to read, and no
    /// amount of retrying changes that.
    case notAPage(SidebarItemID)
    /// A tab exists but has no live browser — nothing has displayed it yet.
    ///
    /// Distinct from ``timedOut(_:)`` because the response differs: this one is *refused*, not waited
    /// for. A read will not create the browser (`agentPageText` explains why the capability makes that
    /// the wrong thing to do), so the fix belongs to the caller: navigate the tab, and then read it.
    case noBrowser(SidebarItemID)
    /// The page was asked and did not answer in time. The most likely causes are a page that has not
    /// finished loading, a page whose own script is blocking, and a tab whose browser is gone.
    case timedOut(SidebarItemID)

    public var description: String {
        switch self {
        case .noSuchItem(let id):
            "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .foreignItem(let id):
            "Tab \(id) is not in this session's own space, so its page cannot be read. This session may only read tabs it opened."
        case .notAPage(let id):
            "Tab \(id) is not a web page, so it has no text to read."
        case .noBrowser(let id):
            "Tab \(id) has no live browser yet — nothing has displayed it, and a page read will not create one. Navigate it first, then read it."
        case .timedOut(let id):
            "Tab \(id) did not report its text in time. It may still be loading; try again, or reload it."
        }
    }
}

/// The agent surface's **read** seam into the engine — the counterpart of ``AgentActionPerforming``.
///
/// That one lets an agent *change* the browser through the controller's own mutations; this one lets
/// it *read a page* through the controller's own engine tabs. Both exist for one reason:
/// `AGENT-SURFACE.md` §9 makes `AgentSurface` a leaf, so it cannot name `BrowserController`, and
/// neither the surface nor this module may know about CEF. The seam adapts to the controller, never
/// the other way round.
///
/// `@MainActor` for the same reason as the action seam — the model, the tabs and the engine seam are
/// all main-actor state — and `async` because this read genuinely is: the only way to see what a page
/// renders is to *ask the page*, and the answer arrives later. That is why the timeout is a
/// parameter rather than the implementation's business: the caller knows what it is willing to wait,
/// and §12's boundary wants failures bounded.
@MainActor
public protocol AgentPageReading: AnyObject {
    /// The rendered text of a tab, capped at `maxBytes` **UTF-8 bytes**.
    ///
    /// Implementations must honour `timeout` themselves and throw ``AgentPageReadError/timedOut(_:)``
    /// rather than waiting forever: a read that never returns is indistinguishable, from the caller's
    /// side, from a browser that has died.
    func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText
}
