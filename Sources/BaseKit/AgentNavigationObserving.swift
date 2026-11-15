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

/// The **honest** load vocabulary: the two states this engine can actually report.
///
/// `EngineNavigationState` carries `isLoading` and nothing finer — no `readyState`, no network-quiet
/// signal — so `settled` and `loading` are the only two things a wait can observe truthfully. The other
/// automation vocabularies name more (`domcontentloaded`, `networkidle`, `commit`), and this tool
/// **refuses** those rather than mapping them onto `loading` under a friendlier name: a vocabulary we
/// cannot honour is the same class of lie as a dead shortcut, and an agent that waits for `networkidle`
/// and is told `settled` has been misled about what was measured.
public enum AgentLoadState: String, Sendable, Equatable, CaseIterable {
    /// The tab is not loading: `EngineNavigationState.isLoading == false`.
    case settled
    /// The tab is loading: `EngineNavigationState.isLoading == true`.
    case loading
}

/// What a **selector wait** observed (`AGENT-SURFACE.md` §5: return evidence, not a bare boolean).
///
/// The evidence is three facts rather than one, because "is it there yet" has three honest answers and a
/// boolean cannot carry them: `matched` is whether `document.querySelector` found an element at all,
/// `found` is whether it found an element the acting verbs could use (a positive-area box — an invisible
/// element is not "there" for an acting verb's purpose), and `pageAnswered` is whether the page reported
/// at all. A selector that matched a hidden element and one that matched nothing are therefore
/// distinguishable, and so is "we never got an answer" — which is not the same as "it matched nothing",
/// and saying so is the point of carrying `pageAnswered` beside the two.
///
/// `timedOut` is carried beside `found` for the same reason `wait_for_navigation` carries it beside
/// `isLoading`: "it is here" and "we gave up before it appeared" are conclusions a caller acts on
/// differently, and a caller should never have to infer the *reason* from the shape of the data.
///
/// The handle, role and box are page-authored — the handle is the page's own address for the element, the
/// role is what the page declared, and the box is where it laid it out — so the tool result built from
/// this carries `provenance: pageContent`.
public struct SelectorObservation: Sendable, Equatable {
    public var tabID: SidebarItemID
    /// The CSS selector that was waited on, echoed so the evidence names what it is about.
    public var selector: String
    /// Whether the page answered the last probe at all.
    ///
    /// `false` means the other three observations mean nothing: the fields read `false`/`nil` because
    /// nothing was measured, not because the selector matched nothing.
    public var pageAnswered: Bool
    /// Whether the selector matched an element, visible or not.
    public var matched: Bool
    /// Whether the matched element had a positive-area box — an addressable element, the acting verbs'
    /// notion of "there".
    public var found: Bool
    /// The page's own address for the matched element, when it was found.
    public var handle: String?
    /// The element's role, when it was found.
    public var role: String?
    /// The element's viewport rectangle, when it was found.
    public var box: EngineElementHandles.Box?
    /// When this state was read.
    public var observedAt: Date
    /// `true` when the wait ended because its budget elapsed rather than because the element was found.
    public var timedOut: Bool

    public init(
        tabID: SidebarItemID,
        selector: String,
        pageAnswered: Bool,
        matched: Bool,
        found: Bool,
        handle: String?,
        role: String?,
        box: EngineElementHandles.Box?,
        observedAt: Date,
        timedOut: Bool
    ) {
        self.tabID = tabID
        self.selector = selector
        self.pageAnswered = pageAnswered
        self.matched = matched
        self.found = found
        self.handle = handle
        self.role = role
        self.box = box
        self.observedAt = observedAt
        self.timedOut = timedOut
    }
}

