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
    /// The **byte** offset this read started at, as the page applied it.
    ///
    /// Usually the caller's `offset`. It differs only when a hostile or stale offset landed inside a
    /// UTF-8 sequence and the page advanced to the next character boundary rather than emit `U+FFFD`.
    public var offset: Int
    /// `offset` + the UTF-8 length of ``text`` — the token to pass back as the next `offset`.
    ///
    /// A stored fact, not a caller's arithmetic: `capByBytes` can walk back over a partial sequence,
    /// so `offset + requestedBytes` and `offset + returnedBytes` differ by exactly the byte that must
    /// not be dropped or repeated. On a stale refusal this is `0` — a moved document cannot be
    /// resumed at the old offset.
    public var nextOffset: Int
    /// How many bytes the page says its whole text is. Page-authored, and used only as a signal.
    public var totalBytes: Int
    /// The document's mutation generation as of this read (DEC-21) — the token the next read carries.
    public var mutationGen: Int
    /// Non-`nil` **iff** the caller's token no longer matched, and then the page's current generation.
    ///
    /// This is what keeps a refusal from being mistaken for the end of the document: the text is
    /// empty because nothing was read, not because there is nothing to read.
    public var staleMutationGen: Int?
    /// A bot challenge or refusal this navigation landed on, when the page's own title and text
    /// match a conservative signal. `nil` means "no evidence", not "ordinary".
    ///
    /// Reported on the read rather than as an error: the page answered, and its text is still what
    /// the page says. The caller decides whether to wait, hand off, or stop.
    public var challenge: PageChallenge?
    /// Whether this session's authority over the tab changed while the read was waiting (WS-U3).
    ///
    /// A read that this flag is `false` for was the read it authorised: authority held for the
    /// whole call. `true` means the person took over (or paused, or handed the tab back) *during*
    /// the read, so the data is what the page showed when asked, not a licence to act next — the
    /// next write still validates fresh (`freshReadRequired` included). Present as a fact on the
    /// value, never as an error: losing the data because a person focused the tab is the failure
    /// `FIELD-NOTES-12.md` §7 names.
    public var staleAuthority: Bool
    /// Whether the document was replaced (a navigation) while the read was waiting.
    ///
    /// `true` means the bytes may describe the document that just left, so a cursor read must
    /// restart from offset 0 rather than resume — the document token (`mutationGen` mismatch)
    /// already refuses that loudly; this flag says it on reads with no token too.
    public var documentChanged: Bool

    public init(
        text: String,
        isTruncated: Bool,
        title: String,
        url: String?,
        offset: Int = 0,
        nextOffset: Int = 0,
        totalBytes: Int = 0,
        mutationGen: Int = 0,
        staleMutationGen: Int? = nil,
        challenge: PageChallenge? = nil,
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.text = text
        self.isTruncated = isTruncated
        self.title = title
        self.url = url
        self.offset = offset
        self.nextOffset = nextOffset
        self.totalBytes = totalBytes
        self.mutationGen = mutationGen
        self.staleMutationGen = staleMutationGen
        self.challenge = challenge
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }

    /// The four outcomes a caller must be able to tell apart without guessing.
    ///
    /// Empty text alone would mean "the document is empty", "you are at the end", and "your token is
    /// stale, nothing was read" at the same time; the status names which one it is.
    public var status: EnginePageText.Status {
        if staleMutationGen != nil { return .stale }
        if totalBytes == 0 { return .empty }
        return isTruncated ? .more : .end
    }
}

/// What a distilled read of a page came back with.
///
/// The structural counterpart of ``AgentPageText``: where that carries the page's *prose*, this carries
/// its *shape* — title, language, headings and links — which is the cheapest useful thing an agent can
/// read first. Every field is page-authored. The title and language a page writes, the address a page
/// navigates itself to, the headings it declares and the links it offers are all choices the page made,
/// which is why the tool result built from this carries `provenance: pageContent` and none of it is an
/// instruction (`AGENT-SURFACE.md` §11).
///
/// The two facts that are ours are `nodeCount` and `isTruncated`, and both are the **read's**: they
/// describe where the script stopped walking the DOM, not anything the page asserted. Carrying
/// `isTruncated` explicitly is the point of the value type — a caller that received a partial structure
/// and was not told would read it as the whole page.
public struct AgentDistilledPage: Sendable, Equatable {
    /// The page's own title, empty while a page has none.
    public var title: String
    /// The document language the page declares (`<html lang>`), or `nil` when it declares none.
    public var lang: String?
    /// The address the page reported for itself, which is where it navigated to.
    public var url: String?
    /// Every heading the page offered, up to the node bound the caller asked for.
    public var headings: [EngineDistilledDOM.Heading]
    /// Every link the page offered, up to the node bound the caller asked for.
    public var links: [EngineDistilledDOM.Link]
    /// How many structural nodes the page considered before it stopped — at most the caller's bound.
    public var nodeCount: Int
    /// Whether the page had more structure than the bound allowed, so `headings` and `links` are a
    /// **prefix**.
    public var isTruncated: Bool
    public var staleAuthority: Bool
    public var documentChanged: Bool

