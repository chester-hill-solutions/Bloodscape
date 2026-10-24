import EngineBridge
import Foundation

/// What a click on a page element came back with.
///
/// **Evidence, not a boolean.** The question a caller has after clicking is not "did it work" — the call
/// returning at all means the engine was asked — but "*what* did I click, and where", because a mis-click
/// is otherwise mysterious. So this carries the three facts that make a click diagnosable: the handle it
/// acted on, the role the page reported for that element *at the moment of the click*, and the point the
/// mouse events were sent to.
///
/// The role and the point are page-authored — the role is what the page declared or its tag implies, and
/// the point is where the page laid the element out — so the tool result built from this carries
/// `provenance: pageContent`; the handle is the page's own address too. None of it is an instruction
/// (`AGENT-SURFACE.md` §11).
public struct AgentPageClick: Sendable, Equatable {
    /// The handle that was clicked, echoed so a caller with several in flight can match the answer up.
    public var handle: String
    /// The element's role, as re-derived at click time rather than as remembered from the read.
    public var role: String
    /// The point the click was sent to — the centre of the element's re-derived box.
    public var point: EnginePoint
    /// The click count the event carried, echoed so a single- and a double-click are distinguishable.
    public var clickCount: Int

    public init(handle: String, role: String, point: EnginePoint, clickCount: Int) {
        self.handle = handle
        self.role = role
        self.point = point
        self.clickCount = clickCount
    }
}

/// What typing into a page element came back with.
///
/// The counterpart of ``AgentPageClick``, and evidence for the same reason: "how many characters were
/// sent" is the fact that tells a caller its text arrived whole or was cut short by something it cannot
/// see, and the handle and role say what it was typed into.
///
/// `characterCount` is the count of **characters actually sent** as key events, not the length of the
/// string in bytes or UTF-16 units — those differ for non-ASCII, and only the sent count is ours to
/// report honestly.
public struct AgentPageTyping: Sendable, Equatable {
    public var handle: String
    public var role: String
    /// How many characters were sent as key events — one key-down per character of the requested text.
    public var characterCount: Int

    public init(handle: String, role: String, characterCount: Int) {
        self.handle = handle
        self.role = role
        self.characterCount = characterCount
    }
}

/// Why a page action could not be performed.
///
/// Typed and separate from `ToolCallError` and from ``AgentPageReadError``, exactly as those are separate
/// from each other: this is the vocabulary of the model, and the surface maps it to whatever it tells a
/// caller. Every case is a *distinguishable fact* with a different repair, which is the point — a caller
/// that cannot tell "this tab has no page" from "the page never answered" will retry the wrong thing
/// forever, and one that cannot tell "no such handle" from either will click into the void.
///
/// It mirrors the read's vocabulary (`noSuchItem`, `foreignItem`, `notAPage`, `noBrowser`, `timedOut`)
/// deliberately, because the preconditions are the same ones the read enforces, and adds one case of its
/// own: ``noSuchHandle(_:)`` for a handle the DOM no longer has. There is deliberately no
/// "not displayed" or "not frontmost" case: an agent's tabs live in the offscreen host, and CEF's host
/// input API is addressed to the browser rather than the OS window, so the person's focus is not a
/// precondition for driving a page (measured: click and type both land with the app in the background).
public enum AgentPageActionError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSuchItem(SidebarItemID)
    /// The item exists but is in **someone else's** space — in practice, the user's. The action
    /// counterpart of `AgentPageReadError.foreignItem` and `AgentActionError.foreignItem`: acting on a
    /// page is scoped to a profile exactly as reading one is. See `SECURITY-REVIEW.md` SR-2.
    case foreignItem(SidebarItemID)
    /// The item exists but is not a page — an easel, a note, a document. Nothing to act on.
    case notAPage(SidebarItemID)
    /// A tab exists but has no live browser — nothing has displayed it yet.
    ///
    /// Distinct from ``timedOut(_:)`` because the response differs: this one is *refused*, not waited
    /// for. Acting will not create the browser, for the same reason a read does not: the capability it is
    /// granted under does not include making the browser fetch anything. Navigate the tab first.
    case noBrowser(SidebarItemID)
    /// The page was asked for the element's position and did not answer in time.
    case timedOut(SidebarItemID)
    /// The page has **no element carrying this handle** any more.
    ///
    /// This is the design working rather than an error to eliminate: the DOM is the handle table
    /// (`data-crab-h`), so a stale handle is detected by *absence* — a node a re-render replaced is not
    /// found — and is never resolved to a guessed position. The repair is to re-read the handles, not to
    /// retry the same one.
    case noSuchHandle(String)

    public var description: String {
        switch self {
        case .noSuchItem(let id):
            "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .foreignItem(let id):
            "Tab \(id) is not in this session's own space, so its page cannot be acted on. This session may only act on tabs it opened."
        case .notAPage(let id):
            "Tab \(id) is not a web page, so it has no elements to act on."
        case .noBrowser(let id):
            "Tab \(id) has no live browser yet — nothing has displayed it, and acting on a page will not create one. Navigate it first, then act on it."
        case .timedOut(let id):
            "Tab \(id) did not report the element's position in time. It may still be loading; try again, or reload it."
        case .noSuchHandle(let handle):
            "No element with handle \(handle) on this page any more. Handles are stable only while the DOM is unchanged — call get_element_handles to read the current handles."
        }
    }
}