/// What a **content-quiet wait** observed (`AGENT-SURFACE.md` §5).
///
/// `settled` measures transport, not content: after a postback the URL is unchanged and
/// `is_loading` is false while the table body is briefly only the footer row. This wait's
/// predicate is the **document's mutation counter holding still** for `quiet_ms` — no DOM
/// child-list/text mutation for the window — which is the closest honest signal to "the
/// postback has finished swapping rows" the page can give us.
///
/// `quiet` and `timedOut` are stated separately, on the same discipline as the other waits:
/// "the body is quiet" and "we gave up while it was still moving" are different facts.
/// `pageAnswered == false` means no probe ever got an answer, so neither fact was observed —
/// a page that never answers is not quiet, and this wait must not report it as such.
/// `mutationGen` is the last counter observed, so a caller can resume a token discipline off
/// the evidence rather than guessing.
///
/// `url`/`title` are page-authored, so the result carries `provenance: pageContent`.
public struct ContentQuietObservation: Sendable, Equatable {
    public var tabID: SidebarItemID
    /// Whether the document's mutation counter held still for the requested quiet window.
    public var quiet: Bool
    /// Whether the wait ended because its budget elapsed rather than because the body went quiet.
    public var timedOut: Bool
    /// Whether any probe was answered. `false` means the other observations were never measured.
    public var pageAnswered: Bool
    /// The document's mutation counter, as of the last answered probe.
    public var mutationGen: Int
    /// The address the engine last reported.
    public var url: String?
    /// The page's own title, falling back to the sidebar's stored label.
    public var title: String
    /// When this state was read.
    public var observedAt: Date

    public init(
        tabID: SidebarItemID,
        quiet: Bool,
        timedOut: Bool,
        pageAnswered: Bool,
        mutationGen: Int,
        url: String?,
        title: String,
        observedAt: Date
    ) {
        self.tabID = tabID
        self.quiet = quiet
        self.timedOut = timedOut
        self.pageAnswered = pageAnswered
        self.mutationGen = mutationGen
        self.url = url
        self.title = title
        self.observedAt = observedAt
    }
}

/// What a **rows wait** observed (`AGENT-SURFACE.md` §5).
///
/// The targeted form of content-quiet: "a postback that swaps rows does not resolve until the
/// body holds at least `minRows` data rows". `rowCount` is the table's **total** data-row
/// count (the `read_table` cursor's `row_count`), so a footer can never satisfy it, and the
/// wait resolves at `minRows` rather than at a selector matching a footer row — the failure
/// `FIELD-NOTES-12.md` §5 names.
///
/// `timedOut` is an observation, not an error: the postback may genuinely return no rows, and
/// the caller deciding what that means is the point of returning evidence.
public struct RowsObservation: Sendable, Equatable {
    public var tabID: SidebarItemID
    /// The table selector that was waited on, echoed so the evidence names what it is about.
    public var selector: String
    /// The data-row count the table reported at the last answered probe.
    public var rowCount: Int
    /// The minimum the caller asked for.
    public var minRows: Int
    /// Whether any probe was answered.
    public var pageAnswered: Bool
    /// When this state was read.
    public var observedAt: Date
    /// `true` when the wait ended because its budget elapsed rather than because the table held enough rows.
    public var timedOut: Bool

    public init(
        tabID: SidebarItemID,
        selector: String,
        rowCount: Int,
        minRows: Int,
        pageAnswered: Bool,
        observedAt: Date,
        timedOut: Bool
    ) {
        self.tabID = tabID
        self.selector = selector
        self.rowCount = rowCount
        self.minRows = minRows
        self.pageAnswered = pageAnswered
        self.observedAt = observedAt
        self.timedOut = timedOut
    }
}

/// What a **load-state wait** observed (`AGENT-SURFACE.md` §5).
///
/// Both the requested and the observed state are carried, on the same argument `wait_for_navigation`
/// carries `timed_out` beside `is_loading`: the caller's question ("is it `settled`?") and the answer
/// ("it is `loading`") are two facts, and a payload that made the caller compare a field to its own
/// argument to find the answer would be a payload that gets misread. `timedOut` is the comparison, stated.
///
/// `url` and `title` are page-authored, so the result carries `provenance: pageContent` exactly as
/// `wait_for_navigation`'s does.
public struct LoadStateObservation: Sendable, Equatable {
    public var tabID: SidebarItemID
    /// The state the caller asked for.
    public var requestedState: AgentLoadState
    /// The state actually observed when the wait ended.
    public var observedState: AgentLoadState
    /// The address the engine last reported.
    public var url: String?
    /// The page's own title, falling back to the sidebar's stored label.
    public var title: String
    /// When this state was read.
    public var observedAt: Date
    /// `true` when the wait ended because its budget elapsed, so `observedState != requestedState`.
    public var timedOut: Bool