    public init(
        title: String,
        lang: String?,
        url: String?,
        headings: [EngineDistilledDOM.Heading],
        links: [EngineDistilledDOM.Link],
        nodeCount: Int,
        isTruncated: Bool,
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.title = title
        self.lang = lang
        self.url = url
        self.headings = headings
        self.links = links
        self.nodeCount = nodeCount
        self.isTruncated = isTruncated
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }
}

/// What a read of a page's addressable elements came back with.
///
/// The acting counterpart of ``AgentDistilledPage``: where that carries the page's *shape*, this carries
/// the elements an agent could click or type into — and, for a scoped read, plain nodes a person could
/// click — each with the page's own handle for it, a role, its text and its viewport box. Every field is
/// page-authored (an element's text is the page's, and its position is where the page laid it out), so
/// the tool result built from this carries `provenance: pageContent`.
///
/// `isTruncated` is the one fact that is ours, and it is the **read's**: it says the script stopped at
/// the bound rather than that the page has only this many elements. Carrying it explicitly is the point
/// of the value type — a caller handed a prefix and not told would read it as the whole list.
///
/// A handle is the page's own address for an element, so **handles are stable only while the DOM is**;
/// a re-render invalidates some of them and the honest response is to re-read. That limit is documented
/// on the tool as well, so a caller meets it before it writes the caching bug.
public struct AgentPageElements: Sendable, Equatable {
    /// Every addressable element the page offered, in DOM order, up to the bound the caller asked for.
    public var elements: [EngineElementHandles.Element]
    /// Whether the page had more addressable elements than the bound allowed, so `elements` is a
    /// **prefix**.
    public var isTruncated: Bool
    /// The document's mutation generation as of this read (DEC-21) — the counter the page's own
    /// observer increments per child-list/text mutation batch.
    ///
    /// Carried here because this value type is the one read *result* every consumer sees: the change
    /// diff compares it across an action and the settle loop polls it, and `documentVersion` cannot
    /// do either (it moves only on the navigation-start edge, so an SPA re-render leaves it flat).
    /// Per-document, so it is compared for inequality, never magnitude. Defaulted so existing
    /// constructors — including backends that cannot report it — are unchanged, and `0` reads as
    /// "a document that never moved".
    public var mutationGen: Int
    /// The viewport the elements' `inViewport`/`isClipped` flags were judged against, **once per read**,
    /// in **content-view points** — the same space as each element's `box`.
    ///
    /// `nil` when the page reported none (an older engine, a backend that cannot measure): the flags then
    /// read as the pre-flag assumption and there is no rect to judge them against. That is a different
    /// claim from a `0×0` viewport, which would say every element on the page is clipped.
    ///
    /// It is converted with the boxes (`CefViewportCoordinates`), never separately: a viewport left in CSS
    /// pixels beside point-space boxes would be a rect the page does not have, and on a zoomed-in page it
    /// would be smaller than the boxes it contains.
    public var viewport: EngineViewport?
    /// A challenge or refusal the page looks like, when an **empty** read could not otherwise say
    /// whether there was nothing to act on or nothing loaded yet (`FIELD-NOTES-16.md` §9).
    ///
    /// Absent means no evidence, not "an ordinary page": detection is conservative and the page's
    /// own text remains authoritative. Only an interactive top-document read that found no elements
    /// is classified, so this never contradicts a page that did offer controls.
    public var challenge: PageChallenge?
    public var staleAuthority: Bool
    public var documentChanged: Bool

    public init(
        elements: [EngineElementHandles.Element],
        isTruncated: Bool,
        mutationGen: Int = 0,
        viewport: EngineViewport? = nil,
        challenge: PageChallenge? = nil,
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.elements = elements
        self.isTruncated = isTruncated
        self.mutationGen = mutationGen
        self.viewport = viewport
        self.challenge = challenge
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }
}

