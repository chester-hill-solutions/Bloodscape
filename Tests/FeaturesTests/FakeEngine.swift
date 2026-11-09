import AppKit
import EngineBridge
import Foundation

/// A fake engine, so `BrowserController`'s mutating path can be driven from a test.
///
/// There was no engine double anywhere in the repo, and `Features` had no test target at all, so
/// every controller operation — open, close, navigate, zoom — was checked by hand with
/// AppleScript. This is deliberately a *recorder*, not a simulator: it never renders, never loads,
/// and never reports that a navigation succeeded, because the thing under test is what the
/// controller *asks the engine to do*, not what the engine does back.
@MainActor
final class FakeEngine: EngineApplication {

    /// One profile request, kept in arrival order so a test can assert on what was asked for.
    struct ProfileRequest: Equatable {
        var name: String
        var incognito: Bool
    }

    private(set) var profileRequests: [ProfileRequest] = []

    /// Every tab the controller asked the engine to create, in creation order. The controller
    /// hands the tab back to its caller, but keeping them here lets a test reach the tab without
    /// having to catch the return value of every `makeTab` call site.
    private(set) var createdTabs: [FakeEngineTab] = []

    /// What each `makeTab` was asked for. The profile is the field that matters: whether a tab ends up
    /// in its *space's* profile or the default one is invisible everywhere else.
    struct TabRequest: Equatable {
        var profileID: EngineProfileID
        var initialURL: URL?
    }

    private(set) var tabRequests: [TabRequest] = []

    private(set) var didShutdown = false

    /// Constructible in one line, under `@MainActor` — which is the whole reason this exists.
    init() {}

    func makeProfile(name: String, incognito: Bool) -> EngineProfileID {
        profileRequests.append(ProfileRequest(name: name, incognito: incognito))
        return .mint()
    }

    func makeTab(
        in container: NSView,
        bounds: CGRect,
        profile: EngineProfileID,
        initialURL: URL?
    ) -> any EngineTab {
        tabRequests.append(TabRequest(profileID: profile, initialURL: initialURL))
        let tab = FakeEngineTab(profileID: profile, initialURL: initialURL)
        createdTabs.append(tab)
        return tab
    }

    func shutdown() { didShutdown = true }
}

/// A fake tab: records every call the controller makes, and lets a test set the state the engine
/// would otherwise report back.
@MainActor
final class FakeEngineTab: EngineTab {
    /// Set by a test that wants the acting verbs to enforce a viewport bound. `nil` is the default,
    /// which keeps the fake's older "cannot measure" behaviour.
    var viewportSize: EngineViewport?
    var cssViewportSize: EngineViewport?
    var pageDialogState: EnginePageDialogState? = .init(dialog: nil)
    private(set) var dialogResponses: [(String, Bool, String?)] = []
    var surfaceSlots: [EngineNativeSurface] = []
    private(set) var cancelledSurfaces: [String] = []
    var selectReport: EngineSelectOptionReport?
    var pointReport: EngineElementAtPointReport?
    /// Whether the fake accepts a wheel scroll, and what its document reports afterwards. The default
    /// `false`/`nil` models a backend that cannot deliver or cannot measure, which is why the older
    /// tests did not need to set them.
    var acceptsScroll = false
    var scrollPosition: EngineScrollPosition?
    private(set) var scrollDeltas: [EnginePoint] = []
    private(set) var requestedScrollPositionFrames: [String?] = []
    var beforeSelectResponse: (() -> Void)?
    private(set) var selectRequests: [(String?, EngineSelectOptionRequest)] = []

    func handlePageDialog(id: String, accept: Bool, promptText: String?) -> Bool {
        guard pageDialogState?.dialog?.id == id else { return false }
        pageDialogState?.dialog = nil
        dialogResponses.append((id, accept, promptText))
        delegate?.engineTab(self, didResolveDialog: id)
        return true
    }

    var nativeSurfaces: [EngineNativeSurface]? {
        var surfaces: [EngineNativeSurface] = []
        if let dialog = pageDialogState?.dialog { surfaces.append(EngineNativeSurface(dialog)) }
        return surfaces + surfaceSlots
    }