    public init(
        tabID: SidebarItemID,
        requestedState: AgentLoadState,
        observedState: AgentLoadState,
        url: String?,
        title: String,
        observedAt: Date,
        timedOut: Bool
    ) {
        self.tabID = tabID
        self.requestedState = requestedState
        self.observedState = observedState
        self.url = url
        self.title = title
        self.observedAt = observedAt
        self.timedOut = timedOut
    }
}

/// Why a wait could not be **started**.
///
/// Typed and separate from ``AgentNavigationWaitError``, exactly as the page read/action errors are
/// separate from each other: this is the vocabulary of a *different* pair of waits, and each case is a
/// distinguishable fact so a caller retries the right thing. It mirrors the navigation wait's
/// preconditions — the same scope rule (`SECURITY-REVIEW.md` SR-2), the same kind check — and adds the
/// two facts only these waits can meet: a tab with no browser to ask about a selector, and a selector
/// that is not valid CSS.
public enum AgentWaitError: Error, Equatable, Sendable, CustomStringConvertible {
    case noSuchItem(SidebarItemID)
    /// The item is in someone else's space — in practice, the user's. A session may not wait on a tab it
    /// may not touch (SR-2).
    case foreignItem(SidebarItemID)
    /// The item is an easel, a note or a document: it will never load or match anything.
    case notATab(SidebarItemID)
    /// A tab exists but has no live browser, so there is no page to ask about a selector.
    ///
    /// Distinct from a timeout because the response differs: this one is *refused*, not waited for.
    /// Waiting will not create the browser, for the same reason the page reads do not; navigate the tab
    /// first.
    case noBrowser(SidebarItemID)
    /// The selector is not valid CSS, as the page's own `querySelector` reported.
    ///
    /// Refused at once rather than spending the budget: a syntax error is a caller mistake with an
    /// immediate repair, and reporting it as "matched nothing" would send the caller into a full wait for
    /// something no amount of waiting can fix.
    case invalidSelector(String)
    /// A frame id no longer exists in this tab.
    case noSuchFrame(String)