/// One table's data rows, as a read returned them.
///
/// The row-aware counterpart of ``AgentPageElements``: where that carries the elements an agent could
/// act on, this carries the **data** a table holds — headers, cells, spans and the paging cursor.
/// Every field the page authored (header text, cell text, the spans it declared) is page content, so
/// the tool result built from this carries `provenance: pageContent`.
///
/// `rowCount`, `nextOffset`, `mutationGen` and `isTruncated` are the read's own facts. `nextOffset` is
/// the only honest way to ask for the next page: the engine is what knows which rows survived the
/// same-`tbody` rule and the byte budget, so a caller computing `offset + limit` itself would skip rows
/// whenever the budget stopped the read early.
///
/// Row handles, when requested, are the page's own addresses for the `<tr>` elements — stable only
/// while the DOM is, exactly as element handles are — and each carries the frame it came from so a
/// click re-enters the right document.
public struct AgentTable: Sendable, Equatable {
    /// The header cells, in column order. Empty for a table that declares none.
    public var headers: [String]
    /// The data rows returned by this call, each a list of cells in document order.
    public var rows: [[EngineTable.Cell]]
    /// How many data rows the table has — not how many were returned.
    public var rowCount: Int
    /// The offset to pass next to continue where this read stopped. Always a row start.
    public var nextOffset: Int
    /// The document's mutation generation as of this read (DEC-21).
    public var mutationGen: Int
    /// Whether more data rows exist than this call returned.
    public var isTruncated: Bool
    /// One handle per returned row, aligned with ``rows``; empty unless the caller asked for them.
    public var rowHandles: [EngineTable.RowHandle]
    public var staleAuthority: Bool
    public var documentChanged: Bool

    public init(
        headers: [String],
        rows: [[EngineTable.Cell]],
        rowCount: Int,
        nextOffset: Int,
        mutationGen: Int = 0,
        isTruncated: Bool,
        rowHandles: [EngineTable.RowHandle] = [],
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.headers = headers
        self.rows = rows
        self.rowCount = rowCount
        self.nextOffset = nextOffset
        self.mutationGen = mutationGen
        self.isTruncated = isTruncated
        self.rowHandles = rowHandles
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }
}

/// The answer to a literal search of a page's rendered text.
///
/// The counterpart of ``AgentTable`` for prose: where that carries a table's rows, this carries the
/// occurrences of one literal string with the text around them. Every field the page authored — the
/// `before`, the `match` and the `after` — is page content, so a result built from this carries
/// `provenance: pageContent`: a snippet is the page talking, and a snippet that reads as an
/// instruction is still data.
///
/// `total` and `isTruncated` are the read's own facts, and they are deliberately different claims:
/// `total` is how many occurrences the document has, `isTruncated` says this list is a prefix of
/// them. A caller that received only `matches` could not tell "the page says this twice" from "you
/// asked for two of nine".
public struct AgentGrep: Sendable, Equatable {
    /// The occurrences returned, in document order, at most the caller's match bound.
    public var matches: [EngineGrepMatch]
    /// How many occurrences the document has — not how many were returned.
    public var total: Int
    /// Whether more occurrences exist than this call returned.
    public var isTruncated: Bool
    public var staleAuthority: Bool
    public var documentChanged: Bool

    public init(matches: [EngineGrepMatch], total: Int, isTruncated: Bool, staleAuthority: Bool = false, documentChanged: Bool = false) {
        self.matches = matches
        self.total = total
        self.isTruncated = isTruncated
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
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
    /// The tab has a live browser but nothing renders it, so there are no pixels to capture.
    ///
    /// Distinct from ``noBrowser(_:)``: that tab has never been displayed, while this one has a browser
    /// whose view is not in a window. The fix belongs to a person — display the tab — because pixels
    /// only exist where the app is actually drawing.
    case noPixels(SidebarItemID)
    /// The selector matched no field.
    case noSuchField(String)
    /// The selector matched more than one field; the count is the page's own answer.
    case ambiguousField(String, Int)
    /// The field exists but must not be read: a password or file input, or a non-form element.
    case fieldRefused(String)
    /// The selector matched no table, so there are no rows to read.
    ///
    /// Distinct from ``notATable(_:)`` and from ``noSuchField(_:)``: nothing matched at all, which is a
    /// selector to widen rather than an element to re-identify — and a form field is not a table, so
    /// reusing that case would send a caller looking for the wrong kind of node.
    case noSuchTable(String)
    /// The selector matched an element that is **not** a `<table>`, so there are no rows to read.
    ///
    /// Distinct from ``noSuchTable(_:)``: the selector worked and found the wrong kind of thing. A
    /// caller that was told "no such table" would widen a selector that was never the problem.
    case notATable(String)
    /// A frame id no longer exists in this tab. Never a silent fallback to the top document.
    case noSuchFrame(String)
    /// The caller's CSS selector is not valid CSS, so the page refused to match it.
    ///
    /// Distinct from "matched nothing": the parser never ran, and the repair is in the selector.
    case invalidSelector(String)
    /// This backend cannot enumerate a caller-supplied selector's matches.
    ///
    /// Distinct from ``unsupported`` (a whole read this backend does not implement) and from an empty
    /// list: the unscoped read may work while a scoped one does not.
    case scopedReadUnsupported
    /// This backend cannot read form fields.
    case unsupported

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
        case .noPixels(let id):
            "Tab \(id) is not currently rendered, so it has no pixels to capture. Display the tab and try again."
        case .noSuchField(let selector):
            "No form field matches \(selector). Re-read the page and use a selector that matches one element."
        case .ambiguousField(let selector, let count):
            "\(selector) matches \(count) form fields. Use a selector that matches exactly one."
        case .fieldRefused(let reason):
            "This field cannot be read: \(reason)."
        case .noSuchTable(let selector):
            selector.isEmpty
                ? "This document has no table to read."
                : "No table matches \(selector). Re-read the page, or omit the selector to read the document's first table."
        case .notATable(let selector):
            "\(selector) matches an element that is not a table, so it has no rows to read. Use a selector that matches a <table>."
        case .noSuchFrame(let frameID):
            "No frame with id \(frameID) in this tab any more. Call list_frames to read the current frames; a navigation replaces ids."
        case .invalidSelector(let selector):
            "\(selector) is not valid CSS: the page's own parser refused it, so no element was matched. Fix the selector."
        case .scopedReadUnsupported:
            "This backend cannot enumerate a CSS selector's matches. Use get_dom_outline with wait_for_selector for a single element, or the unscoped element read; the page itself is fine."
        case .unsupported:
            "This backend cannot answer this read: the capability is not implemented for this browser."
        }
    }
}