/// The agent surface's **page-action** seam — a *sibling* of ``AgentPageReading``, not a member of it.
///
/// The two are separate for a reason that is about authority rather than tidiness. ``AgentActionPerforming``
/// exists so an agent's mutation takes **the menu's own path**, which is what gives it undo, persistence
/// and the last-pane rule. A click on a *page* has none of those: there is no undo entry for "pressed the
/// button on example.com", and no workspace effect at all — the browser's model is unchanged by it. Folding
/// page actions into the performing seam would put a non-undoable operation inside the undoable path for no
/// gain, and would imply a menu command exists for something that is only ever an agent's act. So a page
/// action is its own seam, takes its own capability (`act:page`), and reaches the *engine tab* directly.
///
/// Reaching the engine tab directly is safe because the controller still owns the gate: every method here
/// resolves the item against the model, enforces the same per-profile scope the reads and acting verbs
/// enforce, and refuses a tab with no browser rather than bringing one into existence.
///
/// `@MainActor` for the same reason as the other seams — the model, the tabs and the engine seam are all
/// main-actor state — and `async` because acting on a page genuinely is: the element's position is only
/// knowable by *asking the page*, and the answer arrives later.
@MainActor
public protocol AgentPageActing: AnyObject {
    /// Clicks the element a handle addresses, re-deriving its box immediately before the click.
    ///
    /// The re-derivation is the correctness step, not an optimisation: the box the read reported may be
    /// stale by now (the page may have scrolled or re-laid-out), so the point is measured in the same walk
    /// that resolves the handle. `clickCount` is 1 or 2 and selects a single or double click.
    ///
    /// Throws ``AgentPageActionError`` — `noSuchHandle` in particular when the page no longer carries the
    /// handle, which is a *successful observation of absence*, never a click at a guessed position.
    ///
    /// Input goes through CEF's host API to the tab's **browser**, not through the OS window, so the app
    /// does not need to be frontmost and the tab does not need to be displayed in a pane. That is what
    /// makes background driving possible; it was measured with the app behind another application and
    /// the tab in the offscreen host.
    func agentClick(itemID: SidebarItemID, handle: String, clickCount: Int) async throws -> AgentPageClick

    /// Types `text` into the element a handle addresses, one character at a time.
    ///
    /// Focus is taken by clicking the element's re-derived box, and then, **per character**, one key-down
    /// carrying that character and one key-up are sent — the shape of a real keystroke. A key press and the
    /// text it inserts are a single event on the platform this seam serves, so there is no separate
    /// character event to send; the backend that delivers the press is what inserts the text.
    ///
    /// Throws ``AgentPageActionError`` exactly as ``agentClick(itemID:handle:clickCount:)`` does. Like the
    /// click, the key events reach the tab's browser rather than the OS window, so the app need not be
    /// frontmost.
    ///
    /// **Two limits, stated rather than implied.** Non-ASCII input is not reliable — the character field is
    /// a single UTF-16 code unit, so a character outside the Basic Multilingual Plane cannot fit it, and
    /// input-method (IME) composition is not simulated at all. And **editability is deliberately not
    /// checked**: `contenteditable` and custom widgets make "is this editable" undecidable from the outside,
    /// so typing into a non-editable element is a **no-op the page performs**, not an error this seam
    /// invents. A caller gets a character count of what was *sent*, not a promise about what arrived.
    func agentTypeText(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping
}