    func cancelNativeSurface(id: String) -> Bool {
        guard surfaceSlots.contains(where: { $0.id == id }) else { return false }
        surfaceSlots.removeAll { $0.id == id }
        cancelledSurfaces.append(id)
        delegate?.engineTab(self, didChangeSurfaces: nativeSurfaces ?? [])
        return true
    }
    func selectOption(frameID: String?, request: EngineSelectOptionRequest, timeout: Duration) async -> EngineSelectOptionReport? {
        selectRequests.append((frameID, request))
        beforeSelectResponse?()
        return selectReport
    }
    func elementAtPoint(cssPoint: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport? { pointReport }

    /// A recorded call.
    ///
    /// An enum with associated values rather than a string log, so a test can compare it with `==`
    /// and, when it fails, see the call that was *made* next to the one that was expected.
    enum Call: Equatable {
        case load(URL)
        case reload(ignoringCache: Bool)
        case stopLoading
        case goBack
        case goForward
        case setZoom(Double)
        case toggleDevTools
        case printPage
        case printToPDF(URL)
        case evaluateJavaScript(String)
        case find(String, forward: Bool, matchCase: Bool)
        case setMuted(Bool)
        case sendKey(EngineKeyEvent)
        case sendClick(EnginePoint, clickCount: Int)
        case close
    }

    let id = EngineTabID.mint()
    let profileID: EngineProfileID

    /// A `var`, and that is the point: a test stands in for the engine reporting a navigation by
    /// assigning here, so `BrowserController`'s delegate handling can be exercised without CEF.
    var state: EngineNavigationState
    var documentVersion: UInt64 = 0

    var delegate: (any EngineTabDelegate)?

    /// A real `NSView`, because the protocol asks for one and the controller may add it to a
    /// hierarchy. Plain, because the fake renders nothing.
    let view: NSView

    private(set) var calls: [Call] = []

    /// What this page reports when it is read, or `nil` for a page that never answers.
    ///
    /// `nil` is the default and models the timeout case, so a test sets it only when it means to
    /// exercise a read — a fake that answered by default would make "the read worked" untestable
    /// against "the read was never attempted".
    var pageText: String?
    var pageTextRead: (@MainActor () async -> EnginePageText?)?
    /// The console snapshot the fake returns. Default `nil` is "this backend keeps no buffer".
    var consoleLogResult: EngineConsoleLog?
    private(set) var consoleLogRequests: [(limit: Int, level: EngineConsoleLevel?)] = []

    func consoleLog(limit: Int, level: EngineConsoleLevel?) -> EngineConsoleLog? {
        consoleLogRequests.append((limit, level))
        return consoleLogResult
    }
    /// Whether this page burns the clock instead of answering, which is how the timeout path is
    /// exercised without waiting for a real 5-second budget.
    var stallsReads = false
    /// The byte budgets the controller asked for, in order, so a test can prove the *cap* reached the
    /// engine rather than being applied somewhere above it.
    private(set) var requestedPageTextBudgets: [Int] = []
    /// The byte offsets the controller asked for, in order — the cursor's counterpart of
    /// ``requestedPageTextBudgets``, proving the offset reached the engine rather than being dropped
    /// at the seam.
    private(set) var requestedPageTextOffsets: [Int] = []
    /// The generation this fake page reports. A test sets it to exercise the stale-token refusal.
    var pageTextGeneration = 0

    /// What this page reports when its *structure* is read, or `nil` for a page that never answers.
    ///
    /// `nil` by default for the same reason ``pageText`` is: a fake that answered by default would make
    /// "the distilled read worked" untestable against "the read was never attempted".
    var distilledDOM: EngineDistilledDOM?
    /// The node budgets the controller asked for, in order — the distilled read's counterpart of
    /// ``requestedPageTextBudgets``, proving the bound reached the engine.
    private(set) var requestedNodeBudgets: [Int] = []

    /// The fake's mute state, so a test can prove a toggle actually flipped it rather than only that
    /// the setter was called with *a* value. `false` by default, matching the seam's own default for a
    /// backend that cannot mute.
    var isMuted = false

    /// What the engine reports as the page's rendering scale, when a test stands in for a backend that
    /// can report one. `nil` by default, matching the protocol's "cannot report" answer.
    var zoomFactor: Double?

    init(profileID: EngineProfileID, initialURL: URL? = nil, view: NSView = NSView()) {
        self.profileID = profileID
        self.state = EngineNavigationState(url: initialURL)
        self.view = view
    }

    /// Reads the fake page, applying the cap **in bytes**, which is what the real engine does.
    ///
    /// Reproducing the decision here rather than returning the whole string matters: truncation is
    /// the engine's to decide, so a fake that never truncated would let the controller pass its own
    /// tests while the seam it depends on was never exercised. The slice arithmetic is the real
    /// `EnginePageTextReport.result`, not a second copy of it: only the page's encoder/decoder half
    /// is modelled here (boundary advance, longest valid prefix), so a change to the cursor rule has
    /// one implementation to move.
    func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async -> EnginePageText? {
        requestedPageTextBudgets.append(maxBytes)
        requestedPageTextOffsets.append(offset)
        if let frameID {
            guard let text = frameText[frameID] else { return nil }
            return Self.pageTextResult(
                source: text,
                offset: offset,
                expectedMutationGen: expectedMutationGen,
                maxBytes: maxBytes,
                generation: pageTextGeneration
            )
        }
        if let pageTextRead { return await pageTextRead() }
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        guard let pageText else { return nil }
        return Self.pageTextResult(
            source: pageText,
            offset: offset,
            expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes,
            generation: pageTextGeneration
        )
    }

    /// The page half of a paged read: UTF-8 encode once, advance a mid-character offset to the next
    /// boundary, take the budget plus one byte, and decode the longest complete prefix. The result
    /// arithmetic (`next_offset`, truncation, staleness) is `EnginePageTextReport.result`'s.
    private static func pageTextResult(
        source: String,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        generation: Int
    ) -> EnginePageText {
        let bytes = Array(source.utf8)
        let total = bytes.count
        var start = min(max(offset, 0), total)
        while start < total, (bytes[start] & 0xC0) == 0x80 { start += 1 }
        let end = min(total, start + maxBytes + 1)
        var sliceEnd = end
        while sliceEnd > start, String(bytes: bytes[start..<sliceEnd], encoding: .utf8) == nil {
            sliceEnd -= 1
        }
        let slice = String(decoding: bytes[start..<sliceEnd], as: UTF8.self)
        return EnginePageTextReport(
            nonce: "fake",
            totalBytes: total,
            offset: start,
            mutationGen: generation,
            text: slice
        ).result(maxBytes: maxBytes, expectedMutationGen: expectedMutationGen)
    }

    /// Reads the fake page's structure, applying no cap of its own.
    ///
    /// Unlike ``requestPageText(maxBytes:timeout:)``, the fake does **not** reproduce a truncation here,
    /// and that is deliberate: the real bound is applied by the page's script, which the fake cannot run,
    /// so the truncation a distilled read reports is the page's own word (`isTruncated` on the value the
    /// test set) rather than something the fake re-derives. Reproducing a cap here would test the fake
    /// rather than the seam.
    func requestDistilledDOM(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        requestedNodeBudgets.append(maxNodes)
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        return distilledDOM
    }

    /// What this page reports when its *addressable elements* are read, or `nil` for a page that never
    /// answers. `nil` by default for the same reason the two above are.
    var elementHandles: EngineElementHandles?
    /// The handle budgets the controller asked for, in order — the element read's counterpart of
    /// ``requestedNodeBudgets``, proving the bound reached the engine.
    private(set) var requestedHandleBudgets: [Int] = []

    /// Reads the fake page's addressable elements, reproducing no bound of its own.
    ///
    /// The real bound is applied by the page's script, which the fake cannot run, so the truncation a
    /// report carries is the page's own word (whatever the test set on ``elementHandles``) rather than
    /// something the fake re-derives — the same decision ``requestDistilledDOM(maxNodes:timeout:)`` made.
    /// A `.matching` query is `.unsupported` unless the test opted in, which models a backend that can
    /// read the interactive list but not a selector's matches without adding a flag to the seam.
    func requestElementHandles(
        _ query: EngineElementQuery,
        timeout: Duration
    ) async -> EngineElementRead? {
        requestedHandleBudgets.append(query.maxHandles)
        switch query.scope {
        case .interactive:
            requestedHandleScopes.append(nil)
        case .matching(let selector):
            requestedHandleScopes.append(selector)
            guard supportsScopedElementReads else { return .unsupported }
        }
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        if let frameID = query.frameID {
            guard let handles = frameHandles[frameID] else { return nil }
            return .handles(EngineElementHandles(
                elements: handles.elements.map { element in
                    var element = element
                    element.frameID = frameID
                    return element
                },
                isTruncated: handles.isTruncated,
                invalidSelector: handles.invalidSelector,
                // The viewport belongs to the report, not to a frame: the real read converts it with the
                // boxes, and a fake that dropped it would answer a frame-scoped read differently from the
                // engine for no reason a test could see.
                viewport: handles.viewport
            ))
        }
        guard let elementHandles else { return nil }
        return .handles(elementHandles)
    }

    /// Whether the fake models a backend that can enumerate a caller-supplied selector. Off by
    /// default, exactly as a real backend that has not implemented it; a test that exercises the
    /// scoped read turns it on.
    var supportsScopedElementReads = false
    /// The selector scopes the controller asked for, in order.
    private(set) var requestedHandleScopes: [String?] = []

    /// What this page reports when one table is read, or `nil` for a page that never answers.
    ///
    /// `nil` by default for the same reason the reads above are: a fake that answered by default would
    /// make "the table read worked" untestable against "the read was never attempted".
    var table: EngineTable?
    /// The queries the controller asked for, in order — the table read's counterpart of
    /// ``requestedHandleBudgets``, proving the offset, the limit and both selectors reached the engine.
    private(set) var requestedTableQueries: [EngineTableQuery] = []

    /// Reads the fake page's table, reproducing the engine's **paging** and nothing else.
    ///
    /// Paging is reproduced here on purpose, unlike the truncation the other reads leave to the page's
    /// script: `offset`/`limit`/`next_offset` are the contract this seam has to carry, and a fake that
    /// ignored them would let the controller pass its own paging test while never exercising the
    /// arithmetic. The byte budget and the same-`tbody` rule stay the script's — the fake cannot run
    /// them — so `isTruncated` here means "the window ended before the last row", which is the same
    /// answer the script gives when its row window is the reason it stopped.
    func requestTable(_ query: EngineTableQuery, timeout: Duration) async -> EngineTableRead? {
        requestedTableQueries.append(query)
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        if let frameID = query.frameID {
            guard let table = frameTables[frameID] else { return nil }
            return .table(Self.paged(table, by: query, frameID: frameID))
        }
        guard let table else { return nil }
        return .table(Self.paged(table, by: query, frameID: nil))
    }

    /// The rows one query's window covers, with the cursor the script would have reported.
    private static func paged(_ table: EngineTable, by query: EngineTableQuery, frameID: String?) -> EngineTable {
        let start = min(max(query.offset, 0), table.rows.count)
        let window = Array(table.rows[start...].prefix(query.limit))
        let next = start + window.count
        let handles = table.rowHandles.count >= next
            ? table.rowHandles[start..<next].map { EngineTable.RowHandle(handle: $0.handle, frameID: frameID) }
            : []
        return EngineTable(
            status: table.status,
            headers: table.headers,
            rows: window,
            rowCount: table.rows.count,
            nextOffset: next,
            mutationGen: table.mutationGen,
            isTruncated: next < table.rows.count,
            rowHandles: handles
        )
    }

    /// Tables reported by each non-main frame, keyed by frame id — the table read's counterpart of
    /// ``frameHandles``.
    var frameTables: [String: EngineTable] = [:]

    /// What this page answers a literal search with, or `nil` for a page that never answers.
    ///
    /// `nil` by default for the same reason the other reads are: a fake that answered by default would
    /// make "the search worked" untestable against "the search was never attempted". The search itself
    /// is the page script's — a fake cannot run it — so the value here is whatever a test wants the
    /// page to have said, and the recorded queries prove what was asked for.
    var grep: EngineGrep?
    /// Whether the fake models a backend that cannot search a page at all. Off by default, exactly as a
    /// real backend that has not implemented the read; a test that exercises `.unsupported` turns it on.
    var grepUnsupported = false
    /// The queries the controller asked for, in order — the grep read's counterpart of
    /// ``requestedTableQueries``, proving the frame, the literal and the bound all reached the engine.
    private(set) var requestedGrepQueries: [EngineGrepQuery] = []

    func requestGrep(_ query: EngineGrepQuery, timeout: Duration) async -> EngineGrepRead? {
        requestedGrepQueries.append(query)
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        if grepUnsupported { return .unsupported }
        guard let grep else { return nil }
        return .grep(grep)
    }

    /// The frame tree this page reports, or `nil` when the fake models a backend that cannot
    /// enumerate frames. The main frame is included by the caller when it matters.
    var frames: [EngineFrame]?
    /// Text reported by each non-main frame, keyed by frame id.
    var frameText: [String: String] = [:]
    /// Handles reported by each non-main frame, keyed by frame id.
    var frameHandles: [String: EngineElementHandles] = [:]

    /// What this page reports when one form field is read, or `nil` for a page that never answers.
    var fieldReport: EngineFieldReport?
    /// Per-selector reports, for a fixture with several fields. A selector absent here falls back to
    /// `fieldReport`.
    var fieldReports: [String: EngineFieldReport] = [:]
    /// Per-selector write reports, for the same reason.
    var fieldWriteReports: [String: EngineFieldWriteReport] = [:]

    /// What this page reports after a field write, or `nil` for a page that never answers.
    var fieldWriteReport: EngineFieldWriteReport?
    /// The selectors the controller asked about, in order.
    private(set) var requestedFieldSelectors: [String] = []
    /// The `(selector, value)` pairs the controller asked to write, in order.
    private(set) var requestedFieldWrites: [(selector: String, value: String)] = []
    /// What this page reports after a checkbox write, or `nil` for a page that never answers.
    var checkReport: EngineFieldWriteReport?
    /// The checkbox writes the controller asked for, in order.
    private(set) var checkRequests: [(frameID: String?, selector: String, checked: Bool)] = []

    func requestField(selector: String, timeout: Duration) async -> EngineFieldReport? {
        requestedFieldSelectors.append(selector)
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        return fieldReports[selector] ?? fieldReport
    }

    func setChecked(
        frameID: String?, selector: String, checked: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport? {
        checkRequests.append((frameID, selector, checked))
        return checkReport
    }

    /// The `(selector, commit)` pairs the controller asked to write, so a test can prove the blur
    /// request reached the engine rather than being dropped on the way.
    private(set) var requestedFieldCommits: [(selector: String, commit: Bool)] = []

    func setField(
        frameID: String?, selector: String, value: String, commit: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport? {
        guard frameID == nil else { return nil }
        requestedFieldCommits.append((selector, commit))
        return await setField(selector: selector, value: value, timeout: timeout)
    }

    func setField(selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport? {
        requestedFieldWrites.append((selector, value))
        if stallsReads {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let report = fieldWriteReports[selector] ?? fieldWriteReport
        if report?.status == .written, var field = fieldReports[selector] {
            field.value = value
            field.valueLength = value.utf8.count
            field.isTruncated = false
            fieldReports[selector] = field
        }
        return report
    }

    func requestFrames() -> [EngineFrame]? { frames }

    func frameOffset(frameID: String, timeout: Duration) async -> EnginePoint? {
        guard let frames, frames.contains(where: { $0.id == frameID }) else { return nil }
        return EnginePoint(x: 0, y: 0)
    }

    /// What this page returns for a capture. `nil` models a tab with no pixels.
    var pageCapture: EnginePageCapture?
    private(set) var requestedFullPageCaptures: [Bool] = []

    func capturePNG(fullPage: Bool, timeout: Duration) async -> EnginePageCapture? {
        requestedFullPageCaptures.append(fullPage)
        return pageCapture
    }

    func requestElementBox(frameID: String?, handle: String, timeout: Duration) async -> EngineElementBoxReport? {
        guard frameID != nil else {
            return await requestElementBox(handle: handle, timeout: timeout)
        }
        requestedElementBoxHandles.append(handle)
        guard let slot = elementBoxSlots.first else { return nil }
        if elementBoxSlots.count > 1 { elementBoxSlots.removeFirst() }
        return EngineElementBoxReport(nonce: "frame", slot: slot)
    }

    /// The slots this page returns from `requestElementBox`, in order.    ///
    /// An empty list is "the page never answers" — the timeout path, the same default the reads have. A slot
    /// with `found == false` models a handle the page no longer carries. When the list has more than one
    /// entry it is consumed as calls arrive and the **last one repeats**, which is what lets a test move the
    /// box between two re-derivations and prove the second is the one the click used.
    var elementBoxSlots: [EngineElementBoxSlot] = []
    var beforeElementBoxResponse: (() -> Void)?
    /// The handles the controller asked to re-derive, in order — the element read's counterpart of
    /// ``requestedHandleBudgets``, proving the re-derivation actually happened and for which handle.
    private(set) var requestedElementBoxHandles: [String] = []

    /// Re-derives the fake page's box for one handle.
    ///
    /// The re-derivation is the point of the seam, so the fake models it as a *fresh* answer each call rather
    /// than a cached box: a test that never changed the value would not exercise the difference between the
    /// box a read returned and the box at action time.
    func requestElementBox(handle: String, timeout: Duration) async -> EngineElementBoxReport? {
        requestedElementBoxHandles.append(handle)
        beforeElementBoxResponse?()
        // An empty list means the page never answers — the timeout path — and it is modelled *without*
        // sleeping, because the controller owns its own multi-second budget and a test that honoured it
        // literally would idle for five seconds to prove nothing the empty answer does not.
        guard !elementBoxSlots.isEmpty else { return nil }
        let slot = elementBoxSlots.count == 1 ? elementBoxSlots[0] : elementBoxSlots.removeFirst()
        return EngineElementBoxReport(nonce: "fake-box", slot: slot)
    }

    func scroll(by delta: EnginePoint) -> Bool {
        scrollDeltas.append(delta)
        return acceptsScroll
    }

    func requestScrollPosition(timeout: Duration) async -> EngineScrollPosition? {
        requestedScrollPositionFrames.append(nil)
        return scrollPosition
    }

    func requestScrollPosition(frameID: String?, timeout: Duration) async -> EngineScrollPosition? {
        requestedScrollPositionFrames.append(frameID)
        return scrollPosition
    }

    /// What this page reports for each selector probe, in order; the last one repeats.
    ///
    /// An empty list is "the page never answers a probe" — the `pageAnswered == false` path — modelled
    /// without sleeping, the same choice ``requestElementBox(handle:timeout:)`` makes. A list lets a test
    /// model an element that *appears*: two "not found" probes then a "found" one, in probe order.
    var selectorMatches: [EngineSelectorMatch] = []
    /// The selectors the controller probed, in order, so a test can prove the *caller's* selector reached
    /// the engine rather than some normalised form of it.
    private(set) var requestedSelectors: [String] = []
    var beforeSelectorResponse: (() -> Void)?

    func requestSelectorMatch(selector: String, timeout: Duration) async -> EngineSelectorMatchReport? {
        requestedSelectors.append(selector)
        beforeSelectorResponse?()
        guard !selectorMatches.isEmpty else { return nil }
        let match = selectorMatches.count == 1 ? selectorMatches[0] : selectorMatches.removeFirst()
        return EngineSelectorMatchReport(nonce: "fake-selector", match: match)
    }

    func load(_ url: URL) { calls.append(.load(url)) }
    func reload(ignoringCache: Bool) { calls.append(.reload(ignoringCache: ignoringCache)) }
    func stopLoading() { calls.append(.stopLoading) }
    func goBack() { calls.append(.goBack) }
    func goForward() { calls.append(.goForward) }
    func setZoom(_ level: Double) { calls.append(.setZoom(level)) }
    func toggleDevTools() { calls.append(.toggleDevTools) }
    func printPage() { calls.append(.printPage) }

    /// What the fake reports for a PDF write. A test sets it to `false` to exercise the failure
    /// message; the default is success so the happy path stays one line.
    var printToPDFResult = true

    func printToPDF(to url: URL) async -> Bool {
        calls.append(.printToPDF(url))
        return printToPDFResult
    }

    func evaluateJavaScript(_ script: String) { calls.append(.evaluateJavaScript(script)) }
    func find(_ text: String, forward: Bool, matchCase: Bool) {
        calls.append(.find(text, forward: forward, matchCase: matchCase))
    }
    func setMuted(_ muted: Bool) {
        isMuted = muted
        calls.append(.setMuted(muted))
    }
    func sendKey(_ event: EngineKeyEvent) { calls.append(.sendKey(event)) }
    /// A click effect, for a fixture whose button changes its own fields. The point identifies the
    /// button; the closure updates the fake's reports so a later read sees the page's result.
    var onClick: ((EnginePoint) -> Void)?

    func sendClick(at point: EnginePoint, clickCount: Int) {
        calls.append(.sendClick(point, clickCount: clickCount))
        onClick?(point)
    }
    private(set) var endedProgrammaticInputCount = 0
    var programmaticInputReadiness: (@MainActor () async -> Bool)?
    func beginProgrammaticInput(timeout: Duration) async -> Bool {
        await programmaticInputReadiness?() ?? true
    }
    func endProgrammaticInput() { endedProgrammaticInputCount += 1 }
    func close() { calls.append(.close) }
}