/// A bounded outline of a page's top document.
///
/// Every field is page-authored — a tag, a class, a label and a text are all choices the page made —
/// so a result built from this carries `provenance: pageContent`, exactly like the text read. The
/// `nodeCount` and `isTruncated` are the read's own facts, not the page's.
public struct AgentDOMOutline: Sendable, Equatable {
    /// The elements, in document order, at most the requested bound.
    public var nodes: [EngineDistilledDOM.OutlineNode]
    /// How many elements the page considered before it stopped.
    public var nodeCount: Int
    /// Whether the page had more elements than the bound allowed, so `nodes` is a prefix.
    public var isTruncated: Bool
    /// The page's own title.
    public var title: String
    /// The address the page reported for itself.
    public var url: String?
    /// The viewport the nodes' `inViewport`/`isClipped` flags were judged against, **once per read**, in
    /// **CSS pixels** — the same space as each node's `x`/`y`/`width`/`height`.
    ///
    /// The asymmetry with ``AgentPageElements/viewport`` is deliberate and is not a bug to normalise: an
    /// outline's coordinates are delivered as the page measured them, while an element's box is converted
    /// to content-view points for native input. Each viewport is therefore in its own report's space, and
    /// comparing one against the other's boxes is a unit error, not a reading.
    ///
    /// `nil` when the page reported none, which is a different claim from a `0×0` viewport.
    public var viewport: EngineViewport?
    public var staleAuthority: Bool
    public var documentChanged: Bool

    public init(
        nodes: [EngineDistilledDOM.OutlineNode],
        nodeCount: Int,
        isTruncated: Bool,
        title: String,
        url: String?,
        viewport: EngineViewport? = nil,
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.nodes = nodes
        self.nodeCount = nodeCount
        self.isTruncated = isTruncated
        self.title = title
        self.url = url
        self.viewport = viewport
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }
}

/// What a screenshot of a page came back with.
///
/// The image is page-authored in its entirety: the page decided every pixel. That is why the tool
/// result built from this carries `provenance: pageContent`, and why an image is not more trustworthy
/// than text — it is the same untrusted surface, rendered.
///
/// The dimensions describe the PNG as returned (after any downscale), not the viewport's device
/// pixels, so a caller can reason about what it received without decoding the image first.
public struct AgentPageScreenshot: Sendable, Equatable {
    /// PNG bytes, already bounded by the requested long edge.
    public var png: Data
    /// Width of the returned image in pixels.
    public var pixelWidth: Int
    /// Height of the returned image in pixels.
    public var pixelHeight: Int
    /// The page's own title, as the engine last reported it.
    public var title: String
    /// The address the engine last reported for the tab.
    public var url: String?
    /// The document's CSS height, when a full-page capture measured it.
    public var pageHeight: Int?
    /// The CSS height actually captured, after the clamp.
    public var capturedHeight: Int?
    public var staleAuthority: Bool
    public var documentChanged: Bool
    /// Whether the document was taller than the capture.
    public var isTruncated: Bool
    /// The captured area's size in **CSS pixels**, when the engine measured it.
    ///
    /// `pixelWidth`/`pixelHeight` are the delivered image's pixels, after any downscale. For a
    /// **viewport** capture, a screenshot pixel converts to the CSS point `click_at` takes with
    /// `cssWidth / pixelWidth`. For a **full-page** capture the height is the document's, so y is
    /// document-relative rather than a viewport point (`FIELD-NOTES-10.md` §2).
    public var cssWidth: Int?
    public var cssHeight: Int?