    public var description: String {
        switch self {
        case .noSuchItem(let id):
            "No tab with id \(id). Call list_tabs to see the ids that exist."
        case .foreignItem(let id):
            "Tab \(id) is not in this session's own space, so it cannot be waited on. This session may only wait on tabs it opened."
        case .notATab(let id):
            "Item \(id) is not a web page, so it has no page to wait for."
        case .noBrowser(let id):
            "Tab \(id) has no live browser yet — nothing has displayed it, and waiting will not create one. Navigate it first, then wait."
        case .invalidSelector(let selector):
            "'\(selector)' is not a valid CSS selector, so the page cannot match anything with it. Fix the selector rather than waiting."
        case .noSuchFrame(let frameID):
            "No frame with id \(frameID) in this tab any more. Call list_frames to read the current frames."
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
///
/// It carries **three** waits — navigation, selector and load state (`AGENT-SURFACE.md` §5) — because
/// they share everything that matters: the same scope rule, the same "evidence, not a boolean"
/// discipline, and the same refusal to treat a budget running out as an error. They differ only in the
/// predicate each waits on.
@MainActor
public protocol AgentNavigationObserving: AnyObject {
    /// Waits until the tab settles, or until `timeout` elapses, and reports what was observed either
    /// way. Throws only when the wait *cannot be attempted* — an unknown id, a foreign tab, a not-a-page
    /// — never merely because time ran out: a timeout is an observation (`timedOut`), not an error.
    func agentWaitForNavigation(itemID: SidebarItemID, timeout: Duration) async throws -> NavigationObservation

    /// Waits until `selector` matches an **addressable** element, or until `timeout` elapses, and reports
    /// what was observed either way (`AGENT-SURFACE.md` §5: evidence, not a boolean).
    ///
    /// The matcher is the page's own `document.querySelector`, which is the vocabulary an agent can build
    /// from a distilled DOM, and the "there" it waits on has the acting verbs' meaning: an element with a
    /// **positive-area box**, because a click needs a point and an invisible element has nothing to offer.
    /// The report therefore distinguishes a selector that matched nothing from one that matched a hidden
    /// element, via ``SelectorObservation/matched`` and ``SelectorObservation/found``.
    ///
    /// Throws only when the wait *cannot be attempted*: an unknown id, a foreign tab, a not-a-page, a tab
    /// with no browser to ask, or an invalid CSS selector (which is a caller error, and must not consume
    /// the budget). A budget running out is an observation, never an error.
    func agentWaitForSelector(itemID: SidebarItemID, selector: String, timeout: Duration) async throws -> SelectorObservation

    /// The frame-addressed selector wait. `frameID == nil` is the top document.
    func agentWaitForSelector(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        timeout: Duration
    ) async throws -> SelectorObservation

    /// Waits until the document's **mutation counter holds still** for `quiet` (no DOM mutation
    /// for the window), or until `timeout` elapses, and reports what was observed either way.
    /// `timedOut` is an observation, never an error.
    func agentWaitForContentQuiet(itemID: SidebarItemID, quiet: Duration, timeout: Duration) async throws -> ContentQuietObservation

    /// Waits until the table `selector` holds at least `minRows` **data** rows (a `tfoot` row
    /// never counts), or until `timeout` elapses, and reports the count observed either way.
    /// `timedOut` is an observation, never an error.
    func agentWaitForRows(
        itemID: SidebarItemID,
        selector: String,
        minRows: Int,
        timeout: Duration
    ) async throws -> RowsObservation

    /// Waits until the tab's load state is `state`, or until `timeout` elapses, and reports the state it
    /// observed (`AGENT-SURFACE.md` §5).
    ///
    /// The vocabulary is only what the engine actually reports (``AgentLoadState``): `settled` and
    /// `loading`, derived from `EngineNavigationState.isLoading`. Richer states other tools name
    /// (`domcontentloaded`, `networkidle`) are refused upstream as unavailable rather than faked here.
    ///
    /// This is the *current-state* question, and that is the honest distinction from
    /// ``agentWaitForNavigation(itemID:timeout:)``: that one is the act-loop primitive, asked after a
    /// navigation has been caused, and it reports where the tab ended up (its URL and title); this one has
    /// no navigation in mind at all — it waits for the tab to *be* in a state and reports the state it
    /// observed. Throws only when the wait cannot be attempted, never on a timeout.
    func agentWaitForLoadState(itemID: SidebarItemID, state: AgentLoadState, timeout: Duration) async throws -> LoadStateObservation
}

public extension AgentNavigationObserving {
    func agentWaitForSelector(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        timeout: Duration
    ) async throws -> SelectorObservation {
        guard frameID == nil else { throw AgentWaitError.noSuchFrame(frameID ?? "") }
        return try await agentWaitForSelector(itemID: itemID, selector: selector, timeout: timeout)
    }

    /// Default: a backend that cannot observe content must say so rather than claim a page is
    /// quiet. Controllers override this; test doubles inherit the honest refusal.
    func agentWaitForContentQuiet(
        itemID: SidebarItemID, quiet: Duration, timeout: Duration
    ) async throws -> ContentQuietObservation {
        throw AgentWaitError.noBrowser(itemID)
    }

    /// Default: a backend that cannot read tables must say so rather than report zero rows.
    func agentWaitForRows(
        itemID: SidebarItemID, selector: String, minRows: Int, timeout: Duration
    ) async throws -> RowsObservation {
        throw AgentWaitError.noBrowser(itemID)
    }
}
