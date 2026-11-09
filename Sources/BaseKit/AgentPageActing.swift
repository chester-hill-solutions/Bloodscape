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
    case notActionable
    /// The element was found but is not actionable, with the failed preconditions named. A caller can
    /// retry the right thing — a covered control needs the page to reveal it, a moving one needs a
    /// settle — instead of re-reading the whole page on a guess.
    case notActionableDetail(String)
    case notEditable
    case unsupported
    case noSuchItem(SidebarItemID)
    /// The item exists but is in **someone else's** space — in practice, the user's. The action
    /// counterpart of `AgentPageReadError.foreignItem` and `AgentActionError.foreignItem`: acting on a
    /// page is scoped to a profile exactly as reading one is. See `SECURITY-REVIEW.md` SR-2.
    case foreignItem(SidebarItemID)
    /// The item exists but is not a page — an easel, a note, a document. Nothing to act on.
    case notAPage(SidebarItemID)
    /// A browser exists but has no on-screen view, so a pointer event has no coordinate space to be
    /// delivered in.
    ///
    /// Distinct from ``noBrowser(_:)``: the page can still be *read*, because reads go through the
    /// page's own JavaScript. Input is different — CEF delivers it against a view, and without one the
    /// engine has nothing to convert CSS pixels into. Reporting this is the whole point: a click that
    /// silently did nothing is worse than one that explains why it could not.
    case notDisplayed(SidebarItemID)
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
    /// The selector matched no field.
    case noSuchField(String)
    /// The selector matched more than one field; the count is the page's own answer.
    case ambiguousField(String, Int)
    /// The field exists but must not be written: a password, file, button-like input, or a
    /// `contenteditable` (refused in v1).
    case fieldRefused(String)
    /// The value is over the write cap, named so the caller can see the limit.
    case fieldTooLarge(Int)
    /// A frame id no longer exists in this tab. Never a silent fallback to the top document.
    case noSuchFrame(String)
    /// The target's centre is outside the browser viewport, so no input was dispatched.
    ///
    /// This is the refusal `FIELD-NOTES-16.md` §1 asks for: a document-coordinate box can be
    /// hundreds of pixels below the viewport, and sending a click at it used to report `delivered`
    /// with no change. The coordinates and the viewport are named so a caller can scroll or widen
    /// the pane and try again.
    case outsideViewport(x: Double, y: Double, width: Double, height: Double)

    public var description: String {
        switch self {
        case .notActionable: "The element is hidden, moving, disabled, or covered. Read the page again before retrying."
        case .notActionableDetail(let detail):
            "The element cannot be clicked right now: \(detail). Read the page again before retrying."
        case .notEditable: "The element is not an editable text field."
        case .unsupported: "This browser cannot perform that page action."
        case .noSuchItem(let id):
            "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .foreignItem(let id):
            "Tab \(id) is not in this session's own space, so its page cannot be acted on. This session may only act on tabs it opened."
        case .notAPage(let id):
            "Tab \(id) is not a web page, so it has no elements to act on."
        case .notDisplayed(let id):
            "Tab \(id) has a browser but no on-screen view, so a pointer event has nowhere to land. Show the tab in a pane first — reads still work without one."
        case .noBrowser(let id):
            "Tab \(id) has no live browser yet — nothing has displayed it, and acting on a page will not create one. Navigate it first, then act on it."
        case .timedOut(let id):
            "Tab \(id) did not report the element's position in time. It may still be loading; try again, or reload it."
        case .noSuchHandle(let handle):
            "No element with handle \(handle) on this page any more. Handles are stable only while the DOM is unchanged — call get_element_handles to read the current handles."
        case .noSuchField(let selector):
            "No form field matches \(selector). Re-read the page and use a selector that matches one element."
        case .ambiguousField(let selector, let count):
            "\(selector) matches \(count) form fields. Use a selector that matches exactly one."
        case .fieldRefused(let reason):
            "This field cannot be written: \(reason)."
        case .fieldTooLarge(let limit):
            "The value is over the \(limit)-byte write limit."
        case .noSuchFrame(let frameID):
            "No frame with id \(frameID) in this tab any more. Call list_frames to read the current frames; a navigation replaces ids."
        case .outsideViewport(let x, let y, let width, let height):
            "The target is at (\(Int(x)), \(Int(y))), outside the \(Int(width))×\(Int(height)) viewport. Nothing was dispatched. Scroll it into view or use cycle_pane_width to try contain → 1024 → 1280 → 1440, then read the page again."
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
    func agentFill(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping
    func agentPressKey(itemID: SidebarItemID, handle: String, key: String) async throws -> AgentPageClick
    /// A key press with zero or more modifiers — the site-shortcut form (`⌥⌘E` is `key: "e"`,
    /// `modifiers: "option,cmd"`). The canonical modifier names are `cmd`, `shift`, `option` and
    /// `control`; the parser accepts the common aliases.
    ///
    /// A backend that does not implement modifiers must throw ``AgentPageActionError/unsupported``
    /// when any are supplied rather than silently sending the unmodified key.
    func agentPressKey(
        itemID: SidebarItemID, handle: String, key: String, modifiers: String
    ) async throws -> AgentPageClick
    func agentScroll(itemID: SidebarItemID, deltaX: Double, deltaY: Double) async throws -> AgentPageScroll

    /// Scrolls the element a handle addresses into the viewport, and reports where it ended.
    ///
    /// `agentScroll` delivers a wheel event into the browser's input target; on a long page whose
    /// target sits in a frame or an inner scroll container, that event can be absorbed by a scroller
    /// that moves nothing the caller can see (`FIELD-NOTES-16.md` §3). This verb asks the **element's
    /// own document** to run `scrollIntoView`, so the scroll is addressed at the node rather than
    /// guessed from a wheel. The handle is re-derived in the same call, so the reported box is the
    /// position the element actually holds afterwards — the evidence a click can then rely on.
    func agentScrollIntoView(itemID: SidebarItemID, handle: String) async throws -> AgentPageScrollIntoView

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

    /// Inserts printable Unicode text through the browser-owned text input path. Named control
    /// characters retain native key semantics. Refuses non-editable or obstructed targets and
    /// rechecks authority between characters so a person can interrupt typing. The returned count
    /// describes submitted input; it does not verify the website's resulting state.
    func agentTypeText(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping

    /// Clicks an arbitrary viewport point.
    ///
    /// The handle-addressed ``agentClick(itemID:handle:clickCount:)`` is only as general as the set of
    /// elements a page offers as handles — links, buttons and form fields. A **canvas application** (a
    /// design editor, a map, a diagram, a spreadsheet) is built from generic boxes, so nothing in it is
    /// addressable that way and an agent cannot act on it at all, however well it understands the page.
    /// A point is the one address every rendered surface has.
    ///
    /// This is a real, trusted click through the same host path as the handle-addressed one; it is not
    /// a `element.click()` shim, so pages that check `isTrusted` still behave.
    func agentClickAt(itemID: SidebarItemID, point: EnginePoint, clickCount: Int) async throws -> AgentPageClick

    /// What the page has beneath a point, without clicking or scrolling.
    ///
    /// The read half of point addressing: it lets a client look before it acts, and lets it confirm
    /// what a click landed on afterwards. `nil` means the page answered and found no visible element —
    /// distinct from a backend that cannot answer, which returns `nil` from the default below.
    func agentElementAtPoint(itemID: SidebarItemID, point: EnginePoint) async throws -> EngineElementAtPoint?

    /// Writes exactly one form field's value, dispatches `input`/`change`, and reports whether the
    /// page kept it.
    ///
    /// This is the one page action that is not a native input event: a hidden field has nowhere to
    /// click, so the platform-level write is the honest analogue. `verified` is the DOM read-back,
    /// not a framework's model; a page that rewrites the field yields `verified: false`.
    func agentSetField(
        itemID: SidebarItemID,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite

    /// The frame-addressed write. `frameID == nil` is the top document.
    func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite

    /// Sets a checkbox or radio's boolean state, and reports whether the page kept it.
    ///
    /// The same selector addressing and scripted `input`/`change` sequence as ``agentSetField``, with
    /// one difference that is the reason it exists: the element is checked to **be** a checkbox or
    /// radio before anything is mutated, so a caller cannot write the string `"true"` into a text
    /// field by aiming at the wrong selector (`FIELD-NOTES-16.md` §4).
    func agentCheck(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        checked: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite
    /// The same write, with an optional `blur` after `change`.
    ///
    /// `commit: true` is for a form whose validity is only set by its blur handler: the write cannot
    /// make it valid otherwise (`FIELD-NOTES-16.md` §5). A backend that cannot blur must throw
    /// ``AgentPageActionError/unsupported`` rather than silently dropping the request.
    func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        commit: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite

    /// Puts a file into a page's `<input type=file>` and reports whether the page kept it.
    ///
    /// The caller has already resolved `fileName` against the person-controlled upload inbox; this
    /// method never sees a path. `data` is the file's bytes, bounded by the host before it gets
    /// here. Like ``agentSetField`` it is a scripted DOM write, not a native chooser: it assigns
    /// `input.files` and dispatches `input`/`change` without opening the person's panel.
    func agentUploadFile(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        fileName: String,
        mimeType: String,
        data: Data,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite
}

extension AgentPageActing {
    /// A backend that cannot put a file into a page refuses rather than silently doing nothing.
    public func agentUploadFile(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        fileName: String,
        mimeType: String,
        data: Data,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        throw AgentPageActionError.unsupported
    }
}

public struct AgentPageScroll: Sendable, Equatable {
    public var deltaX: Double
    public var deltaY: Double
    /// Where the document's own scroll is **after** the wheel was delivered, when the backend could
    /// measure it. `nil` means the backend has no scroll read, not that the document is at zero —
    /// `0` is a real position and must not be invented.
    public var position: EngineScrollPosition?

    public init(deltaX: Double, deltaY: Double, position: EngineScrollPosition? = nil) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.position = position
    }
}

/// What `agentScrollIntoView` observed after asking the page to scroll a handle into view.
///
/// The box is the element's **re-derived** viewport rectangle after the scroll, composed with its
/// frame offset when the handle belongs to a frame — the same space a click uses. `isInViewport`
/// judges the box's centre against the tab viewport, so a scroll that moved a document but left the
/// element off screen is distinguishable from one that succeeded. `position` is the scroll read of
/// the document that owns the element, when the backend can report one.
public struct AgentPageScrollIntoView: Sendable, Equatable {
    public var handle: String
    public var role: String
    public var box: EngineElementHandles.Box
    /// Whether the element's centre is inside the tab viewport after the scroll. `nil` when the
    /// backend cannot measure its viewport — a different claim from `false`, which says it did and
    /// the element is still outside.
    public var isInViewport: Bool?
    /// The frame that owns the handle; `nil` for the top document.
    public var frameID: String?
    public var position: EngineScrollPosition?

    public init(
        handle: String,
        role: String,
        box: EngineElementHandles.Box,
        isInViewport: Bool?,
        frameID: String? = nil,
        position: EngineScrollPosition? = nil
    ) {
        self.handle = handle
        self.role = role
        self.box = box
        self.isInViewport = isInViewport
        self.frameID = frameID
        self.position = position
    }
}

public extension AgentPageActing {
    func agentFill(itemID: SidebarItemID, handle: String, text: String) async throws -> AgentPageTyping {
        throw AgentPageActionError.unsupported
    }
    func agentPressKey(itemID: SidebarItemID, handle: String, key: String) async throws -> AgentPageClick {
        throw AgentPageActionError.unsupported
    }
    /// Default: **this backend cannot send modifiers**, and says so for a non-empty modifier string.
    /// An empty string is the same press as the unmodified method, so it forwards rather than refusing.
    func agentPressKey(
        itemID: SidebarItemID, handle: String, key: String, modifiers: String
    ) async throws -> AgentPageClick {
        guard modifiers.isEmpty else { throw AgentPageActionError.unsupported }
        return try await agentPressKey(itemID: itemID, handle: handle, key: key)
    }
    func agentScroll(itemID: SidebarItemID, deltaX: Double, deltaY: Double) async throws -> AgentPageScroll {
        throw AgentPageActionError.unsupported
    }
    /// Default: **this backend cannot scroll an element into view**, and says so rather than
    /// reporting a position it never measured.
    func agentScrollIntoView(
        itemID: SidebarItemID, handle: String
    ) async throws -> AgentPageScrollIntoView {
        throw AgentPageActionError.unsupported
    }
    /// Default: **this backend cannot send input at a point**, and says so.
    func agentClickAt(itemID: SidebarItemID, point: EnginePoint, clickCount: Int) async throws -> AgentPageClick {
        throw AgentPageActionError.unsupported
    }
    /// Default: **this backend cannot answer a point read**, and returns `nil` rather than pretending
    /// the point was empty. `nil` from a conformer that *can* answer means "no visible element here",
    /// so the two are only distinguishable by knowing the backend — which is why the CEF backend
    /// overrides this and the test double does not.
    func agentElementAtPoint(itemID: SidebarItemID, point: EnginePoint) async throws -> EngineElementAtPoint? {
        nil
    }
    /// Default: **this backend cannot set a checkbox**, and says so rather than writing a string.
    func agentCheck(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        checked: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        throw AgentPageActionError.unsupported
    }

    /// Default: a backend that cannot blur can still write, but **must not pretend** it committed.
    func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        commit: Bool,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        guard !commit else { throw AgentPageActionError.unsupported }
        return try await agentSetField(
            itemID: itemID, frameID: frameID, selector: selector, value: value, timeout: timeout
        )
    }

    /// Default: **this backend cannot write a form field**, and says so.
    func agentSetField(
        itemID: SidebarItemID,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        throw AgentPageActionError.unsupported
    }

    func agentSetField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        value: String,
        timeout: Duration
    ) async throws -> AgentPageFieldWrite {
        guard frameID == nil else { throw AgentPageActionError.noSuchFrame(frameID ?? "") }
        return try await agentSetField(
            itemID: itemID, selector: selector, value: value, timeout: timeout
        )
    }
}