    public init(
        png: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        title: String,
        url: String?,
        pageHeight: Int? = nil,
        capturedHeight: Int? = nil,
        isTruncated: Bool = false,
        cssWidth: Int? = nil,
        cssHeight: Int? = nil,
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.png = png
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.title = title
        self.url = url
        self.pageHeight = pageHeight
        self.capturedHeight = capturedHeight
        self.isTruncated = isTruncated
        self.cssWidth = cssWidth
        self.cssHeight = cssHeight
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }
}

/// One form field's own state, read without acting on it.
///
/// `value` is page-authored — even when the caller wrote it earlier, the page has kept (or rewritten)
/// whatever is there now — so the tool result built from this carries `provenance: pageContent`.
/// `valueLength` is the field's **whole** UTF-8 length before the caller's cap, so `isTruncated` can
/// say "this is a prefix" rather than implying the field is short.
public struct AgentPageField: Sendable, Equatable {
    public var selector: String
    public var tag: String
    public var type: String?
    public var value: String
    public var valueLength: Int
    public var isTruncated: Bool
    public var checked: Bool?
    public var selected: [String]?
    public var staleAuthority: Bool
    public var documentChanged: Bool

    public init(
        selector: String,
        tag: String,
        type: String?,
        value: String,
        valueLength: Int,
        isTruncated: Bool,
        checked: Bool?,
        selected: [String]?,
        staleAuthority: Bool = false,
        documentChanged: Bool = false
    ) {
        self.selector = selector
        self.tag = tag
        self.type = type
        self.value = value
        self.valueLength = valueLength
        self.isTruncated = isTruncated
        self.checked = checked
        self.selected = selected
        self.staleAuthority = staleAuthority
        self.documentChanged = documentChanged
    }
}

/// The result of writing one form field.
///
/// `verified` means the field read back the value that was written. It does **not** mean the page's
/// framework accepted it: a framework that rewrites the field on its own listener yields
/// `verified: false`, and the caller must report that rather than claim success.
public struct AgentPageFieldWrite: Sendable, Equatable {
    public var selector: String
    public var tag: String
    public var type: String?
    public var valueLength: Int
    public var events: [String]
    public var verified: Bool
    public var reason: String?

    public init(
        selector: String,
        tag: String,
        type: String?,
        valueLength: Int,
        events: [String],
        verified: Bool,
        reason: String?
    ) {
        self.selector = selector
        self.tag = tag
        self.type = type
        self.valueLength = valueLength
        self.events = events
        self.verified = verified
        self.reason = reason
    }
}

/// One document in a tab's frame tree, as the agent surface reports it.
///
/// `url` and `name` are page-authored. `id` is opaque and per-document: it is replaced on navigation,
/// so a stale id is reported as absent rather than resolving to whatever now occupies the slot.
public struct AgentFrame: Sendable, Equatable {
    public var id: String
    public var parentID: String?
    public var name: String
    public var url: String
    public var isMain: Bool
    public var isSameOriginAsTop: Bool

    public init(
        id: String,
        parentID: String?,
        name: String,
        url: String,
        isMain: Bool,
        isSameOriginAsTop: Bool
    ) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.url = url
        self.isMain = isMain
        self.isSameOriginAsTop = isSameOriginAsTop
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
///
/// **Reads are leased, writes are not** (WS-U3, `FIELD-NOTES-12.md` §7). A read captures the
/// cooperation generation and the tab's authority at authorisation; if either moves *while the
/// read is waiting* — the person focuses the tab, pauses, or a navigation replaces the document —
/// the read still returns its data, with `staleAuthority`/`documentChanged` on the value, instead
/// of throwing `staleAuthority` and discarding a call that already waited. A *write* during a
/// takeover still throws: a person's control stops the next mutation, not just labels it. And the
/// lease never launders into authority: `staleAuthority == true` means the next write must
/// re-validate, fresh-read included.
@MainActor
public protocol AgentPageReading: AnyObject {
    /// The rendered text of a tab, capped at `maxBytes` **UTF-8 bytes**.
    ///
    /// Implementations must honour `timeout` themselves and throw ``AgentPageReadError/timedOut(_:)``
    /// rather than waiting forever: a read that never returns is indistinguishable, from the caller's
    /// side, from a browser that has died.
    func agentPageText(itemID: SidebarItemID, maxBytes: Int, timeout: Duration) async throws -> AgentPageText

