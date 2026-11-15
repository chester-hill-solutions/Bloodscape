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
    /// Changes when a new document starts loading, independently of tab identity.
    ///
    /// This is **only** the document generation: a same-document navigation (`history.pushState`,
    /// `replaceState`, a hash change, an SPA route) changes the address without replacing the DOM and
    /// does not move it. When the question is "is this the page I read?", compare
    /// ``pageContextIdentity`` instead — the generation *and* the address. `documentVersion` alone is
    /// right only for "was the document replaced?" (does a handle still address the same DOM, does a
    /// capture still describe the same nodes).
    var documentVersion: UInt64 { get }

    /// Nil means unsupported; a supported state with no dialog means no dialog is pending.
    var pageDialogState: EnginePageDialogState? { get }

    /// Every native surface this tab is waiting on, in the order they should be shown.
    ///
    /// `nil` means the backend cannot report surfaces at all; an empty array means it can and none
    /// are pending. The two are deliberately different: "not measured" must never render as "clear".
    var nativeSurfaces: [EngineNativeSurface]? { get }

    func handlePageDialog(id: String, accept: Bool, promptText: String?) -> Bool

    /// Cancels a person-owned surface (a file chooser or credential prompt). A JavaScript dialog is
    /// not cancellable this way — it is answered with `handlePageDialog` so its kind is respected.
    /// Returns `false` for an unknown, already-resolved, or agent-owned surface.
    func cancelNativeSurface(id: String) -> Bool

    func selectOption(frameID: String?, request: EngineSelectOptionRequest, timeout: Duration) async -> EngineSelectOptionReport?

    func load(_ url: URL)
    func reload(ignoringCache: Bool)
    func stopLoading()
    func goBack()
    func goForward()
    func setZoom(_ level: Double)
    /// Actual page rendering scale (1 = 100%), when the backend can report it.
    var zoomFactor: Double? { get }
    func toggleDevTools()

    /// Opens the engine's print dialog for the current page.
    ///
    /// Fire-and-forget by construction: the dialog is the engine's, and no backend can report
    /// whether a person cancelled it or a printer failed. A backend with no print support does
    /// nothing.
    func printPage()

    /// Writes the current page to `url` as a PDF, reporting the engine's own success.
    ///
    /// `false` covers both "this backend cannot print" and "the write failed" — the seam has one
    /// honest answer, and a caller must not turn either into a claim that a file exists.
    func printToPDF(to url: URL) async -> Bool

    /// Finds `text` in the page, in the given direction, or ends a find session when `text` is empty.
    ///
    /// **There is no result callback**, and that is the whole shape of this verb: a caller cannot
    /// learn how many matches there were or which one is current, so a UI built on it must offer
    /// *next* and *previous* rather than a count — "2 of 7" is not obtainable and must not be implied.
    /// `forward` is explicit because "find" alone cannot say which way to move, and only the caller
    /// knows whether the person asked to go on or back.
    ///
    /// Dismissal is the same verb with empty `text`. The kit exposes **no `StopFinding`**, so this is
    /// the closest available thing and is **best effort**: it asks the engine to end the session, and
    /// nothing at this seam can observe whether the highlight actually cleared.
    func find(_ text: String, forward: Bool, matchCase: Bool)

    /// Whether the page's audio is muted.
    ///
    /// A *setting*, not an indicator — and the distinction is deliberate. The kit exposes mute but no
    /// "is playing" signal, so there is no audible-in-page state for a caller to read, and a property
    /// that meant "is playing" would be invented. This reports the switch, which is the only thing the
    /// engine actually knows.
    var isMuted: Bool { get }

    /// Mutes or unmutes the page's audio.
    func setMuted(_ muted: Bool)

    /// Fire-and-forget script execution.
    ///
    /// Deliberately *not* `async -> String?`: the underlying kit exposes no completion form, so a
    /// returning variant would silently yield nil and every caller would have to distrust it.
    /// Result-returning reads are ``requestPageText(maxBytes:timeout:)``, and they are written the
    /// other way round — the page *reports* rather than returns, see below.
    func evaluateJavaScript(_ script: String)

    /// The page's own rendered text, or `nil` if it could not be read.
    ///
    /// **The only engine read that returns a value**, and it can only be written this way. A script
    /// evaluated through ``evaluateJavaScript(_:)`` cannot return anything across the seam, so the
    /// direction is inverted: the engine asks the page to *report itself*, and the page sends its text
    /// back over a channel the engine owns — which one is the backend's business, and is documented
    /// where it is chosen rather than here. The result is the page's own account of itself: text
    /// authored by the page, which is why every caller must label it as page content and never as fact
    /// (`AGENT-SURFACE.md` §11).
    ///
    /// `timeout` is not optional, and the implementation must honour it: a page that has no reporting
    /// channel, one that never answers, and one that deliberately swallows the request must all
    /// produce `nil` rather than an awaiter that never resumes. `nil` is also the answer for a backend
    /// that cannot read pages at all — the default implementation below — so the caller decides what
    /// that means instead of classifying a throw it did not expect.
    ///
    /// `maxBytes` caps the returned text **in UTF-8 bytes**, not characters — bytes are what the cap
    /// is actually for (a tool result crosses a socket and lands in a client's memory), and a
    /// character count would bound neither. The engine reports whether it had to cut the text, so a
    /// caller can say "this is a prefix" instead of implying it has the whole page.
    func requestPageText(maxBytes: Int, timeout: Duration) async -> EnginePageText?

    /// The page's own structure — its title, language, headings and links — or `nil` if it could not be
    /// read.
    ///
    /// The **second** engine read that returns a value, and the second use of the console channel
    /// ``requestPageText(maxBytes:timeout:)`` proved: a script the engine evaluates makes the page
    /// *report itself*, and the report comes back over a channel the engine owns. The reversal, the
    /// nonce and the timeout all work the same way. What differs is the *framing*, and the difference is
    /// the whole reason this verb is separate — see ``EngineDistilledDOMReport``.
    ///
    /// `maxNodes` bounds the **structure**, not bytes: the script walks the DOM and stops once it has
    /// considered that many nodes, reporting honestly whether it stopped early. That is deliberately the
    /// opposite of ``requestPageText(maxBytes:timeout:)``'s byte cap, because truncating JSON yields
    /// invalid JSON, and a caller cannot tell a half-parsed report from a short page.
    func requestDistilledDOM(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM?

    /// A bounded outline of the **top document** — the page's own elements, with the attributes a
    /// caller needs to write a selector and the box it needs to aim.
    ///
    /// The fourth read over the same channel, and the one that makes a canvas-shaped application
    /// drivable: an editor toolbar, a navigator tree or a properties panel is ordinary DOM, but its
    /// controls carry no accessible name, so a caller cannot address them by role or handle. An outline
    /// gives it class names and structure once, and then `wait_for_selector` + `click` act by selector
    /// instead of by guessed coordinates.
    ///
    /// Same framing and same bound rule as ``requestDistilledDOM(maxNodes:timeout:)``: the page stops
    /// walking at `maxNodes` and says whether it did.
    func requestDOMOutline(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM?

    /// The page's own list of the elements an agent can act on, or `nil` if it could not be read.
    ///
    /// The **third** read that returns a value, and the first whose purpose is *acting* rather than
    /// reading: each element comes back with a handle the page assigned to it, a role, its text and its
    /// viewport box, which is everything `click` and `type_text` need and nothing more. The direction is
    /// the same reversal ``requestDistilledDOM(maxNodes:timeout:)`` uses — a script makes the page
    /// report itself, and the report returns over a channel the engine owns — and the framing is the
    /// same ``EngineConsoleReport``.
    ///
    /// The CEF backend uses an opaque document-generation token and a node identity registry.
    /// Navigating or replacing a node invalidates its handle even when a page copies the old DOM
    /// attribute. A stale handle returns absence rather than addressing a new node at the old index.
    /// Other backends must provide the same identity guarantee.
    ///
    /// One **query** carries the three things a read can vary — the frame, whether to enumerate the
    /// interactive list or one selector's matches, and the element bound. They travel together because
    /// every caller sets them together; four positional overloads made a matrix out of one dimension
    /// (`FIELD-NOTES-10.md` §1, `FIELD-NOTES-8.md` N8).
    ///
    /// `result.maxHandles` bounds the number of elements the script walks, reporting `isTruncated`
    /// honestly — a **count**, exactly as ``requestDistilledDOM(maxNodes:timeout:)``'s bound is, because
    /// the answer is JSON and truncating JSON in transit yields invalid JSON.
    ///
    /// `nil` means the page did not answer. `.unsupported` is a **capability** answer: the backend can
    /// read the interactive list but cannot enumerate a selector's matches. `.handles` is the answer.
    /// A nullable `EngineElementHandles` conflated the first two, which is why a separate capability
    /// flag used to exist.
    func requestElementHandles(
        _ query: EngineElementQuery,
        timeout: Duration
    ) async -> EngineElementRead?

    /// A bounded page of one table's data rows, or `nil` if the page did not answer.
    ///
    /// The row-aware read that makes a table a table rather than a list of selectors: a caller that
    /// describes rows by position (`tr:nth-child(n+1)`) cannot express "the data rows", because a
    /// `tfoot` row is the first child of *its* parent too (`FIELD-NOTES-12.md` §4). This read answers
    /// the question the selector could not: a data row is a `tr` whose parent is the table's own
    /// `tbody`, so a footer total, a header row and a nested table's rows are never returned as data.
    ///
    /// Same inversion, channel and nonce discipline as the other reads — a script makes the page report
    /// itself and the report returns over the console channel the engine owns — and the same bounding
    /// rule: the **script** stops walking and says so, because the answer is JSON and a JSON body cut in
    /// transit is not JSON. `EngineTableQuery` carries the frame, the table, the row filter, the offset
    /// and the limit together; `EngineTable.nextOffset` is the only honest way to ask for the next page.
    ///
    /// `nil` means the page did not answer. `.unsupported` is a **capability** answer: the backend
    /// cannot read tables at all, which a caller repairs by not asking rather than by waiting.
    func requestTable(_ query: EngineTableQuery, timeout: Duration) async -> EngineTableRead?

    /// A literal search of one document's **rendered text**, performed by the page.
    ///
    /// The search runs page-side for the reason this read exists at all: a page that has to be
    /// returned to the host so the host can search it costs the whole page's bytes across the bridge
    /// and through the byte cap, which is exactly the thing `grep_page` is for. So the script walks
    /// its own `innerText`, finds the occurrences, and reports only the bounded match list.
    ///
    /// **Literal only.** There is no regular-expression engine on either side of this seam: a
    /// caller-supplied pattern compiled in a page is a ReDoS surface, and a capability the surface has
    /// not decided to grant. A query that *looks* like a regex is therefore searched for literally,
    /// which is a fact the tool's summary states rather than a limitation it hides.
    ///
    /// Same inversion, channel and nonce discipline as the other reads — a script makes the page
    /// report itself and the report returns over the console channel the engine owns — and the same
    /// bounding rule: the **script** stops collecting at `query.maxMatches` (or at the body budget)
    /// and says so, because the answer is JSON and a JSON body cut in transit is not JSON. `total` is
    /// counted over the whole document regardless, so a caller can tell "the page has three matches"
    /// from "you asked for two of them".
    ///
    /// `nil` means the page did not answer. `.unsupported` is a **capability** answer: the backend
    /// cannot search a page, which a caller repairs by not asking rather than by waiting.
    func requestGrep(_ query: EngineGrepQuery, timeout: Duration) async -> EngineGrepRead?

    /// The page's current addressable box for **one** element handle, or `nil` if it could not be read.
    ///
    /// This exists for exactly one caller and one moment: `click`/`type_text` re-derive an element's
    /// box immediately before they act on it. The box a read returned may be stale by then — the page
    /// may have scrolled, or re-laid-out, between the read and the click — so re-deriving is a
    /// correctness step and not an optimisation. What comes back is therefore the page's answer *now*,
    /// not a cached position.
    ///
    /// A stale or disconnected handle returns `found == false`. An existing element reports
    /// visibility, stability, editability and hit-testing separately, so callers can distinguish
    /// a gone element from one that is present but unsafe to act on.
    ///
    /// The same inversion as the other reads: `evaluateJavaScript` cannot return a value across this
    /// seam, so a script makes the page report itself and the report returns over the console channel
    /// the engine owns. There is no `maxHandles` here and no bound to enforce — the answer is about one
    /// element, so there is nothing to truncate.
    func requestElementBox(handle: String, timeout: Duration) async -> EngineElementBoxReport?

    /// Where a document's own scroll is, right now.
    ///
    /// `scroll` delivers a wheel event and cannot know whether the document moved (`FIELD-NOTES-16.md`
    /// §3). This is the read that answers it: the offsets and the scrollable extent of the document the
    /// report came from, bounded to what a caller needs to tell "scrolled 600 px" from "did not move".
    ///
    /// These are **CSS pixels**, and they are the reported document's own `window` — not a point and not
    /// a viewport rect, so no coordinate conversion applies. An inner scroll container, or a scroller in
    /// another frame, can move without changing these values; the answer is deliberately about the
    /// document that reported, and the caller is told which one that was.
    ///
    /// `nil` means the page did not answer. A backend that cannot report returns `nil` from the default
    /// below rather than inventing zeros, because `0` is a real scroll position.
    func requestScrollPosition(timeout: Duration) async -> EngineScrollPosition?

    /// Reads the visible node beneath a person's viewport point without moving the page or focus.
    /// A reported `passage` is text context, not a guessed interactive control.
    func requestElementAtPoint(_ point: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport?

    /// The tab's bounded console ring, oldest entry first.
    ///
    /// A pull, not a page script: the engine already receives every console message, so this asks the
    /// buffer it kept. `level` filters to that severity and above; `limit` is the newest N. `nil`
    /// means the backend has no buffer, which is a different answer from an empty one. The buffer is
    /// per tab and cleared on navigation, so entries never outlive the document that wrote them.
    func consoleLog(limit: Int, level: EngineConsoleLevel?) -> EngineConsoleLog?

    /// Clicks an arbitrary viewport point given in **CSS pixels**.
    ///
    /// Separate from ``sendClick(at:clickCount:)`` on purpose: that one takes the native space a view
    /// reports in, and the point-addressed surface speaks the CSS pixels of the page. Conflating the
    /// two double-converts, which is exactly how a click aimed at (200,150) once landed at (228,102).
    ///
    /// Returns `false` when there is no view to deliver into, so a caller can refuse instead of
    /// reporting a click that never happened.
    func sendClick(cssPoint: EnginePoint, clickCount: Int) -> Bool

    /// What the page has beneath a **CSS-pixel** point; the read half of the same addressing.
    func elementAtPoint(cssPoint: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport?

    /// Moves the pointer over a **CSS-pixel** point without clicking.
    ///
    /// A real move, delivered through the same browser-owned input path as a click, and it exists for
    /// one measured case: chrome that only becomes interactive on hover (a video player's control bar
    /// is the demo's). An acting verb that finds an element covered can hover it, wait for the page to
    /// reveal its controls, and re-measure — instead of refusing a button a person could click.
    ///
    /// Returns whether the engine accepted the move; delivery is still the page's to observe.
    func sendPointerMove(cssPoint: EnginePoint) -> Bool

    /// The same move in the view's **native** space, which is the space an element box is reported in.
    func sendPointerMove(at point: EnginePoint) -> Bool

    /// The pixels this tab is currently showing, as PNG bytes.
    ///
    /// This is the `EngineTab` pixel-capture verb that `.plan/design-1-surface.md` §C names as the
    /// gating condition for region capture, and the missing half of "an agent can see the surface it
    /// is acting on". It captures the **page viewport only** — never the app's own chrome — because
    /// that is what the engine owns.
    ///
    /// `nil` means this backend cannot produce pixels (or the tab has no view), never "the page was
    /// blank": a blank capture is an image, and the two must stay distinguishable.
    func capturePNG(timeout: Duration) async -> Data?

    /// A capture that can cover the whole document.
    ///
    /// `fullPage == false` is the viewport capture above, unchanged. `fullPage == true` measures the
    /// document, overrides the device metrics to its height (clamped), captures, and restores the
    /// override before returning. `pageHeight` is the measured document height; `capturedHeight` is
    /// the clamped height actually captured; `isTruncated` says the document was taller.
    func capturePNG(fullPage: Bool, timeout: Duration) async -> EnginePageCapture?

    /// What `document.querySelector(selector)` currently matches, or `nil` if the page did not answer.
    ///
    /// It is the one read built to be *polled*: where the other reads answer a question once, a caller
    /// waiting for an element to appear asks this repeatedly until the page says it is there or a budget
    /// elapses. Each answer is a fresh measurement in the page's own DOM, so there is no cache to go stale
    /// between polls, and the report distinguishes the three honest answers — matched and addressable,
    /// matched but invisible, and matched nothing — rather than collapsing them into a boolean. See
    /// ``EngineSelectorMatch``.
    ///
    /// The same inversion as the other reads: a script makes the page report itself and the report
    /// returns over the console channel the engine owns. `timeout` bounds *one* probe, not a whole
    /// wait — the caller owns the wait's budget and decides when to give up.
    ///
    /// The selector is **not** validated here or above; the page's own `querySelector` is the only
    /// thing that can judge CSS, and an invalid one comes back as ``EngineSelectorMatch/invalid`` so a
    /// caller is told immediately rather than waiting out a syntax error.
    func requestSelectorMatch(selector: String, timeout: Duration) async -> EngineSelectorMatchReport?

    /// The value and state of exactly one form field, or `nil` if the page did not answer.
    ///
    /// This is the read that reaches a field a person cannot see: a hidden `textarea` carrying a
    /// framework's model is a form field like any other, and the element-handle verbs cannot address
    /// it because it is not editable by a person. The selector is matched with the page's own
    /// `querySelectorAll`, so exactly-one is enforced here rather than guessed at.
    ///
    /// Password and file inputs are refused by the page script (`status: refused`), not by a caller
    /// remembering to ask. The report carries the field's whole UTF-8 length before any cap, so a
    /// truncated read can say it is a prefix.
    func requestField(selector: String, timeout: Duration) async -> EngineFieldReport?

    /// Every frame in the current frame tree, or `nil` when this backend cannot enumerate frames.
    ///
    /// The main frame is included. Identifiers are opaque and per-document: a navigation replaces
    /// them, and a caller must treat an old id as absent rather than as an index into a new tree.
    func requestFrames() -> [EngineFrame]?

    /// The top-viewport offset of a frame's document, accumulated through its parent chain.
    ///
    /// CEF's input API addresses the top browser view, while a frame's element box is relative to
    /// that frame. A click on a frame handle therefore needs this offset added. `nil` means the
    /// offset could not be measured — a frame that moved or a document that would not answer.
    func frameOffset(frameID: String, timeout: Duration) async -> EnginePoint?

    /// The frame-addressed form of ``requestPageText(maxBytes:timeout:)``, with a paging cursor.
    /// `nil` frame means the top document, exactly as the unaddressed method does.
    ///
    /// `offset` is a **byte** offset into the page's UTF-8 text. `expectedMutationGen` is the token
    /// the caller carried from the previous page (`nil` for a first read, which is never stale).
    /// The answer carries `nextOffset` and `mutationGen`; a token that no longer matches is refused
    /// with the current offset and generation rather than silently read at a shifted position
    /// (DEC-22). The old two- and three-argument forms are thin wrappers that pass `0` and `nil`.
    func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async -> EnginePageText?

    /// The same cursor read with the option-list policy made explicit.
    ///
    /// `includeOptionLists == false` collapses a `<select>` with more than
    /// ``EnginePageText/optionListCollapseThreshold`` options to one summary line. It is part of
    /// the read rather than a separate verb because the caller is asking "what does this page say",
    /// and a 238-option country picker is not what it says. A backend that cannot collapse inherits
    /// the default below and returns the uncollapsed text, which is the honest fallback.
    func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async -> EnginePageText?
    func requestDistilledDOM(frameID: String?, maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM?
    func requestDOMOutline(frameID: String?, maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM?
    func requestElementBox(frameID: String?, handle: String, timeout: Duration) async -> EngineElementBoxReport?
    /// The frame-addressed scroll position. `frameID == nil` is the top document.
    func requestScrollPosition(frameID: String?, timeout: Duration) async -> EngineScrollPosition?
    func requestSelectorMatch(frameID: String?, selector: String, timeout: Duration) async -> EngineSelectorMatchReport?
    func requestField(frameID: String?, selector: String, timeout: Duration) async -> EngineFieldReport?
    func setField(frameID: String?, selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport?
    /// Sets one checkbox or radio's **boolean** state, by selector, and reports whether the page kept it.
    ///
    /// The same scripted event sequence as ``setField(frameID:selector:value:timeout:)`` — `input` and
    /// `change` once each, then a read-back — but the target is checked **before** anything is
    /// mutated: a selector that matches a text field, a button or nothing is refused rather than having
    /// the string `"true"` written into it. That guard is why this is a separate seam rather than a
    /// spelling of `setField` (`FIELD-NOTES-16.md` §4).
    func setChecked(
        frameID: String?, selector: String, checked: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport?
    /// The same write, with an optional `blur` after `change`.
    ///
    /// Forms that validate on blur keep their validity flag in the blur handler, so a value written
    /// through `input`/`change` alone can never become valid (`FIELD-NOTES-16.md` §5). `commit: true`
    /// dispatches `blur` after `change` and **before** the read-back, so `verified` describes the
    /// state tabbing away would have produced. A backend that cannot blur the field must return `nil`
    /// for `commit: true` rather than silently dropping it.
    func setField(
        frameID: String?, selector: String, value: String, commit: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport?
    /// Assigns a file to a page's `<input type=file>` and reports whether the page kept it.
    ///
    /// A scripted DOM write, not a native chooser: the bytes are bounded by the caller, the page
    /// sees a `File` with `fileName`/`mimeType`, and `input`/`change` are dispatched once each. A
    /// backend with no path refuses with `nil`.
    func uploadFile(
        frameID: String?, selector: String, fileName: String, mimeType: String,
        data: Data, timeout: Duration
    ) async -> EngineFieldWriteReport?

    /// Writes one form field's value and reports whether the page kept it.
    ///
    /// The write is the platform-level act — set the value, dispatch `input` and `change` once each,
    /// read it back — not a framework's internal model write. `verified` is therefore about the DOM
    /// after the events, and a framework that rewrites the field yields `verified: false` rather than
    /// a false success.
    func setField(selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport?

    /// Sends one keyboard event to the page.
    ///
    /// **This is a real input event, and that is the whole point.** A backend implements it by handing
    /// the event to the engine's *own* input pipeline, which is what makes the page observe it as a
    /// trusted event (`isTrusted === true` on the resulting DOM event). `element.click()` from an
    /// evaluated script cannot achieve that: it produces a *synthetic* event whose `isTrusted` is
    /// `false`, which a page can — and increasingly many do — notice and refuse. Anything that acts on a
    /// page the way a person would has to go through this path, and a backend that cannot must inherit
    /// the default below rather than pretending it sent something.
    ///
    /// The default is a no-op and the method has one deliberately: see the extension. A backend with no
    /// input path should not have to write a method that lies.
    func sendKey(_ event: EngineKeyEvent)

    /// Inserts text through the native text-input path, preserving Unicode grapheme clusters.
    /// This does not synthesize keyboard shortcuts; use `sendKey` for control keys.
    func insertText(_ text: String)

    /// Selects the contents of the focused editable field through the native input path.
    func selectAllText()

    /// Sends a wheel event to the center of this browser. Positive deltas move right/down.
    /// `true` means input was submitted, not that the document necessarily moved.
    func scroll(by delta: EnginePoint) -> Bool

    /// Sends a left-button click at a point in the page's viewport.
    ///
    /// `point` uses content-view points with a top-left origin, including page zoom, as returned by
    /// this engine's geometry reads. A caller takes a box's centre and passes it straight through.
    /// A click is one **press and
    /// release** at that point, and `clickCount` says how many clicks the pair represents: a single click
    /// is `1`, and a double-click is one call with `2` (not two calls), which is how the page's own
    /// `detail`/`dblclick` sees it. A caller that wants two separate clicks makes two calls.
    ///
    /// As with ``sendKey(_:)``, this is a real input event through the engine's own pipeline, so the
    /// page sees something a person could have done rather than a scripted one. The default is a no-op;
    /// see the extension.
    func sendClick(at point: EnginePoint, clickCount: Int)

    /// The browser view's size in the **same native points** as an element box, or `nil` when the
    /// backend cannot measure it. The acting verbs use it to refuse a dispatch that would land
    /// outside the viewport instead of reporting a click that never reached the page.
    var viewportSize: EngineViewport? { get }

    /// The same viewport in the **CSS pixels** a point-addressed verb speaks.
    var cssViewportSize: EngineViewport? { get }

    /// Waits for engine-local page activation before programmatic input. Callers must revalidate
    /// document identity and authority after awaiting. Other backends default to immediate readiness.
    func beginProgrammaticInput(timeout: Duration) async -> Bool

    /// Ends any engine-local page activation used for programmatic input. Call at person handback
    /// and authority revocation boundaries. It never moves native window focus; default is a no-op.
    func endProgrammaticInput()

    func close()
}

/// The identity of a page's **addressable context**: the document generation on screen and the
/// address it is showing that generation at.
///
/// A navigation that loads a new document moves the generation. A same-document navigation —
/// `history.pushState`, `replaceState`, a hash change, an SPA route — moves only the address, and
/// ``EngineTab/documentVersion`` cannot see it. Both are a change of context: text a reader took at
/// `/a` is not the text at `/b`, even though the DOM was never replaced. Comparing this value across
/// an await is the rule for "the page I read is the page I am acting on"; comparing
/// `documentVersion` alone is right only when the question is "was the document replaced?" (does a
/// handle still address the same DOM, does a capture still describe the same nodes).
///
/// It is **derived, never stored**. A second counter bumped alongside `documentVersion` would be one
/// more variable that must agree, which is the class of state this project removes; the address is
/// already part of the navigation state. `WorkObservationPageFence` reached the same pair
/// independently for the same reason.
public struct PageContextIdentity: Sendable, Equatable {
    public var documentVersion: UInt64
    /// `nil` when the backend has no address yet (an unloaded tab). Two `nil`s are the same context,
    /// so this is a value, not an absence of one.
    public var url: String?

    public init(documentVersion: UInt64, url: String?) {
        self.documentVersion = documentVersion
        self.url = url
    }
}

extension EngineTab {
    /// The current context identity, read from the two facts the backend already reports.
    ///
    /// Deliberately a computed property: there is no `contextVersion` to keep in step with
    /// `documentVersion`, so a same-document URL change cannot be forgotten by a bump site.
    public var pageContextIdentity: PageContextIdentity {
        PageContextIdentity(documentVersion: documentVersion, url: state.url?.absoluteString)
    }
}

/// What a page said about itself, via ``EngineTab/requestPageText(maxBytes:timeout:)``.
///
/// A value type rather than a bare `String`, for one reason: truncation has to be *sayable*. A
/// caller that receives a bare string cannot tell "the page is 4 000 characters long" from "we
/// stopped reading at 4 000", and an agent that believes it has the whole page when it has a prefix
/// will draw the wrong conclusion from it.
/// One document in a tab's frame tree.
///
/// The identifier is CEF's opaque, per-document identity. It is stable for the frame's lifetime and
/// replaced on navigation; it is never an index, so a stale id is reported as absent rather than
/// silently addressing whatever now occupies that position.
public struct EngineFrame: Sendable, Equatable {
    public var id: String
    public var parentID: String?
    public var name: String
    public var url: String
    public var isMain: Bool

    public init(id: String, parentID: String?, name: String, url: String, isMain: Bool) {
        self.id = id
        self.parentID = parentID
        self.name = name
        self.url = url
        self.isMain = isMain
    }
}

public struct EnginePageCapture: Sendable, Equatable {
    public var png: Data
    /// The document's CSS height, when a full-page capture measured it.
    public var pageHeight: Int?
    /// The CSS height actually captured, after the clamp.
    public var capturedHeight: Int?
    /// Whether the document was taller than the capture.
    public var isTruncated: Bool
    /// The size of the captured area in **CSS pixels**, before any downscale or device scale.
    ///
    /// This is what maps the returned image back to the page's own coordinate space: a pixel in the
    /// image is `cssWidth / pixelWidth` CSS points. For a **viewport** capture that is the point
    /// `click_at` and `element_at_point` take; for a **full-page** capture the height is the
    /// document's, so y is document-relative rather than a viewport point (`FIELD-NOTES-10.md` §2).
    /// Optional so a backend that cannot measure it says so instead of reporting a plausible zero.
    public var cssWidth: Int?
    public var cssHeight: Int?

    public init(
        png: Data,
        pageHeight: Int? = nil,
        capturedHeight: Int? = nil,
        isTruncated: Bool = false,
        cssWidth: Int? = nil,
        cssHeight: Int? = nil
    ) {
        self.png = png
        self.pageHeight = pageHeight
        self.capturedHeight = capturedHeight
        self.isTruncated = isTruncated
        self.cssWidth = cssWidth
        self.cssHeight = cssHeight
    }
}

public struct EnginePageText: Sendable, Equatable {
    /// A `<select>` with more options than this is collapsed to one summary line by default.
    ///
    /// One source of truth for the engine's script and the tool's published summary: a page's
    /// country-code, province or saved-list picker can be most of a form's text while carrying
    /// almost none of its meaning.
    public static let optionListCollapseThreshold = 20

    /// The page's text, capped at the requested byte budget.
    public var text: String
    /// Whether the page had more text than the budget allowed, so `text` is a prefix.
    ///
    /// Truncation is decided in bytes, and by *comparison* rather than by trusting the page: the read
    /// asks the page for one more byte than the budget allows, so receiving more than the budget is
    /// proof there was more to have. In a paged read it is exactly `nextOffset < totalBytes` (plus
    /// the transit signal), so an exact fit is never truncation.
    public var isTruncated: Bool
    /// The byte offset this slice started at, as the page actually applied it.
    ///
    /// Usually the caller's `offset`. It differs only when a hostile or stale offset landed inside a
    /// UTF-8 sequence: the page then advanced to the next character boundary (at most three bytes)
    /// rather than emit a replacement character, and says here where it really started.
    public var offset: Int
    /// `offset` + the UTF-8 length of ``text`` — the token to pass back as `offset`.
    ///
    /// Computed where the slice was made, not re-derived by a caller: when ``EnginePageTextReport/capByBytes(_:maxBytes:)``
    /// walks back over a partial sequence, `offset + requestedBytes` and `offset + returnedBytes`
    /// differ, and the difference is exactly the byte that must not be dropped or repeated.
    public var nextOffset: Int
    /// How many bytes the page says its *whole* text is. Page-authored, and used only as a signal.
    public var totalBytes: Int
    /// The document's mutation generation as of this read (DEC-21).
    public var mutationGen: Int
    /// Non-`nil` **iff** the caller's token no longer matched, and then the page's current generation.
    ///
    /// A refusal is not an empty document: ``text`` is empty because nothing was read, `nextOffset`
    /// is `0` (a moved document cannot be resumed at the old offset), and this field is what says so.
    public var staleMutationGen: Int?

    public init(
        text: String,
        isTruncated: Bool,
        offset: Int = 0,
        nextOffset: Int = 0,
        totalBytes: Int = 0,
        mutationGen: Int = 0,
        staleMutationGen: Int? = nil
    ) {
        self.text = text
        self.isTruncated = isTruncated
        self.offset = offset
        self.nextOffset = nextOffset
        self.totalBytes = totalBytes
        self.mutationGen = mutationGen
        self.staleMutationGen = staleMutationGen
    }

    /// The four outcomes a caller must be able to tell apart **without guessing**.
    ///
    /// Empty text alone would carry three meanings — "the document is empty", "you are past the end",
    /// and "your token is stale, nothing was read" — so the distinction is named here rather than
    /// inferred from `text.isEmpty`.
    public enum Status: String, Sendable, Equatable {
        /// Non-empty text came back and more remains (`isTruncated`).
        case more
        /// This page ends the document: `nextOffset == totalBytes`. Text may be empty when the read
        /// was made at exactly that offset, which is "at the end", not "an empty page".
        case end
        /// The document has no text at all.
        case empty
        /// The caller's token no longer matched the page's generation; nothing was read.
        case stale
    }

    public var status: Status {
        if staleMutationGen != nil { return .stale }
        if totalBytes == 0 { return .empty }
        return isTruncated ? .more : .end
    }
}

extension EngineTab {
    public var pageDialogState: EnginePageDialogState? { nil }
    public var nativeSurfaces: [EngineNativeSurface]? { nil }
    public func handlePageDialog(id: String, accept: Bool, promptText: String?) -> Bool { false }
    public func cancelNativeSurface(id: String) -> Bool { false }
    public func selectOption(frameID: String?, request: EngineSelectOptionRequest, timeout: Duration) async -> EngineSelectOptionReport? { nil }
    public var zoomFactor: Double? { nil }
    public var documentVersion: UInt64 { 0 }

    /// Default: **this backend cannot print**, and says so by doing nothing.
    public func printPage() {}

    /// Default: **this backend cannot write a PDF**, and says so with `false` rather than an empty
    /// file. The CEF backend overrides both.
    public func printToPDF(to url: URL) async -> Bool { false }
    /// Default: **this backend cannot read a page**, and says so by returning `nil`.
    ///
    /// A default rather than a requirement, for the same reason ``EngineTabDelegate``'s members have
    /// defaults: a backend that has no way to answer should not have to write a method that lies, and
    /// every existing conformer — including the test double — keeps compiling while being honest
    /// about what it can do. The CEF backend overrides it; see `CefEngineTab`. This is a thin
    /// wrapper over the cursor form below, so the offset is passed in exactly one place.
    public func requestPageText(maxBytes: Int, timeout: Duration) async -> EnginePageText? {
        await requestPageText(
            frameID: nil, offset: 0, expectedMutationGen: nil, maxBytes: maxBytes, timeout: timeout
        )
    }

    /// Default: **this backend cannot read a page's structure**, and says so by returning `nil`.
    ///
    /// A default rather than a requirement, for the same reason ``requestPageText(maxBytes:timeout:)``
    /// has one: a backend with no way to answer should not have to write a method that lies, and every
    /// existing conformer — including the test double — keeps compiling while being honest about what it
    /// can do. The CEF backend overrides it; see `CefEngineTab`.
    public func requestDistilledDOM(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? { nil }

    /// Default: **this backend cannot outline a document**, and says so by returning `nil`.
    public func requestDOMOutline(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? { nil }

    /// Default: **this backend cannot re-derive an element's box**, and says so by returning `nil`.
    ///
    /// A default rather than a requirement, for exactly the reason the three reads above have one: a
    /// backend with no way to answer should not have to write a method that lies, and every existing
    /// conformer — including the test double — keeps compiling while being honest about what it can do.
    /// The CEF backend overrides it; see `CefEngineTab`. A caller must treat `nil` as "not obtainable"
    /// (the read's `noBrowser`/`timedOut`), never as "the handle is gone" — absence of the *handle* is
    /// the distinct, successful answer described on the requirement.
    public func requestElementBox(handle: String, timeout: Duration) async -> EngineElementBoxReport? { nil }

    /// Default: **this backend cannot report a scroll position**, and returns `nil` rather than zeros.
    ///
    /// Same reason as every other default here: a scroll position of `0` is a real answer ("the document
    /// is at its top"), so a backend with no way to measure must not be made to say it.
    public func requestScrollPosition(timeout: Duration) async -> EngineScrollPosition? { nil }

    public func requestElementAtPoint(_ point: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport? { nil }

    /// Default: **this backend keeps no console buffer**, and says so with `nil`.
    public func consoleLog(limit: Int, level: EngineConsoleLevel?) -> EngineConsoleLog? { nil }

    /// Default: **this backend cannot match a selector**, and says so by returning `nil`.
    ///
    /// A default rather than a requirement, for the same reason every read above has one: a backend
    /// with no way to answer should not have to write a method that lies, and every existing conformer —
    /// including the test double — keeps compiling while being honest about what it can do. The CEF
    /// backend overrides it; see `CefEngineTab`. A caller must treat `nil` as "the page did not answer",
    /// which its wait reports as `pageAnswered == false` rather than as "the selector matched nothing".
    public func requestSelectorMatch(selector: String, timeout: Duration) async -> EngineSelectorMatchReport? { nil }

    /// Default: **this backend cannot read a form field**, and says so with `nil`.
    public func requestField(selector: String, timeout: Duration) async -> EngineFieldReport? { nil }

    /// Default: **this backend cannot write a form field**, and says so with `nil`.
    public func setField(selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport? { nil }

    /// Default: **this backend cannot set a checkbox**, and says so with `nil`.
    public func setChecked(
        frameID: String?, selector: String, checked: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport? { nil }

    /// Default: a backend that cannot blur can still write, but **must not pretend** it committed.
    public func setField(
        frameID: String?, selector: String, value: String, commit: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport? {
        guard !commit else { return nil }
        return await setField(frameID: frameID, selector: selector, value: value, timeout: timeout)
    }

    /// Default: **this backend cannot put a file into a page**, and says so with `nil`.
    public func uploadFile(
        frameID: String?, selector: String, fileName: String, mimeType: String,
        data: Data, timeout: Duration
    ) async -> EngineFieldWriteReport? { nil }

    /// Default: **this backend cannot enumerate frames**, and says so with `nil` rather than a
    /// single fake main frame.
    public func requestFrames() -> [EngineFrame]? { nil }

    public func frameOffset(frameID: String, timeout: Duration) async -> EnginePoint? { nil }

    public func requestPageText(frameID: String?, maxBytes: Int, timeout: Duration) async -> EnginePageText? {
        await requestPageText(
            frameID: frameID, offset: 0, expectedMutationGen: nil, maxBytes: maxBytes, timeout: timeout
        )
    }

    /// Default: **this backend cannot page**, and says so with `nil`.
    ///
    /// A backend that can read a page but not a cursor must not silently read from the top: `nil`
    /// is "this read was not answered", which the caller already treats as a timeout/refusal. The
    /// CEF backend overrides this one; see `CefEngineTab`.
    public func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async -> EnginePageText? { nil }

    /// Default: a backend that can read a page but has no option-list policy returns the text it
    /// already produces. Returning `nil` here would be a regression — the caller asked for a read,
    /// not for a feature — so the fallback is the uncollapsed text.
    public func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async -> EnginePageText? {
        await requestPageText(
            frameID: frameID, offset: offset, expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes, timeout: timeout
        )
    }

    public func requestDistilledDOM(frameID: String?, maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        guard frameID == nil else { return nil }
        return await requestDistilledDOM(maxNodes: maxNodes, timeout: timeout)
    }

    public func requestDOMOutline(frameID: String?, maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        guard frameID == nil else { return nil }
        return await requestDOMOutline(maxNodes: maxNodes, timeout: timeout)
    }

    /// Default: **this backend cannot read a page's addressable elements**, and says so by returning
    /// `nil`. A backend that can read them implements the query; one that can read the interactive
    /// list but not scope it returns `.unsupported` for a `.matching` query. Both facts are in the
    /// return type, so no capability flag is needed.
    public func requestElementHandles(
        _ query: EngineElementQuery,
        timeout: Duration
    ) async -> EngineElementRead? { nil }

    /// Default: **this backend cannot read tables**, and says so with `nil`.
    ///
    /// A default rather than a requirement, for the same reason every read above has one: a backend
    /// with no way to answer should not have to write a method that lies, and every existing conformer —
    /// including the test doubles — keeps compiling while being honest about what it can do. The CEF
    /// backend overrides it; see `CefEngineTab`. A caller must treat `nil` as "the page did not answer"
    /// and `.unsupported` as "this backend cannot", which are different repairs.
    public func requestTable(_ query: EngineTableQuery, timeout: Duration) async -> EngineTableRead? { nil }

    /// Default: **this backend cannot search a page**, and says so with `nil`.
    ///
    /// A default for the same reason every read above has one: a backend with no way to answer should
    /// not have to write a method that lies, and every existing conformer — the test doubles included —
    /// keeps compiling while being honest about what it can do. The CEF backend overrides it; see
    /// `CefEngineTab`.
    public func requestGrep(_ query: EngineGrepQuery, timeout: Duration) async -> EngineGrepRead? { nil }

    public func requestElementBox(frameID: String?, handle: String, timeout: Duration) async -> EngineElementBoxReport? {
        guard frameID == nil else { return nil }
        return await requestElementBox(handle: handle, timeout: timeout)
    }

    /// Default: the frame-addressed form forwards to the top-document read, and refuses a frame.
    public func requestScrollPosition(frameID: String?, timeout: Duration) async -> EngineScrollPosition? {
        guard frameID == nil else { return nil }
        return await requestScrollPosition(timeout: timeout)
    }

    public func requestSelectorMatch(frameID: String?, selector: String, timeout: Duration) async -> EngineSelectorMatchReport? {
        guard frameID == nil else { return nil }
        return await requestSelectorMatch(selector: selector, timeout: timeout)
    }

    public func requestField(frameID: String?, selector: String, timeout: Duration) async -> EngineFieldReport? {
        guard frameID == nil else { return nil }
        return await requestField(selector: selector, timeout: timeout)
    }

    public func setField(frameID: String?, selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport? {
        guard frameID == nil else { return nil }
        return await setField(selector: selector, value: value, timeout: timeout)
    }

    /// Default: **this backend cannot measure its viewport**, so the acting verbs do not refuse on
    /// a bound they do not have. A real backend overrides it.
    public var viewportSize: EngineViewport? { nil }
    public var cssViewportSize: EngineViewport? { nil }

    /// Default: **this backend cannot send input**, so the event is dropped.
    ///
    /// A no-op rather than a requirement, and the honesty is the point: a backend with no input path
    /// must not have to write a method that pretends to have sent an event. A page therefore simply
    /// does not see it, which is the truthful outcome — better a click that does nothing than a click
    /// that claims to have happened. The CEF backend overrides it; see `CefEngineTab`.
    public func sendKey(_ event: EngineKeyEvent) {}

    public func insertText(_ text: String) {
        for character in text {
            sendKey(EngineKeyEvent(kind: .keyDown, character: String(character), modifiers: []))
            sendKey(EngineKeyEvent(kind: .keyUp, character: String(character), modifiers: []))
        }
    }

    public func selectAllText() {
        sendKey(EngineKeyEvent(kind: .keyDown, character: "a", nativeKeyCode: 0, modifiers: [.command]))
        sendKey(EngineKeyEvent(kind: .keyUp, character: "a", nativeKeyCode: 0, modifiers: [.command]))
    }

    public func scroll(by delta: EnginePoint) -> Bool { false }

    /// Default: **this backend cannot send input**, so the click is dropped. See ``sendKey(_:)``.
    public func sendClick(at point: EnginePoint, clickCount: Int) {}

    /// Default: translate to the native-space verb, which is what a backend that only understands one
    /// space should do — and report `true`, because a backend without a view has nothing to refuse
    /// with. The CEF backend overrides both halves and answers honestly.
    public func sendClick(cssPoint: EnginePoint, clickCount: Int) -> Bool {
        sendClick(at: cssPoint, clickCount: clickCount)
        return true
    }
    public func elementAtPoint(cssPoint: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport? {
        await requestElementAtPoint(cssPoint, timeout: timeout)
    }

    /// Default: this backend cannot move a pointer; an acting verb's hover-and-retry simply sees the
    /// same non-actionable box again and refuses with its reason.
    public func sendPointerMove(cssPoint: EnginePoint) -> Bool { false }

    /// Default: a backend with one coordinate space treats the native point as the CSS one, exactly as
    /// ``sendClick(at:clickCount:)`` does.
    public func sendPointerMove(at point: EnginePoint) -> Bool { sendPointerMove(cssPoint: point) }

    /// Default: **this backend has no pixels to give**, and says so with `nil` rather than returning
    /// an empty image that a caller would have to guess about.
    public func capturePNG(timeout: Duration) async -> Data? { nil }

    public func capturePNG(fullPage: Bool, timeout: Duration) async -> EnginePageCapture? {
        guard !fullPage, let png = await capturePNG(timeout: timeout) else { return nil }
        return EnginePageCapture(png: png)
    }

    public func beginProgrammaticInput(timeout: Duration) async -> Bool { true }

    public func endProgrammaticInput() {}

    /// Default: **this backend cannot search a page**, so this does nothing.
    ///
    /// A default rather than a requirement, for the same reason the read above has one: a backend that
    /// has no way to answer should not have to write a method that lies, and every existing conformer —
    /// including the test double — keeps compiling while being honest about what it can do. The CEF
    /// backend overrides it; see `CefEngineTab`.
    public func find(_ text: String, forward: Bool, matchCase: Bool) {}

    /// Defaults: **this backend cannot mute**, so it reports unmuted and ignores the setter.
    ///
    /// Both halves are the honest answer rather than a lie: ``isMuted`` says `false` — nothing is muted,
    /// because this backend has no mute — and ``setMuted(_:)`` does nothing, because a setter that
    /// pretended would leave a caller reporting a state the engine never entered. Same reasoning as the
    /// two defaults above.
    public var isMuted: Bool { false }
    public func setMuted(_ muted: Bool) {}
}

/// A page's report of its own text, as the page sends it.
///
/// The transport is one string, and this is the type that knows how to read and judge it. It lives in
/// the seam rather than in a backend because the *agreement* between the script that writes the
/// string and the code that parses it is the part most likely to break silently — a mismatch looks
/// exactly like a page that never answered, and every symptom points at the page.
///
/// The shape is:
///
///     <sentinel><nonce>:<totalBytes>:<offset>:<mutationGen>:<text>
///
/// **Four** bounded splits, with the body last. Every field before the text is a number, so a parser
/// can validate the header without ever looking at the body, and the body stays free-form: a page
/// may write any colon, newline, quote or even the sentinel itself and it survives verbatim.
///
/// `totalBytes` is the page's own count of its whole text, `offset` is the byte offset this slice
/// started at (advanced to a character boundary if a hostile offset landed mid-sequence), and
/// `mutationGen` is the document's generation as of this read (DEC-21). `result(maxBytes:expectedMutationGen:)`
/// is the one place that decides truncation, `nextOffset` and staleness.
public struct EnginePageTextReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// It exists to pick *our* reports out of the page's ordinary console traffic. The channel is one
    /// a page can write to itself — that is what makes it work where a custom scheme cannot — so the
    /// sentinel is what makes our traffic recognisable, and its absence is what makes everything else
    /// ignorable rather than suspicious.
    public static let sentinel = "__crab_page_text__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// How many bytes the page says its *whole* text is.
    public var totalBytes: Int
    /// The byte offset this slice starts at, as the page applied it.
    public var offset: Int
    /// The document's mutation generation as of this read (DEC-21).
    public var mutationGen: Int
    /// The text itself, which may be a slice of the whole.
    public var text: String

    public init(nonce: String, totalBytes: Int, offset: Int, mutationGen: Int, text: String) {
        self.nonce = nonce
        self.totalBytes = totalBytes
        self.offset = offset
        self.mutationGen = mutationGen
        self.text = text
    }

    /// Parses one report, or `nil` for anything that is not one of ours.
    ///
    /// Deliberately forgiving about the *text* and strict about the *frame*: a report whose nonce,
    /// count, offset or generation is malformed is dropped, because a frame we cannot read is a
    /// frame we cannot trust to belong to a read, while the text is allowed to be any bytes at all —
    /// including colons, newlines and the sentinel itself.
    ///
    /// The four splits are **bounded**, not greedy: each separator is the first colon after the
    /// previous field, and the body is everything after the fourth. That is what keeps a page's own
    /// colons from being read as header fields — the failure a two-split parser would have produced
    /// after the header grew, returning the offset as page text.
    public static func parse(_ message: String) -> EnginePageTextReport? {
        guard message.hasPrefix(sentinel) else { return nil }
        let body = message.dropFirst(sentinel.count)

        guard let firstColon = body.firstIndex(of: ":") else { return nil }
        let afterNonce = body.index(after: firstColon)
        guard let secondColon = body[afterNonce...].firstIndex(of: ":") else { return nil }
        let afterTotal = body.index(after: secondColon)
        guard let thirdColon = body[afterTotal...].firstIndex(of: ":") else { return nil }
        let afterOffset = body.index(after: thirdColon)
        guard let fourthColon = body[afterOffset...].firstIndex(of: ":") else { return nil }

        let nonce = String(body[body.startIndex..<firstColon])
        guard !nonce.isEmpty,
              let totalBytes = Int(body[afterNonce..<secondColon]),
              let offset = Int(body[afterTotal..<thirdColon]),
              let mutationGen = Int(body[afterOffset..<fourthColon]),
              totalBytes >= 0, offset >= 0, mutationGen >= 0
        else { return nil }

        return EnginePageTextReport(
            nonce: nonce,
            totalBytes: totalBytes,
            offset: offset,
            mutationGen: mutationGen,
            text: String(body[body.index(after: fourthColon)...])
        )
    }

    /// The engine's answer for one byte budget and one optional cursor token.
    ///
    /// Truncation is decided in bytes from **two** signals, because either alone can be wrong: the
    /// page's own count is page-authored and therefore not evidence, and the text that arrived may
    /// itself have been cut short in transit. `nextOffset < totalBytes` by either count means the
    /// caller has a prefix — and saying so is the only honest reading, because the alternative is a
    /// caller that believes it holds a whole page when it holds the first paragraph. An **exact
    /// fit is not truncation**: when `nextOffset == totalBytes` there is nothing more.
    ///
    /// `expectedMutationGen` is the token the caller carried from the previous page. `nil` means a
    /// first read: there is nothing to compare, so it is **never** stale. Treating an omitted token
    /// as `0` would refuse every first read on a page whose generation is nonzero, which is most of
    /// them. A non-`nil` token that differs refuses the read: the slice is discarded (it was taken
    /// from a document the caller did not ask about), `nextOffset` is `0` because a moved document
    /// cannot be resumed at the old offset, and `staleMutationGen` names the current generation.
    public func result(maxBytes: Int, expectedMutationGen: Int? = nil) -> EnginePageText {
        if let expectedMutationGen, expectedMutationGen != mutationGen {
            return EnginePageText(
                text: "",
                isTruncated: false,
                offset: offset,
                nextOffset: 0,
                totalBytes: totalBytes,
                mutationGen: mutationGen,
                staleMutationGen: mutationGen
            )
        }

        let arrived = text.utf8.count
        let capped = arrived > maxBytes ? Self.capByBytes(text, maxBytes: maxBytes) : text
        let nextOffset = offset + capped.utf8.count
        let truncated = nextOffset < totalBytes || arrived > maxBytes
        return EnginePageText(
            text: capped,
            isTruncated: truncated,
            offset: offset,
            nextOffset: nextOffset,
            totalBytes: totalBytes,
            mutationGen: mutationGen,
            staleMutationGen: nil
        )
    }

    /// The longest UTF-8 prefix that fits a byte budget, with no half-character in it.
    ///
    /// The subtlety cost **two** wrong versions, so it is written down. `String(decoding:as:)` is
    /// *lossy but total*: handed a slice that ends mid-scalar it **repairs** the truncation with
    /// U+FFFD rather than dropping it, so the obvious one-liner puts a `�` in the middle of a page read
    /// — measured: a five-byte cap on `"ééé"` came back as a seven-byte string containing a replacement
    /// character, longer than the budget it existed to enforce. The second idea, backing off one byte
    /// while the result was over budget, is wrong too, and more insidiously: a repaired sequence is
    /// three bytes, so a truncated four-byte character can repair to *exactly* the budget and pass the
    /// check. What works is not repairing at all — `String(bytes:encoding:.utf8)` returns `nil` for
    /// invalid input instead of inventing a character, and is available well below macOS 15
    /// (`String(validating:as:)`, which would say the same thing, needs 15).
    public static func capByBytes(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        let bytes = Array(text.utf8.prefix(maxBytes))

        var end = bytes.count
        // At most three steps back: a UTF-8 sequence is at most four bytes, so only the last one can be
        // incomplete and only one of these four attempts can ever fail the check.
        for _ in 0..<4 {
            guard end > 0 else { return "" }
            if let candidate = String(bytes: bytes[0..<end], encoding: .utf8) { return candidate }
            end -= 1
        }
        return ""
    }
}

/// The page viewport a read measured against, in the **same space** as the boxes beside it.
///
/// Reported **once per result**, not once per element, because it is one fact about the read: every
/// element in one report was judged against this rect, and repeating it per row would cost more than the
/// rows and invite a caller to think two elements could have different viewports.
///
/// The space is the report's own: CSS pixels in ``EngineDistilledDOM`` (whose outline coordinates are
/// never converted) and content-view points in ``EngineElementHandles`` (whose boxes
/// `CefViewportCoordinates` converts, viewport included). A viewport reported in a different space from
/// the boxes it explains would be worse than no viewport at all — see `CefViewportCoordinates.native(_:)`.
///
/// Absent in a report that does not carry one: a page that never stated its viewport, or an older engine.
public struct EngineViewport: Sendable, Equatable, Decodable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// Where one document's own scroll is, as the page measured it.
///
/// Carried by ``EngineTab/requestScrollPosition(timeout:)`` and returned by `scroll` and
/// `scroll_into_view`. Every value is in **CSS pixels of the document that reported** and needs no
/// coordinate conversion: `x`/`y` are the window's own scroll offsets, `scrollWidth`/`scrollHeight`
/// the scrollable extent, and `viewportWidth`/`viewportHeight` the visual viewport. They say whether
/// the document moved and whether there is anywhere left to go — not which inner scroller a wheel
/// event reached, which no read can know (`FIELD-NOTES-16.md` §3).
///
/// `Encodable` as well as `Decodable` because the tool payload carries it back out; the coding keys
/// are the agreement between the injected script and this type.
public struct EngineScrollPosition: Sendable, Equatable, Codable {
    public var x: Double
    public var y: Double
    public var scrollWidth: Double
    public var scrollHeight: Double
    public var viewportWidth: Double
    public var viewportHeight: Double

    public init(
        x: Double,
        y: Double,
        scrollWidth: Double,
        scrollHeight: Double,
        viewportWidth: Double,
        viewportHeight: Double
    ) {
        self.x = x
        self.y = y
        self.scrollWidth = scrollWidth
        self.scrollHeight = scrollHeight
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
    }

    enum CodingKeys: String, CodingKey {
        case x, y
        case scrollWidth = "scroll_width"
        case scrollHeight = "scroll_height"
        case viewportWidth = "viewport_width"
        case viewportHeight = "viewport_height"
    }
}

/// What a page said about its own structure, via ``EngineTab/requestDistilledDOM(maxNodes:timeout:)``.
///
/// Every field here is page-authored — the title and language a page writes, the headings it declares
/// and the links it offers — which is why a tool result built from this carries `provenance: pageContent`.
/// `nodeCount` and `isTruncated` are the only two facts that are ours, and they are the *read's*, not the
/// page's: see ``EngineDistilledDOMReport``. A value type rather than bare JSON for the same reason
/// ``EnginePageText`` is one — "we stopped at the bound" has to be *sayable*, or a caller that received a
/// partial structure will read it as a complete page.
///
/// `Decodable` and deliberately **not** `Encodable`: the direction is the point — the page reports this to
/// us, we never send it back — and the coding keys are the agreement between the injected script and
/// ``EngineDistilledDOMReport``, which is the part most likely to break silently.
public struct EngineDistilledDOM: Sendable, Equatable, Decodable {
    /// One heading, `level` being 1–6 and `text` the rendered text a person would read.
    public struct Heading: Sendable, Equatable, Decodable {
        public var level: Int
        public var text: String

        public init(level: Int, text: String) {
            self.level = level
            self.text = text
        }
    }

    /// One link: the text a person would click and the **absolute** address it points at.
    public struct Link: Sendable, Equatable, Decodable {
        public var text: String
        public var href: String

        public init(text: String, href: String) {
            self.text = text
            self.href = href
        }
    }

    /// One element in a bounded outline of the top document.
    ///
    /// `classes` is the element's `class` attribute verbatim, not a list: it is what a caller needs to
    /// *write a selector*, and splitting it would lose the order the page wrote. `text` is the element's
    /// own rendered text, trimmed and short — enough to recognise a control, never a page dump.
    ///
    /// `inViewport`/`isClipped` are computed by the page, in CSS pixels, against the report's
    /// ``EngineDistilledDOM/viewport``. **Viewport intersection only**: an element scrolled out of an
    /// inner scroll container still has a box inside the viewport and reads unclipped (`WS-R2`, v1).
    public struct OutlineNode: Sendable, Equatable, Decodable {
        public var depth: Int
        public var tag: String
        public var id: String?
        public var classes: String?
        public var role: String?
        public var label: String?
        public var text: String?
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        /// Whether the element's whole box lies inside the viewport rect.
        ///
        /// Absent in a report that predates the flag decodes as `true`, which is what this read assumed
        /// before the flag existed: every node it reported was implicitly on the page. A default of
        /// `false` would invent a new claim — "this element is off screen" — for every row of an older
        /// engine's answer, and a caller would act on a lie rather than on the old, weaker reading.
        public var inViewport: Bool
        /// Whether any part of the element's box lies outside the viewport rect.
        ///
        /// The complement of ``inViewport`` in v1, and reported beside it rather than derived from it
        /// because the two diverge the moment ancestor clipping is modelled: an element inside an inner
        /// scroll container can be clipped while its own box is inside the viewport. Absent in an older
        /// report decodes as `false` — the same "assume nothing was clipped" reading ``inViewport``
        /// preserves.
        public var isClipped: Bool

        public init(
            depth: Int, tag: String, id: String? = nil, classes: String? = nil,
            role: String? = nil, label: String? = nil, text: String? = nil,
            x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0,
            inViewport: Bool = true, isClipped: Bool = false
        ) {
            self.depth = depth
            self.tag = tag
            self.id = id
            self.classes = classes
            self.role = role
            self.label = label
            self.text = text
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.inViewport = inViewport
            self.isClipped = isClipped
        }

        enum CodingKeys: String, CodingKey {
            case depth, tag, id, classes, role, label, text, x, y, width, height
            case inViewport = "in_viewport"
            case isClipped = "is_clipped"
        }

        /// Hand-written so the two additive keys do not make an older report fatal — the same rule
        /// ``EngineElementHandles/invalidSelector`` follows, with the defaults documented on the fields.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            depth = try container.decode(Int.self, forKey: .depth)
            tag = try container.decode(String.self, forKey: .tag)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            classes = try container.decodeIfPresent(String.self, forKey: .classes)
            role = try container.decodeIfPresent(String.self, forKey: .role)
            label = try container.decodeIfPresent(String.self, forKey: .label)
            text = try container.decodeIfPresent(String.self, forKey: .text)
            x = try container.decode(Double.self, forKey: .x)
            y = try container.decode(Double.self, forKey: .y)
            width = try container.decode(Double.self, forKey: .width)
            height = try container.decode(Double.self, forKey: .height)
            inViewport = try container.decodeIfPresent(Bool.self, forKey: .inViewport) ?? true
            isClipped = try container.decodeIfPresent(Bool.self, forKey: .isClipped) ?? false
        }
    }

    public var title: String
    public var lang: String?
    public var url: String?
    public var headings: [Heading]
    public var links: [Link]
    /// The document outline, present only for a read that asked for it.
    ///
    /// `get_distilled_dom` never populates it and `get_dom_outline` never populates `headings`/`links`:
    /// they are two questions with two bounds, sharing one report shape so the transport, the nonce
    /// handling and the untrusted-JSON rules stay in one place.
    public var outline: [OutlineNode]?
    /// The viewport the outline's `inViewport`/`isClipped` flags were judged against, **once per
    /// result**, in the same CSS pixels the outline's `x`/`y`/`width`/`height` are in.
    ///
    /// `nil` for a read that did not report one: `get_distilled_dom` never has an outline to judge, and an
    /// older engine reports nothing here. It is **not** converted to content-view points, because the
    /// outline coordinates beside it are not either — the distilled report is delivered unconverted (see
    /// `CefViewportCoordinates`), so a converted viewport would be the mismatch, not the fix.
    public var viewport: EngineViewport?
    /// How many structural nodes the page considered before it stopped — at most the requested bound.
    public var nodeCount: Int
    /// Whether the page had more structure than the bound allowed, so `headings` and `links` are a
    /// prefix.
    ///
    /// Reported by the *page's own script*, which is the only place that can know: the bound is applied
    /// where the DOM is walked, and nothing above the script ever sees the nodes it declined to read.
    public var isTruncated: Bool

    public init(
        title: String,
        lang: String?,
        url: String?,
        headings: [Heading],
        links: [Link],
        outline: [OutlineNode]? = nil,
        viewport: EngineViewport? = nil,
        nodeCount: Int,
        isTruncated: Bool
    ) {
        self.title = title
        self.lang = lang
        self.url = url
        self.headings = headings
        self.links = links
        self.outline = outline
        self.viewport = viewport
        self.nodeCount = nodeCount
        self.isTruncated = isTruncated
    }

    enum CodingKeys: String, CodingKey {
        case title, lang, url, headings, links, outline, viewport
        case nodeCount = "node_count"
        case isTruncated = "is_truncated"
    }
}

/// A page's report of its own structure, as the page sends it.
///
/// The transport is one string, and this is the type that knows how to read and judge it. It lives in the
/// seam rather than in a backend for the same reason ``EnginePageTextReport`` does: the *agreement*
/// between the script that writes the string and the code that parses it is the part most likely to break
/// silently, and every symptom of a mismatch points at the page.
///
/// The shape is:
///
///     <sentinel><nonce>:<json>
///
/// Only the **first** colon is a separator: everything after the nonce is the page's JSON, which is
/// free-form and may contain colons, braces and the sentinel itself, so the split is bounded rather than
/// greedy.
///
/// There is no count in the frame, and that is the decision that separates this report from
/// ``EnginePageTextReport``. The page-text frame carries a byte total because a byte cap has to be applied
/// to the text *there*; here the **script** enforces the bound and reports `nodeCount`/`isTruncated`
/// *inside* the JSON, so the body is complete or it is nothing. A JSON body is never byte-truncated,
/// because truncating JSON yields invalid JSON — and a frame that does not parse is a **failure** (`nil`
/// at the engine seam, the typed error above it), never a partial answer that reads as a short page.
public struct EngineDistilledDOMReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// Distinct from ``EnginePageTextReport/sentinel`` — neither is a prefix of the other — so the two
    /// reads can share one console channel without either mistaking the other's traffic for its own. Like
    /// that sentinel, it exists to pick *our* reports out of the page's ordinary console traffic, so its
    /// absence is what makes everything else ignorable rather than suspicious.
    public static let sentinel = "__crab_distilled_dom__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// The structure the page reported, which parsed in full or not at all.
    public var dom: EngineDistilledDOM

    public init(nonce: String, dom: EngineDistilledDOM) {
        self.nonce = nonce
        self.dom = dom
    }

    /// Parses one report, or `nil` for anything that is not one of ours.
    ///
    /// Strict about the **frame** and about the **body**, unlike ``EnginePageTextReport/parse(_:)``,
    /// which is forgiving about the text: a frame with no nonce, or a body that is not the JSON we
    /// expect, is dropped rather than half-read. That strictness is the decision — a report nobody can
    /// parse already looks exactly like a page that never answered, and returning a partial structure
    /// would be worse, because a caller has no way to tell it from a short page.
    ///
    /// The frame itself (sentinel, nonce, bounded body split) is ``EngineConsoleReport``, shared with
    /// every other JSON-bodied read; this is the frame plus the decode below.
    public static func parse(_ message: String) -> EngineDistilledDOMReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``.
    ///
    /// Split out so a dispatch that has *routed by sentinel* — rather than re-checking every prefix —
    /// can hand the frame to the right report without re-parsing the frame a second time.
    public static func decode(_ frame: EngineConsoleReport) -> EngineDistilledDOMReport? {
        guard let data = frame.body.data(using: .utf8),
              let dom = try? JSONDecoder().decode(EngineDistilledDOM.self, from: data)
        else { return nil }
        return EngineDistilledDOMReport(nonce: frame.nonce, dom: dom)
    }
}

/// What an element read should enumerate.
///
/// `interactive` is the page's links, buttons, fields and interactive roles. `matching` replaces that
/// selector with the caller's, so a plain-text row (a file listing's `<strong>`) becomes addressable
/// — one handle per visible match (`FIELD-NOTES-10.md` §1, `FIELD-NOTES-8.md` N8).
public enum EngineElementScope: Sendable, Equatable {
    case interactive
    case matching(String)
}

/// One element read's inputs: the frame, what to enumerate, and the element bound.
///
/// A value rather than four positional overloads. The three travel together at every call site, and
/// every future axis should widen this type rather than adding another method to the seam.
public struct EngineElementQuery: Sendable, Equatable {
    public var frameID: String?
    public var scope: EngineElementScope
    public var maxHandles: Int

    public init(
        frameID: String? = nil,
        scope: EngineElementScope = .interactive,
        maxHandles: Int
    ) {
        self.frameID = frameID
        self.scope = scope
        self.maxHandles = maxHandles
    }
}

/// The answer to an element read.
///
/// `nil` from ``EngineTab/requestElementHandles(_:timeout:)`` is "the page did not answer". This type
/// separates the two successful-or-refused answers the old optional return conflated:
/// `.handles` is the page's list, and `.unsupported` is a **capability** answer — the backend can read
/// the interactive list but cannot enumerate a selector's matches. A capability boolean used to exist
/// to make that distinction; the return type now makes it.
public enum EngineElementRead: Sendable, Equatable {
    case handles(EngineElementHandles)
    case unsupported
}

/// What a page said about the elements an agent can act on, via
/// ``EngineTab/requestElementHandles(_:timeout:)``.
///
/// The counterpart of ``EngineDistilledDOM`` for *acting* rather than reading: where that carries the
/// page's shape, this carries the elements a caller could click or type into, each with the handle the
/// page reports. A document-generation token and a node registry prevent a later document or a
/// replacement node from reusing an old handle. A stale handle produces a typed error rather than
/// a click at a guessed position.
///
/// Handles are **stable only while the DOM is.** A re-render invalidates some of them, and the honest
/// response is to re-read — so a caller that caches handles across a mutation is relying on something
/// this read does not promise.
///
/// `Decodable` and deliberately **not** `Encodable`, exactly as ``EngineDistilledDOM`` is: the page
/// reports this to us, we never send it back, and the coding keys are the agreement between the
/// injected script and ``EngineElementHandlesReport`` — the part most likely to break silently.
public struct EngineElementHandles: Sendable, Equatable, Decodable {
    /// One addressable element.
    public struct Element: Sendable, Equatable, Decodable {
        /// An opaque, document-scoped node identity resolved by a later click or text insertion.
        public var handle: String
        /// The element's role, derived from tag/`type`/`role` by a small documented mapping.
        public var role: String
        /// The element's rendered text, whitespace-collapsed and capped by the script.
        public var text: String
        /// The element's viewport rectangle, or `nil` when the page reported none.
        ///
        /// Optional, and that is a decision: a single element without a box is not worth discarding the
        /// whole report over, so a missing box decodes as *absent* rather than failing the body — the
        /// same reason a page that has no language reports `null` for `lang`.
        public var box: Box?
        /// The frame that owns this handle, stamped by the engine. `nil` means the top document.
        public var frameID: String?
        public var nativeControl: String?
        /// The element's tag and its own `id`/`name` attributes, when it has them.
        ///
        /// Identity rather than a promise of a stable CSS selector: a page may have no id at all, and a
        /// selector built from a class can match a different row after a re-sort. These are what let a
        /// caller correlate a handle with the `get_dom_outline` node it came from — and, for a repeated
        /// table row, tell one row's handle from its neighbour's (`FIELD-NOTES-8.md` N7).
        public var tag: String?
        public var id: String?
        public var name: String?
        /// The link's resolved address for an `<a>` element, `nil` for anything else.
        ///
        /// Resolved absolute (`el.href`), capped at 2048 chars by the script — so an agent can
        /// collect a table of links without a second `get_distilled_dom` read (`FIELD-NOTES-12`).
        /// Page-authored, like the element's text: it rides `provenance: pageContent` for the
        /// whole result and is never treated as an instruction. Absent in an older report
        /// decodes as `nil` (an element with no address the page reported).
        public var href: String?
        /// Whether the element's whole box lies inside the viewport rect, as the page measured both.
        ///
        /// Computed **in the page, in CSS pixels**, because that is the space the box is in. The engine
        /// converts both the box and the viewport beside it to content-view points on the way out (page
        /// zoom); deciding the flag here means it crosses as a boolean and needs no conversion, and the
        /// answer stays the page's own rather than a second one derived from the converted pair.
        ///
        /// Absent in a report that predates the flag decodes as `true`, which is what this read assumed
        /// before the flag existed: every element it reported was implicitly on the page. Defaulting to
        /// `false` would invent "this element is off screen" for every row of an older engine's answer.
        public var inViewport: Bool
        /// Whether any part of the element's box lies outside the viewport rect.
        ///
        /// The complement of ``inViewport`` in v1, and reported beside it rather than derived from it
        /// because the two diverge once ancestor clipping is modelled: an element scrolled out of an
        /// inner scroll container can be clipped while its own box is inside the viewport. v1 is
        /// **viewport intersection only** — that limit is in the tool's note too. Absent in an older
        /// report decodes as `false`: the same "assume nothing was clipped" reading ``inViewport``
        /// preserves.
        public var isClipped: Bool

        public init(
            handle: String,
            role: String,
            text: String,
            box: Box?,
            frameID: String? = nil,
            nativeControl: String? = nil,
            tag: String? = nil,
            id: String? = nil,
            name: String? = nil,
            href: String? = nil,
            inViewport: Bool = true,
            isClipped: Bool = false
        ) {
            self.handle = handle
            self.role = role
            self.text = text
            self.box = box
            self.frameID = frameID
            self.nativeControl = nativeControl
            self.tag = tag
            self.id = id
            self.name = name
            self.href = href
            self.inViewport = inViewport
            self.isClipped = isClipped
        }

        enum CodingKeys: String, CodingKey {
            case handle, role, text, box, frameID, nativeControl, tag, id, name, href
            case inViewport = "in_viewport"
            case isClipped = "is_clipped"
        }

        /// Hand-written so the two additive keys do not make an older report fatal — the same rule
        /// ``EngineElementHandles/invalidSelector`` follows, with the defaults documented on the fields.
        ///
        /// `frameID` keeps the key a synthesized decoder gave it (`frameID`): the engine stamps it in
        /// Swift, so it never appears on the wire, and renaming the key here would be a silent change to
        /// a field no script sends.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            handle = try container.decode(String.self, forKey: .handle)
            role = try container.decode(String.self, forKey: .role)
            text = try container.decode(String.self, forKey: .text)
            box = try container.decodeIfPresent(Box.self, forKey: .box)
            frameID = try container.decodeIfPresent(String.self, forKey: .frameID)
            nativeControl = try container.decodeIfPresent(String.self, forKey: .nativeControl)
            tag = try container.decodeIfPresent(String.self, forKey: .tag)
            id = try container.decodeIfPresent(String.self, forKey: .id)
            name = try container.decodeIfPresent(String.self, forKey: .name)
            href = try container.decodeIfPresent(String.self, forKey: .href)
            inViewport = try container.decodeIfPresent(Bool.self, forKey: .inViewport) ?? true
            isClipped = try container.decodeIfPresent(Bool.self, forKey: .isClipped) ?? false
        }
    }

    /// A viewport rectangle normalized from renderer geometry to content-view points, including page
    /// zoom and using a top-left origin. Native input and overlays consume it without further scaling.
    public struct Box: Sendable, Equatable, Decodable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// The addressable elements the page offered, in DOM order, up to the bound the caller asked for.
    public var elements: [Element]
    /// Whether the page had more addressable elements than the bound allowed, so `elements` is a
    /// **prefix**.
    ///
    /// Reported by the *page's own script*, which is the only place that can know: the bound is applied
    /// where the DOM is walked, and nothing above the script ever sees the elements it declined to read.
    public var isTruncated: Bool
    /// Whether the caller's `scope` was not valid CSS, so the page matched nothing **because the
    /// selector was wrong** rather than because nothing matched.
    ///
    /// A distinct fact from an empty list: one asks the caller to fix its selector and the other says
    /// the document has no such node. Absent in an older report decodes as `false`, which is the same
    /// answer as "reported valid" — a report that says nothing about a scope is not a selector failure.
    public var invalidSelector: Bool
    /// The document's mutation generation as of this read (DEC-21): a counter the page's own
    /// `MutationObserver` increments once per child-list or text mutation batch.
    ///
    /// This is the one mechanism "did the page move?" has — `documentVersion` only increments on the
    /// navigation-start edge, so an SPA re-render or an XHR row swap leaves it unchanged, which is
    /// exactly the class this counter exists to catch. Per-document: a navigation resets it, so it is
    /// compared for **inequality** across an action, never for magnitude. Absent in an older report
    /// decodes as `0`, which reads as "a document that never moved" — the same additive rule
    /// ``invalidSelector`` follows.
    public var mutationGen: Int
    /// The viewport every element's ``Element/inViewport`` and ``Element/isClipped`` were judged
    /// against, **once per result**, in content-view points like the boxes beside it.
    ///
    /// `nil` in a report that did not carry one (an older engine, a fake): the flags then read as the
    /// pre-flag assumption, and a caller has nothing to measure them against. It is converted by
    /// `CefViewportCoordinates.native(_:)` in the same step as the boxes — a viewport left in CSS pixels
    /// beside point-space boxes would be the exact mismatch this field exists to avoid.
    public var viewport: EngineViewport?

    public init(
        elements: [Element],
        isTruncated: Bool,
        invalidSelector: Bool = false,
        mutationGen: Int = 0,
        viewport: EngineViewport? = nil
    ) {
        self.elements = elements
        self.isTruncated = isTruncated
        self.invalidSelector = invalidSelector
        self.mutationGen = mutationGen
        self.viewport = viewport
    }

    enum CodingKeys: String, CodingKey {
        case elements
        case isTruncated = "is_truncated"
        case invalidSelector = "invalid_selector"
        case mutationGen = "mutation_gen"
        case viewport
    }

    /// Hand-written so the additive `invalid_selector`, `mutation_gen` and `viewport` keys do not make an
    /// older report fatal.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        elements = try container.decode([Element].self, forKey: .elements)
        isTruncated = try container.decode(Bool.self, forKey: .isTruncated)
        invalidSelector = try container.decodeIfPresent(Bool.self, forKey: .invalidSelector) ?? false
        mutationGen = try container.decodeIfPresent(Int.self, forKey: .mutationGen) ?? 0
        viewport = try container.decodeIfPresent(EngineViewport.self, forKey: .viewport)
    }
}

/// A page's report of its own addressable elements, as the page sends it.
///
/// The transport is one string and the frame is ``EngineConsoleReport``, shared with
/// ``EngineDistilledDOMReport``: a sentinel that marks the report as ours, a nonce that ties it to the
/// read, and then the JSON body. What differs is only the body's type, which is why the two reports
/// share one framing implementation and each adds only its decode.
///
/// There is no count in the frame and no byte cap, for the reason recorded on
/// ``EngineDistilledDOMReport``: the **script** enforces the bound (`maxHandles`) and reports
/// `is_truncated` *inside* the JSON, so the body is complete or it is nothing. A JSON body is never
/// byte-truncated, because truncating JSON yields invalid JSON — and a frame that does not parse is a
/// **failure** (`nil` at the engine seam, the typed error above it), never a partial answer that reads
/// as a short page.
public struct EngineElementHandlesReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// Distinct from ``EnginePageTextReport/sentinel`` and from ``EngineDistilledDOMReport/sentinel`` —
    /// none is a prefix of another — so the three reads share one console channel without any mistaking
    /// another's traffic for its own.
    public static let sentinel = "__crab_element_handles__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// The elements the page reported, which parsed in full or not at all.
    public var handles: EngineElementHandles

    public init(nonce: String, handles: EngineElementHandles) {
        self.nonce = nonce
        self.handles = handles
    }

    /// Parses one report, or `nil` for anything that is not one of ours. Strict about the frame and the
    /// body, exactly as ``EngineDistilledDOMReport/parse(_:)`` is, and for the same reason.
    public static func parse(_ message: String) -> EngineElementHandlesReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``; see
    /// ``EngineDistilledDOMReport/decode(_:)`` for why this is separate from ``parse(_:)``.
    public static func decode(_ frame: EngineConsoleReport) -> EngineElementHandlesReport? {
        guard let data = frame.body.data(using: .utf8),
              let handles = try? JSONDecoder().decode(EngineElementHandles.self, from: data)
        else { return nil }
        return EngineElementHandlesReport(nonce: frame.nonce, handles: handles)
    }
}

/// What a page said about **one** element's current box, via
/// ``EngineTab/requestElementBox(handle:timeout:)``.
///
/// The element read's single-element counterpart, and the difference is the whole reason it exists: the
/// list read is bounded and describes many elements, while this answers precisely "where is *this*
/// handle **now**". A caller that already has a handle uses this to re-derive the point to click, so the
/// answer must be current rather than cached — the page answers in the same walk that resolves the
/// handle, so there is no window between resolving and measuring.
///
/// `box` is the renderer rectangle normalized to content-view points including page zoom, the same
/// shape ``EngineElementHandles/Box`` is, and
/// reuse rather than a parallel type is deliberate: a second rectangle type would be a second place for
/// "which corner is the origin" to be answered differently.
/// The predicates `EngineElementBox.isActionable` requires, in the acting vocabulary.
///
/// One vocabulary for three readers: the actionability check, the failure detail an act verb returns,
/// and the guarantee in its `tools/list` summary. Sharing it is what keeps a summary from claiming a
/// predicate the implementation does not enforce; adding one here changes all three, and the switch
/// in the check makes the compiler point at every place that has to decide what "satisfied" means.
public enum ElementActionability: String, CaseIterable, Sendable {
    case visible
    case enabled
    case stable
    case receivesEvents

    /// Positive phrasing for a tool summary, in the order a person would say it.
    public var guarantee: String {
        switch self {
        case .visible: "visible"
        case .enabled: "enabled"
        case .stable: "still"
        case .receivesEvents: "not covered"
        }
    }

    /// Failure phrasing for an act verb's error. Deliberately contains **no page-authored text**:
    /// these are facts the puppeteer owns, and an error string is the last place a caller would
    /// treat text as untrusted.
    public var failure: String {
        switch self {
        case .visible: "hidden"
        case .enabled: "disabled"
        case .stable: "moving between measurements"
        case .receivesEvents: "covered at its centre"
        }
    }

    public func isSatisfied(by element: EngineElementBox) -> Bool {
        switch self {
        case .visible: element.isVisible
        case .enabled: element.isEnabled
        case .stable: element.isStable
        case .receivesEvents: element.receivesEvents
        }
    }
}

public struct EngineElementBox: Sendable, Equatable {
    public var role: String
    public var box: EngineElementHandles.Box
    public var isVisible: Bool
    public var isEnabled: Bool
    public var isEditable: Bool
    public var receivesEvents: Bool
    public var isStable: Bool
    public var nativeControl: String?

    public init(role: String, box: EngineElementHandles.Box, isVisible: Bool = true,
                isEnabled: Bool = true, isEditable: Bool? = nil,
                receivesEvents: Bool = true, isStable: Bool = true, nativeControl: String? = nil) {
        self.role = role
        self.box = box
        self.isVisible = isVisible
        self.isEnabled = isEnabled
        self.isEditable = isEditable ?? (role == "textbox")
        self.receivesEvents = receivesEvents
        self.isStable = isStable
        self.nativeControl = nativeControl
    }

    public var isActionable: Bool {
        // The four named predicates, then the box itself: a finite, positive-area rect is what makes
        // the centre a point at all, and it is not one of the conditions a page reports.
        ElementActionability.allCases.allSatisfy { $0.isSatisfied(by: self) }
            && box.x.isFinite && box.y.isFinite && box.width.isFinite && box.height.isFinite
            && box.width > 0 && box.height > 0
    }

    public var canType: Bool { isActionable && isEditable }
}

/// The body of a box re-derivation: whether the page found the handle, and what it found.
///
/// `found` is carried rather than inferred from optional fields, because the two absences are different
/// facts and one of them is not an absence at all. `found == false` is the page saying "no element
/// carries this handle" — a **successful, meaningful answer** that is exactly the staleness signal the
/// handle model is built on. A `nil` report from the engine is "the page never answered", which is a
/// different failure with a different repair.
///
/// A handle that resolves to an element with no box (a collapsed or hidden one) decodes with
/// `found == false` as well, and that is the same rule the element-list script applies when it excludes
/// zero-area elements: a click needs a point, so an element with no rectangle is not addressable. The
/// script enforces it once, in the one place that can measure.
///
/// `Decodable` and deliberately **not** `Encodable`, exactly as the other reports are: the page reports
/// this to us, and the coding keys are the agreement between the injected script and this type.
public struct EngineElementBoxSlot: Sendable, Equatable, Decodable {
    /// Whether the page found an element for this handle with a usable box.
    public var found: Bool
    /// The element's role, when it was found.
    public var role: String?
    /// The element's viewport rectangle, when it was found.
    public var box: EngineElementHandles.Box?
    public var isVisible: Bool
    public var isEnabled: Bool
    public var isEditable: Bool
    public var receivesEvents: Bool
    public var isStable: Bool
    public var nativeControl: String?

    public init(found: Bool, role: String? = nil, box: EngineElementHandles.Box? = nil,
                isVisible: Bool = true, isEnabled: Bool = true, isEditable: Bool? = nil,
                receivesEvents: Bool = true, isStable: Bool = true, nativeControl: String? = nil) {
        self.found = found
        self.role = role
        self.box = box
        self.isVisible = isVisible
        self.isEnabled = isEnabled
        self.isEditable = isEditable ?? (role == "textbox")
        self.receivesEvents = receivesEvents
        self.isStable = isStable
        self.nativeControl = nativeControl
    }

    private enum CodingKeys: String, CodingKey {
        case found, role, box, isVisible, isEnabled, isEditable, receivesEvents, isStable, nativeControl
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        found = try container.decode(Bool.self, forKey: .found)
        role = try container.decodeIfPresent(String.self, forKey: .role)
        box = try container.decodeIfPresent(EngineElementHandles.Box.self, forKey: .box)
        isVisible = try container.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isEditable = try container.decodeIfPresent(Bool.self, forKey: .isEditable) ?? (role == "textbox")
        receivesEvents = try container.decodeIfPresent(Bool.self, forKey: .receivesEvents) ?? true
        isStable = try container.decodeIfPresent(Bool.self, forKey: .isStable) ?? true
        nativeControl = try container.decodeIfPresent(String.self, forKey: .nativeControl)
    }

    /// The element as an addressable value, or `nil` for a handle that addresses nothing clickable.
    ///
    /// The single place the three fields are read together, so "found but no box" cannot be interpreted
    /// two ways by two callers: it is an absence, here as it is in the script.
    public var element: EngineElementBox? {
        guard found, let box else { return nil }
        return EngineElementBox(role: role ?? "", box: box, isVisible: isVisible,
                                isEnabled: isEnabled, isEditable: isEditable,
                                receivesEvents: receivesEvents, isStable: isStable, nativeControl: nativeControl)
    }
}

/// A page's report of one element's current box, as the page sends it.
///
/// The transport is one string and the frame is ``EngineConsoleReport``, shared with the other JSON-bodied
/// reads: a sentinel that marks the report as ours, a nonce that ties it to the read, and then the JSON
/// body. What differs is only the body's type, which is why this shares the framing implementation and
/// adds only its decode.
///
/// There is no bound in the frame, unlike ``EngineElementHandlesReport``: the answer is about a single
/// element, so there is nothing for the script to stop walking and nothing to report as truncated.
public struct EngineElementBoxReport: Sendable, Equatable {
    /// The marker the injected script prefixes its report with.
    ///
    /// Distinct from the other three sentinels — none is a prefix of another — so all four reads share
    /// one console channel without any mistaking another's traffic for its own.
    public static let sentinel = "__crab_element_box__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// Whether the handle resolved, and to what.
    public var slot: EngineElementBoxSlot

    public init(nonce: String, slot: EngineElementBoxSlot) {
        self.nonce = nonce
        self.slot = slot
    }

    /// Parses one report, or `nil` for anything that is not one of ours. Strict about the frame and the
    /// body, exactly as ``EngineElementHandlesReport/parse(_:)`` is, and for the same reason.
    public static func parse(_ message: String) -> EngineElementBoxReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``; see
    /// ``EngineDistilledDOMReport/decode(_:)`` for why this is separate from ``parse(_:)``.
    public static func decode(_ frame: EngineConsoleReport) -> EngineElementBoxReport? {
        guard let data = frame.body.data(using: .utf8),
              let slot = try? JSONDecoder().decode(EngineElementBoxSlot.self, from: data)
        else { return nil }
        return EngineElementBoxReport(nonce: frame.nonce, slot: slot)
    }
}

/// A page's report of where its own scroll is, as the page sends it.
///
/// The same transport as the other JSON-bodied reads — a sentinel, a nonce, then the body — and the
/// body needs **no** coordinate transform, because a scroll position is CSS pixels by definition and
/// is never passed to an input API. That is also why this report is delivered without the viewport
/// conversion the element reports use.
public struct EngineScrollPositionReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    public static let sentinel = "__crab_scroll_position__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it.
    public var nonce: String
    /// The document's scroll offsets and extent at the moment of the read.
    public var position: EngineScrollPosition

    public init(nonce: String, position: EngineScrollPosition) {
        self.nonce = nonce
        self.position = position
    }

    /// Parses one report, or `nil` for anything that is not one of ours.
    public static func parse(_ message: String) -> EngineScrollPositionReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``.
    public static func decode(_ frame: EngineConsoleReport) -> EngineScrollPositionReport? {
        guard let data = frame.body.data(using: .utf8),
              let position = try? JSONDecoder().decode(EngineScrollPosition.self, from: data)
        else { return nil }
        return EngineScrollPositionReport(nonce: frame.nonce, position: position)
    }
}

/// What `document.querySelector` matched at one moment, via
/// ``EngineTab/requestSelectorMatch(selector:timeout:)``.
///
/// Three facts, and carrying all three rather than one boolean is the whole point: the honest answers to
/// "is it there yet" are not two. `matched` says the selector found an element at all; `found` says it
/// found one the acting verbs could use — an element with a positive-area box, the same rule
/// ``elementHelpersJS``'s `boxOf` applies when it decides what is addressable. A selector that matches a
/// hidden element (`matched == true`, `found == false`) and one that matches nothing (`matched == false`)
/// are therefore distinguishable, which is what an agent waiting for a spinner to go *and* one waiting
/// for a button to come both need.
///
/// `invalid` is the third answer: a selector that is not valid CSS makes `querySelector` throw. Reporting
/// that as "no match" would spend a whole budget on a syntax error the caller could have been told about
/// at once.
///
/// Every value here is page-authored in the sense that matters — the element, its role and its box are
/// the page's — so a tool result built from this carries `provenance: pageContent`.
///
/// `Decodable` and deliberately **not** `Encodable`, exactly as the other reports are: the page reports
/// this to us, and the coding keys are the agreement between the injected script and
/// ``EngineSelectorMatchReport``.
public struct EngineSelectorMatch: Sendable, Equatable, Decodable {
    /// Whether the selector is valid CSS. When `true`, the other fields are meaningless.
    public var invalid: Bool
    /// Whether the selector matched an element, visible or not.
    public var matched: Bool
    /// Whether the matched element has a positive-area box — an addressable element.
    ///
    /// Implies ``matched``; `found` is the acting verbs' notion of "there", not merely "present in the
    /// DOM", and the two are reported separately on purpose.
    public var found: Bool
    /// The page's own address for the matched element, when it was found.
    public var handle: String?
    /// The element's role, when it was found.
    public var role: String?
    /// The element's viewport rectangle, when it was found.
    public var box: EngineElementHandles.Box?

    public init(
        invalid: Bool = false,
        matched: Bool = false,
        found: Bool = false,
        handle: String? = nil,
        role: String? = nil,
        box: EngineElementHandles.Box? = nil
    ) {
        self.invalid = invalid
        self.matched = matched
        self.found = found
        self.handle = handle
        self.role = role
        self.box = box
    }
}

/// A page's report of what a selector matched, as the page sends it.
///
/// The transport is one string and the frame is ``EngineConsoleReport``, shared with the other JSON-bodied
/// reads: a sentinel that marks the report as ours, a nonce that ties it to the probe, and then the JSON
/// body. What differs is only the body's type, which is why this shares the framing implementation and
/// adds only its decode.
public struct EngineSelectorMatchReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// Distinct from the other four sentinels — none is a prefix of another — so all five reads share one
    /// console channel without any mistaking another's traffic for its own.
    public static let sentinel = "__crab_selector_match__"

    /// The nonce the probe minted, so a report can be matched to the probe that asked for it. A stale
    /// report, or one a page invented, carries the wrong nonce and is dropped.
    public var nonce: String
    /// What the selector matched, which is a complete answer or nothing.
    public var match: EngineSelectorMatch

    public init(nonce: String, match: EngineSelectorMatch) {
        self.nonce = nonce
        self.match = match
    }

    /// Parses one report, or `nil` for anything that is not one of ours. Strict about the frame and the
    /// body, exactly as ``EngineElementBoxReport/parse(_:)`` is, and for the same reason.
    public static func parse(_ message: String) -> EngineSelectorMatchReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``; see
    /// ``EngineDistilledDOMReport/decode(_:)`` for why this is separate from ``parse(_:)``.
    public static func decode(_ frame: EngineConsoleReport) -> EngineSelectorMatchReport? {
        guard let data = frame.body.data(using: .utf8),
              let match = try? JSONDecoder().decode(EngineSelectorMatch.self, from: data)
        else { return nil }
        return EngineSelectorMatchReport(nonce: frame.nonce, match: match)
    }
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

    /// The page's text selection changed, or was cleared (`nil`).
    ///
    /// A **push**, not one of the reads: the page reports it when a person selects, so there is no
    /// nonce and no waiter. The default is a no-op — a backend that never reports a selection is not
    /// claiming one exists.
    func engineTab(_ tab: any EngineTab, didChangeSelection selection: EngineSelection?)

    /// Whether a person's page context menu may offer Ask agent. Default is false.
    func engineTab(_ tab: any EngineTab, shouldOfferAskAgent request: EngineContextMenuRequest) -> Bool
    /// The person selected Ask agent; the product decides how to collect and display that request.
    func engineTab(_ tab: any EngineTab, didRequestAskAgent request: EngineContextMenuRequest)
    /// Native or agent dialog response invalidates page assumptions just like a person correction.
    func engineTab(_ tab: any EngineTab, didResolveDialog id: String)

    /// A native surface appeared or went away. Pushed so the person UI can name what a tab is
    /// waiting on without polling every engine tab, and so the agent panel's surface list is a fact
    /// rather than a stale render.
    func engineTab(_ tab: any EngineTab, didChangeSurfaces surfaces: [EngineNativeSurface])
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
    public func engineTab(_ tab: any EngineTab, didChangeSelection selection: EngineSelection?) {}
    public func engineTab(_ tab: any EngineTab, shouldOfferAskAgent request: EngineContextMenuRequest) -> Bool { false }
    public func engineTab(_ tab: any EngineTab, didRequestAskAgent request: EngineContextMenuRequest) {}
    public func engineTab(_ tab: any EngineTab, didResolveDialog id: String) {}
    public func engineTab(_ tab: any EngineTab, didChangeSurfaces surfaces: [EngineNativeSurface]) {}
}


// MARK: - Grep

/// One occurrence of a literal query in a page's rendered text, with the text around it.
///
/// Every field is page-authored — the query the caller sent is the only thing here that is not, and
/// it appears verbatim as ``match`` because a literal search matches the literal — so a result built
/// from this carries `provenance: pageContent`. A snippet is a locator, not prose: it is bounded so
/// that a page of prose around a common word cannot decide the size of the answer.
public struct EngineGrepMatch: Sendable, Equatable, Decodable {
    /// Up to ``EngineGrep/contextCharacterLimit`` characters of text **before** the match.
    public var before: String
    /// The matched text itself: the caller's query, as the page holds it.
    public var match: String
    /// Up to ``EngineGrep/contextCharacterLimit`` characters of text **after** the match.
    public var after: String

    public init(before: String, match: String, after: String) {
        self.before = before
        self.match = match
        self.after = after
    }
}

/// A literal search's answer: the bounded match list, and the whole document's count.
///
/// ### The three fields are three different facts
///
/// `matches` is what this call returned. `total` is how many occurrences the document **has**,
/// counted by the same single pass that collected `matches` — so a caller told "2 of 9" knows to ask
/// for more rather than concluding the page mentions the word twice. `isTruncated` is exactly
/// `matches.count < total`: one field says how many, the other says whether the list is a prefix, and
/// neither can disagree with the other because one is computed from the other.
///
/// ### Why the bounds are character counts and not a byte cap
///
/// The answer is JSON, and a JSON body cut to a byte budget is not JSON. So the bound is applied
/// where the page walks its own text: a match count the caller chose, plus a per-snippet character
/// bound, plus a body budget the script checks *before* it appends a match. `Decodable` and
/// deliberately **not** `Encodable`, exactly as ``EngineTable`` is: the page reports this to us, we
/// never send it back.
public struct EngineGrep: Sendable, Equatable, Decodable {
    /// How much text is returned either side of a match, in **characters**.
    ///
    /// 120 characters is about a line and a half of rendered prose: enough for a caller to see that
    /// the hit is the sentence it was looking for, and small enough that 50 of them are still a
    /// snippet list rather than a copy of the page. It is a character count rather than a byte count
    /// because the page's own `String.slice` counts characters, and a second unit here would only
    /// create a conversion that could cut a character in half.
    public static let contextCharacterLimit = 120

    /// The byte budget for the JSON body, enforced by the script **as it collects matches**.
    ///
    /// Sized to hold the largest list the tool can ask for — 50 matches of a 1 024-byte query with
    /// 120 characters of context either side — so the budget is a backstop against a pathological
    /// page rather than a limit an ordinary call meets. When it does bite, the script stops
    /// collecting but keeps counting, so `total` stays true and `is_truncated` says the list is a
    /// prefix.
    public static let bodyByteLimit = 131_072

    /// The occurrences this call returned, in document order, at most the caller's `maxMatches`.
    public var matches: [EngineGrepMatch]
    /// How many occurrences the document has — not how many were returned.
    public var total: Int
    /// Whether more occurrences exist than this call returned, because of the match bound or the
    /// body budget. Always `matches.count < total`.
    public var isTruncated: Bool

    public init(matches: [EngineGrepMatch] = [], total: Int = 0, isTruncated: Bool = false) {
        self.matches = matches
        self.total = total
        self.isTruncated = isTruncated
    }

    enum CodingKeys: String, CodingKey {
        case matches, total
        case isTruncated = "truncated"
    }

    /// Hand-written so a partial report cannot fail over an absent field: `total` falls back to the
    /// number of matches returned and `truncated` to `false`, which are the only values a report that
    /// omitted them can honestly be read as.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        matches = try container.decodeIfPresent([EngineGrepMatch].self, forKey: .matches) ?? []
        total = try container.decodeIfPresent(Int.self, forKey: .total) ?? matches.count
        isTruncated = try container.decodeIfPresent(Bool.self, forKey: .isTruncated) ?? (matches.count < total)
    }
}

/// One literal search's inputs: which document, what to look for, and how much to bring back.
///
/// A value rather than positional parameters, for the reason ``EngineElementQuery`` is one: every
/// caller sets these together, and a future axis should widen this type rather than add an overload
/// matrix to the seam. There is deliberately **no pattern flag**: the search is literal, and a flag
/// is how a regex engine would get in.
public struct EngineGrepQuery: Sendable, Equatable {
    /// The document to search; `nil` is the top document.
    public var frameID: String?
    /// The literal text to find. Never interpreted: no regex, no wildcard, no case folding.
    public var query: String
    /// How many matches to return. Bounded by the tool's schema; the script enforces it as written.
    public var maxMatches: Int
    /// The byte budget for the JSON body, enforced by the script as it collects matches.
    ///
    /// Defaulted to ``EngineGrep/bodyByteLimit`` and not exposed as a tool argument: the cap bounds
    /// *our* walk, not a caller's preference.
    public var maxBytes: Int

    public init(
        frameID: String? = nil,
        query: String,
        maxMatches: Int = 20,
        maxBytes: Int = EngineGrep.bodyByteLimit
    ) {
        self.frameID = frameID
        self.query = query
        self.maxMatches = maxMatches
        self.maxBytes = maxBytes
    }
}

/// The answer to a grep read.
///
/// `nil` from ``EngineTab/requestGrep(_:timeout:)`` is "the page did not answer". `.unsupported` is a
/// **capability** answer — this backend cannot search a page at all — and it is deliberately not the
/// same fact as a timeout, because one is repaired by trying again and the other by not asking.
public enum EngineGrepRead: Sendable, Equatable {
    case grep(EngineGrep)
    case unsupported
}

/// A page's report of one literal search, as the page sends it.
///
/// The transport is one string and the frame is ``EngineConsoleReport``, shared with the other
/// JSON-bodied reads: a sentinel that marks the report as ours, a nonce that ties it to the read, and
/// then the JSON body. There is no count in the frame and no cap applied here, for the reason recorded
/// on ``EngineElementHandlesReport``: the **script** enforces the bounds and reports `truncated` inside
/// the JSON, so the body is complete or it is nothing.
public struct EngineGrepReport: Sendable, Equatable {
    /// The marker the injected script prefixes its reports with.
    ///
    /// Distinct from every other sentinel — none is a prefix of another — so all the reads share one
    /// console channel without any mistaking another's traffic for its own.
    public static let sentinel = "__crab_grep__"

    /// The nonce the read minted, so a report can be matched to the read that asked for it.
    public var nonce: String
    /// The answer the page reported, which parsed in full or not at all.
    public var grep: EngineGrep

    public init(nonce: String, grep: EngineGrep) {
        self.nonce = nonce
        self.grep = grep
    }

    /// Parses one report, or `nil` for anything that is not one of ours.
    public static func parse(_ message: String) -> EngineGrepReport? {
        guard let frame = EngineConsoleReport.parse(message, sentinel: sentinel) else { return nil }
        return decode(frame)
    }

    /// Decodes the body of a frame that already matched ``sentinel``.
    public static func decode(_ frame: EngineConsoleReport) -> EngineGrepReport? {
        guard let data = frame.body.data(using: .utf8),
              let grep = try? JSONDecoder().decode(EngineGrep.self, from: data)
        else { return nil }
        return EngineGrepReport(nonce: frame.nonce, grep: grep)
    }
}