    /// The structure of a tab's page, bounded to `maxNodes` structural nodes.
    ///
    /// The same contract as ``agentPageText(itemID:maxBytes:timeout:)`` in every respect that matters:
    /// it throws the same typed errors, the same scope rule applies, and it must honour `timeout` itself
    /// rather than waiting forever. What differs is the bound — a **node count**, not a byte budget — and
    /// the reason is the framing: a page reports its structure as JSON, and a JSON body cut to a byte
    /// budget is not JSON. So the bound is applied where the page walks its own DOM (`isTruncated` says
    /// whether it stopped early), and the result is a prefix the caller is *told* about, never a body that
    /// silently failed to parse.
    func agentDistilledPage(
        itemID: SidebarItemID,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage

    /// The elements of a tab's page an agent can act on, bounded to `maxHandles` elements.
    ///
    /// The same contract as ``agentDistilledPage(itemID:maxNodes:timeout:)`` in every respect that
    /// matters: it throws the same typed errors (`noSuchItem`, `foreignItem`, `notAPage`, `noBrowser`,
    /// `timedOut`), the same scope rule applies, and it must honour `timeout` itself rather than waiting
    /// forever. What differs is *what* is read and what it is for: each element comes back with the
    /// page's own handle for it, a role, its text and its viewport box — the raw material `click` and
    /// `type_text` build on, not a description for a person. Like the distilled read it is bounded by a
    /// **count** the page's script enforces, never a byte cap in transit.
    ///
    /// Handles are stable only while the DOM is; a re-render invalidates some of them, and the honest
    /// response is to re-read. That limit is documented on the tool as well, so a caller meets it before
    /// it writes the caching bug.
    func agentPageElements(
        itemID: SidebarItemID,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements

    /// The same read, narrowed to one CSS selector's matches.
    ///
    /// `scopeSelector == nil` is the interactive read above, byte-identical. A non-`nil` selector asks
    /// the page for **every visible element that matches**, including one a person could click but an
    /// accessibility role would never advertise — the plain-text row in a file listing or report table
    /// (`FIELD-NOTES-10.md` §1). That is the batch form of `get_dom_outline` → `wait_for_selector`:
    /// one handle per row instead of a selector that matches every row.
    ///
    /// A selector the page cannot parse is ``AgentPageReadError/invalidSelector(_:)``, never an empty
    /// list. An empty list means the selector was valid and the document has no such node.
    func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        scopeSelector: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements

    /// A bounded outline of a tab's **top document**: tag, id, classes, role, label, own text and box
    /// for each element, in document order.
    ///
    /// The counterpart of `screenshot` for structure. Where an image shows where a control *is*, an
    /// outline says what it *is* — enough to write a CSS selector and then act with
    /// `wait_for_selector` + `click`, instead of guessing coordinates at a surface whose controls carry
    /// no accessible name. Both are `read:page`, and both are page content.
    ///
    /// Bounded by a **node count** like ``agentDistilledPage(itemID:maxNodes:timeout:)``, and it must
    /// honour `timeout` itself.
    func agentDOMOutline(
        itemID: SidebarItemID,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline

    /// The pixels a tab is showing, as a PNG the caller can look at.
    ///
    /// The same rules as ``agentPageText(itemID:maxBytes:timeout:)`` apply — the same typed errors, the
    /// same scope rule, and the timeout is the implementation's to honour — with one addition that is
    /// the whole point of the verb: a tab that is not rendered has **no pixels**, and that is refused
    /// (``AgentPageReadError/noPixels(_:)``) rather than answered with a blank image. A blank image is
    /// a picture of a white page, and a caller cannot tell it from a page that is actually blank.
    ///
    /// Every pixel is page-authored — the page decided what to draw — so a result built from this
    /// carries `provenance: pageContent` exactly as the text read does. `maxPixelSize` bounds the long
    /// edge of the returned image; the implementation may downscale, and must never upscale.
    func agentPageScreenshot(
        itemID: SidebarItemID,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot

    /// The full-page form. `fullPage == false` is the viewport capture above.
    func agentPageScreenshot(
        itemID: SidebarItemID,
        fullPage: Bool,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot

    /// The tab's own console messages, newest last, bounded to `limit` and filtered to `level` or
    /// above. The same scope rule as the other page reads; a backend with no buffer throws
    /// ``AgentPageReadError/unsupported`` rather than answering with an empty list.
    func agentConsoleLog(
        itemID: SidebarItemID,
        limit: Int,
        level: EngineConsoleLevel?,
        timeout: Duration
    ) async throws -> EngineConsoleLog

    /// Exactly one form field's value and state, capped at `maxBytes` UTF-8 bytes.
    ///
    /// The same scope rule and typed errors as the other reads, plus the field-specific ones: zero
    /// matches is ``AgentPageReadError/noSuchField(_:)``, more than one is
    /// ``AgentPageReadError/ambiguousField(_:_:)`` with the page's count, and a password or file
    /// input is ``AgentPageReadError/fieldRefused(_:)``. The repair for an ambiguous selector is a
    /// more specific selector, never "use the first".
    func agentPageField(
        itemID: SidebarItemID,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField

    /// One table's data rows, paged by row offset.
    ///
    /// The row-aware read: a caller that describes rows by position cannot express "the data rows",
    /// because a `tfoot` row is the first child of *its* parent too (`FIELD-NOTES-12.md` §4). This read
    /// answers the question the selector could not — a data row is a `tr` whose parent is the table's
    /// own `tbody` — and pages the answer with a cursor the **engine** computed.
    ///
    /// The same scope rule and typed errors as the other reads, plus three of its own:
    /// ``AgentPageReadError/noSuchTable(_:)`` when the selector matches nothing,
    /// ``AgentPageReadError/notATable(_:)`` when it matches something that is not a table, and
    /// ``AgentPageReadError/invalidSelector(_:)`` when the page's own parser refused it.
    ///
    /// `query.offset` must be the `nextOffset` of the previous call rather than `offset + limit`:
    /// the engine stops early when its byte budget runs out, and only it knows where it stopped.
    func agentPageTable(
        itemID: SidebarItemID,
        query: EngineTableQuery,
        timeout: Duration
    ) async throws -> AgentTable

    /// The occurrences of one **literal** string in a tab's rendered text, with context.
    ///
    /// The search runs page-side — the whole point of the verb is that a large page is searched
    /// without being returned — so what crosses the seam is the bounded match list, not the document.
    /// The same scope rule and typed errors as the other reads apply, and the implementation must
    /// honour `timeout` itself rather than waiting forever.
    ///
    /// **Literal only, and no pattern argument.** A regex engine fed a caller's pattern is a ReDoS
    /// surface on a page we do not control; a query that looks like a regex is searched for
    /// literally. `query.maxMatches` bounds the list and `AgentGrep.isTruncated` says whether it was
    /// cut, while `AgentGrep.total` stays the document's own count.
    func agentPageGrep(
        itemID: SidebarItemID,
        query: EngineGrepQuery,
        timeout: Duration
    ) async throws -> AgentGrep

    /// Every frame in the tab's current frame tree, main frame included.
    func agentPageFrames(
        itemID: SidebarItemID,
        maxFrames: Int,
        timeout: Duration
    ) async throws -> [AgentFrame]

    /// The frame-addressed reads. `frameID == nil` is the top document, exactly as the unaddressed
    /// methods are; a non-nil id that is no longer present throws ``AgentPageReadError/noSuchFrame(_:)``.
    ///
    /// `agentPageText`'s `offset` is a **byte** offset into the page's UTF-8 text, and
    /// `expectedMutationGen` is the `mutation_gen` the previous page's result carried. `nil` means a
    /// first read and is never refused; a token that no longer matches is refused with the current
    /// offset and generation rather than silently shifted (DEC-22). The shorter forms are thin
    /// wrappers that pass `offset: 0, expectedMutationGen: nil`.
    func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText

    /// The same cursor read with the option-list policy made explicit.
    ///
    /// `includeOptionLists == false` collapses a long `<select>` option list to one summary line, so
    /// the caller reads the form rather than its country-code picker. A backend that cannot collapse
    /// inherits the default below and returns the uncollapsed text.
    func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async throws -> AgentPageText
    func agentDistilledPage(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage
    func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements
    func agentDOMOutline(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline
    func agentPageField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField
}

public extension AgentPageReading {
    /// Default: **this backend cannot read tables**, and says so rather than returning an empty table
    /// that would look like a table with no rows.
    func agentPageTable(
        itemID: SidebarItemID,
        query: EngineTableQuery,
        timeout: Duration
    ) async throws -> AgentTable {
        throw AgentPageReadError.unsupported
    }

    /// Default: **this backend cannot search a page**, and says so rather than returning an empty
    /// match list that would look like a page with no such word.
    ///
    /// A default rather than a requirement for the same reason every read above has one: a backend
    /// that cannot answer should not have to write a method that lies, and every existing conformer —
    /// including the test doubles — keeps compiling while being honest about what it can do.
    func agentPageGrep(
        itemID: SidebarItemID,
        query: EngineGrepQuery,
        timeout: Duration
    ) async throws -> AgentGrep {
        throw AgentPageReadError.unsupported
    }

    /// Default: **this backend cannot read form fields**, and says so rather than returning a blank
    /// value that would look like an empty field.
    func agentPageField(
        itemID: SidebarItemID,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField {
        throw AgentPageReadError.unsupported
    }

    /// Default: **this backend cannot enumerate frames**, and says so rather than pretending the tab
    /// has only a main frame.
    func agentPageFrames(
        itemID: SidebarItemID,
        maxFrames: Int,
        timeout: Duration
    ) async throws -> [AgentFrame] {
        throw AgentPageReadError.unsupported
    }

    /// Default: **this backend cannot page**, and says so rather than silently reading from the top.
    ///
    /// A backend that can read a page but not a cursor still conforms: with `offset == 0` and no
    /// token it answers the plain read; a cursor it cannot honour is ``AgentPageReadError/unsupported``,
    /// which is the honest refusal. The frame rule matches the old default exactly, so an older
    /// backend's behaviour is unchanged for every call it could already answer.
    func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        guard offset == 0, expectedMutationGen == nil else { throw AgentPageReadError.unsupported }
        guard frameID == nil else { throw AgentPageReadError.noSuchFrame(frameID ?? "") }
        return try await agentPageText(itemID: itemID, maxBytes: maxBytes, timeout: timeout)
    }

    /// Default: a backend that can read a page but has no option-list policy returns the text it
    /// already produces, rather than refusing a read the caller could previously make.
    func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await agentPageText(
            itemID: itemID,
            frameID: frameID,
            offset: offset,
            expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes,
            timeout: timeout
        )
    }

    /// The frame-addressed form without a cursor, as a thin wrapper over the cursor form.
    func agentPageText(
        itemID: SidebarItemID,
        frameID: String?,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageText {
        try await agentPageText(
            itemID: itemID,
            frameID: frameID,
            offset: 0,
            expectedMutationGen: nil,
            maxBytes: maxBytes,
            timeout: timeout
        )
    }

    func agentDistilledPage(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDistilledPage {
        guard frameID == nil else { throw AgentPageReadError.noSuchFrame(frameID ?? "") }
        return try await agentDistilledPage(itemID: itemID, maxNodes: maxNodes, timeout: timeout)
    }

    func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        guard frameID == nil else { throw AgentPageReadError.noSuchFrame(frameID ?? "") }
        return try await agentPageElements(itemID: itemID, maxHandles: maxHandles, timeout: timeout)
    }

    /// Default: the unscoped call is the interactive read above; a scoped call is **not supported**
    /// unless the backend says it is, and throws rather than returning an empty list that would read
    /// as "the page has no such element".
    func agentPageElements(
        itemID: SidebarItemID,
        frameID: String?,
        scopeSelector: String?,
        maxHandles: Int,
        timeout: Duration
    ) async throws -> AgentPageElements {
        guard scopeSelector == nil else { throw AgentPageReadError.scopedReadUnsupported }
        return try await agentPageElements(
            itemID: itemID, frameID: frameID, maxHandles: maxHandles, timeout: timeout
        )
    }

    func agentDOMOutline(
        itemID: SidebarItemID,
        frameID: String?,
        maxNodes: Int,
        timeout: Duration
    ) async throws -> AgentDOMOutline {
        guard frameID == nil else { throw AgentPageReadError.noSuchFrame(frameID ?? "") }
        return try await agentDOMOutline(itemID: itemID, maxNodes: maxNodes, timeout: timeout)
    }

    func agentPageField(
        itemID: SidebarItemID,
        frameID: String?,
        selector: String,
        maxBytes: Int,
        timeout: Duration
    ) async throws -> AgentPageField {
        guard frameID == nil else { throw AgentPageReadError.noSuchFrame(frameID ?? "") }
        return try await agentPageField(
            itemID: itemID, selector: selector, maxBytes: maxBytes, timeout: timeout
        )
    }

    func agentPageScreenshot(
        itemID: SidebarItemID,
        fullPage: Bool,
        maxPixelSize: Int,
        timeout: Duration
    ) async throws -> AgentPageScreenshot {
        guard !fullPage else { throw AgentPageReadError.unsupported }
        return try await agentPageScreenshot(
            itemID: itemID, maxPixelSize: maxPixelSize, timeout: timeout
        )
    }

    /// Default: **this backend keeps no console buffer**, and says so.
    func agentConsoleLog(
        itemID: SidebarItemID,
        limit: Int,
        level: EngineConsoleLevel?,
        timeout: Duration
    ) async throws -> EngineConsoleLog {
        throw AgentPageReadError.unsupported
    }
}
