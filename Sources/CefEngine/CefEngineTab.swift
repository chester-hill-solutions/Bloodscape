import AppKit
import CefKit
import EngineBridge

/// The CEF-backed `EngineTab`.
///
/// This type is the whole reason the seam exists: it is where `CefBrowser` meets the product,
/// and it is the only thing that has to change if the engine is ever swapped for another
/// (`ARCHITECTURE.md` §1). Everything it exposes is expressed in `EngineBridge` terms.
@MainActor
final class CefEngineTab: EngineTab {
    let id: EngineTabID
    let profileID: EngineProfileID
    weak var delegate: (any EngineTabDelegate)?

    private let browser: CefBrowser
    /// A dedicated, stable CEF parent, movable between background and visible hosts. Keeping the
    /// native child under this parent preserves CEF's parent pointer and pending async creation.
    private let container: CefTabContainerView
    private(set) var state: EngineNavigationState
    private(set) var documentVersion: UInt64 = 0
    private var askAgentContextMenu = CefAskAgentContextMenu()
    private var askAgentContextMenuDocument: UInt64?
    private var programmaticInput: CefProgrammaticInputSession?
    /// The page's own console, bounded and cleared with its document. Ours only: sentinel-framed
    /// reports are the engine's traffic and are never stored.
    private var consoleBuffer = CefConsoleBuffer()
    private let pageDialogs = CefPageDialogSession()
    private let authSession = CefAuthSession()
    private let fileDialogSession = CefFileDialogSession()
    private var nativeInterruptions: [String: @MainActor () -> Void] = [:]
    private var programmaticInputGeneration: UInt64 = 0
    private var viewportCoordinates: CefViewportCoordinates? {
        CefViewportCoordinates(zoomLevel: browser.zoomLevel)
    }

    /// Full-page captures change the device metrics, so two of them must not interleave on one tab.
    /// This is a small async mutex; the capture itself runs on the main actor and yields while CEF
    /// answers, which is exactly the window a second call could otherwise enter.
    private var captureBusy = false
    private var captureWaiters: [CheckedContinuation<Void, Never>] = []

    /// The whole tab subtree moves together, including a native child created after adoption.
    var view: NSView { container }

    init(
        container parentView: NSView,
        bounds: CGRect,
        profile: CefProfile?,
        profileID: EngineProfileID,
        initialURL: URL
    ) {
        self.id = .mint()
        self.profileID = profileID
        let container = CefTabContainerView(frame: bounds)
        parentView.addSubview(container)
        self.container = container
        self.state = EngineNavigationState(url: initialURL, isLoading: true)

        var options = CefBrowserOptions()
        options.profile = profile

        // CEF requires its parent to already be in a window. The caller's host guarantees that;
        // the dedicated child lets one tab move without moving other background browsers.
        let browser = CefBrowser.createBrowser(
            parentView: container,
            bounds: container.bounds,
            url: initialURL,
            options: options,
            delegate: nil
        )
        self.browser = browser
        browser.delegate = self
        container.windowChanged = { [weak self] window in
            self?.pageDialogs.attach(to: window)
            self?.authSession.attach(to: window)
            self?.fileDialogSession.attach(to: window)
        }
        authSession.onChange = { [weak self] in self?.surfacesDidChange() }
        fileDialogSession.onChange = { [weak self] in self?.surfacesDidChange() }
    }

    // MARK: EngineTab

    var pageDialogState: EnginePageDialogState? { .init(dialog: pageDialogs.pending) }

    /// Dialogs first, then the person-owned surfaces: a dialog is the thing the agent can answer,
    /// and it should not be buried under a picker the person has to handle anyway.
    var nativeSurfaces: [EngineNativeSurface]? {
        var surfaces: [EngineNativeSurface] = []
        if let dialog = pageDialogs.pending { surfaces.append(EngineNativeSurface(dialog)) }
        if let surface = authSession.pending { surfaces.append(surface) }
        if let surface = fileDialogSession.pending { surfaces.append(surface) }
        return surfaces
    }

    func handlePageDialog(id: String, accept: Bool, promptText: String?) -> Bool {
        let resolved = pageDialogs.resolve(id: id, accept: accept, promptText: promptText)
        if resolved { surfacesDidChange() }
        return resolved
    }

    func cancelNativeSurface(id: String) -> Bool {
        if authSession.cancel(id: id) { return true }
        if fileDialogSession.cancel(id: id) { return true }
        return false
    }

    /// Tells the person UI and the agent status that the pending set changed. Called for every
    /// path that adds or removes a surface, not only for the engine-owned ones, so a stale list is
    /// never rendered.
    private func surfacesDidChange() {
        delegate?.engineTab(self, didChangeSurfaces: nativeSurfaces ?? [])
    }

    func load(_ url: URL) { endProgrammaticInput(); browser.load(url) }
    func reload(ignoringCache: Bool) { endProgrammaticInput(); browser.reload(ignoreCache: ignoringCache) }
    func stopLoading() { browser.stopLoading() }
    func goBack() { endProgrammaticInput(); browser.goBack() }
    func goForward() { endProgrammaticInput(); browser.goForward() }
    func setZoom(_ level: Double) { browser.zoomLevel = level }
    var zoomFactor: Double? { viewportCoordinates?.scale }
    func toggleDevTools() { browser.toggleDevTools() }
    func evaluateJavaScript(_ script: String) { browser.executeJavaScript(script) }

    /// Runs a fixed script in one frame, or in the top document when `frameID` is nil.
    ///
    /// A stale id is a refusal (`false`) rather than a fallback to the top frame: a read that silently
    /// described the wrong document would be worse than one that said the frame is gone.
    private func evaluateJavaScript(_ script: String, frameID: String?) {
        guard let frameID else {
            browser.executeJavaScript(script)
            return
        }
        _ = browser.executeJavaScript(script, inFrame: frameID)
    }

    func printPage() {
        endProgrammaticInput()
        browser.printPage()
    }

    func printToPDF(to url: URL) async -> Bool {
        endProgrammaticInput()
        return await withCheckedContinuation { continuation in
            browser.printToPDF(to: url) { ok in
                continuation.resume(returning: ok)
            }
        }
    }

    /// Finds in the page through the kit's own find verb, which is fire-and-forget: the kit exposes no
    /// match callback, so this can only *ask* and never answer — see
    /// ``EngineTab/find(_:forward:matchCase:)`` for what that means for the UI.
    func find(_ text: String, forward: Bool, matchCase: Bool) {
        browser.find(text, forward: forward, matchCase: matchCase)
    }

    /// Whether CEF currently has this page's audio muted, read straight off the browser.
    ///
    /// Deliberately nothing more: the value is never mirrored into the model, because the engine owns
    /// it — see `BrowserController.toggleMute(itemID:)` for why copying it into the workspace would be
    /// a claim the model cannot keep.
    var isMuted: Bool { browser.isAudioMuted }
    func setMuted(_ muted: Bool) { browser.isAudioMuted = muted }

    /// The page's own rendered text, by asking the page to report it.
    ///
    /// The direction is inverted on purpose, and it is worth stating plainly: `executeJavaScript`
    /// cannot return a value across this seam, so this evaluates a script that *pushes* the text back
    /// through the JS bridge and then waits for it. Everything else about the read — the nonce that
    /// identifies the answer, the cursor, the cap, the timeout — belongs to ``CefPageTextRelay``.
    ///
    /// The cursor form is the only implementation; the seam's shorter forms are thin wrappers that
    /// pass `offset: 0, expectedMutationGen: nil`, so there is one place where an offset is handed to
    /// the page and one place to change if the cursor moves again.
    func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        timeout: Duration
    ) async -> EnginePageText? {
        await requestPageText(
            frameID: frameID,
            offset: offset,
            expectedMutationGen: expectedMutationGen,
            maxBytes: maxBytes,
            includeOptionLists: false,
            timeout: timeout
        )
    }

    /// The read with the option-list policy made explicit. `includeOptionLists == false` collapses a
    /// `<select>` with more than ``CefInjectedScripts/optionListCollapseThreshold`` options to one
    /// summary line; the DOM is not changed, only the text this read returns.
    func requestPageText(
        frameID: String?,
        offset: Int,
        expectedMutationGen: Int?,
        maxBytes: Int,
        includeOptionLists: Bool,
        timeout: Duration
    ) async -> EnginePageText? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        // Checked *before* the relay is told to expect anything, so this early return cannot leave an
        // entry behind that nothing will ever wait on.
        guard maxBytes > 0 else {
            return EnginePageText(text: "", isTruncated: false, offset: offset, nextOffset: offset)
        }

        let nonce = UUID().uuidString
        CefPageTextRelay.shared.expect(
            nonce, expectedMutationGen: expectedMutationGen, maxBytes: maxBytes, from: id
        )
        // Fire-and-forget: the answer does not come back through this call. It arrives at the bridge.
        evaluateJavaScript(
            CefInjectedScripts.reportScript(
                nonce: nonce, offset: offset, maxBytes: maxBytes,
                expectedMutationGen: expectedMutationGen, includeOptionLists: includeOptionLists
            ),
            frameID: frameID
        )
        return await CefPageTextRelay.shared.wait(for: nonce, timeout: timeout)
    }


    /// The page's own structure, by asking the page to report it.
    ///
    /// The same inverted direction as ``requestPageText(maxBytes:timeout:)`` and for the same reason —
    /// `executeJavaScript` cannot return a value across this seam, so the page *pushes* its report back
    /// through the console channel and this waits for it. Everything about the exchange that is not the
    /// script — the nonce, the timeout, the entry that a late report must not find — belongs to
    /// ``CefDistilledDOMRelay``.
    func requestDistilledDOM(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        await requestDistilledDOM(frameID: nil, maxNodes: maxNodes, timeout: timeout)
    }

    func requestDistilledDOM(frameID: String?, maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        // Checked *before* the relay is told to expect anything, so this early return cannot leave an
        // entry behind that nothing will ever wait on. A zero bound is a caller that asked for nothing,
        // and it gets exactly that.
        guard maxNodes > 0 else {
            return EngineDistilledDOM(
                title: "", lang: nil, url: nil, headings: [], links: [], nodeCount: 0, isTruncated: false
            )
        }

        let nonce = UUID().uuidString
        CefDistilledDOMRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(CefInjectedScripts.distilledDOMScript(nonce: nonce, maxNodes: maxNodes), frameID: frameID)
        return await CefDistilledDOMRelay.shared.wait(for: nonce, timeout: timeout)
    }

    /// A bounded outline of the top document, over the same channel and with the same bound rule as the
    /// distilled read. Only the script differs: it walks elements instead of collecting headings, and it
    /// reports the attributes a caller needs to build a selector.
    func requestDOMOutline(maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        await requestDOMOutline(frameID: nil, maxNodes: maxNodes, timeout: timeout)
    }

    func requestDOMOutline(frameID: String?, maxNodes: Int, timeout: Duration) async -> EngineDistilledDOM? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        guard maxNodes > 0 else {
            return EngineDistilledDOM(
                title: "", lang: nil, url: nil, headings: [], links: [], outline: [],
                nodeCount: 0, isTruncated: false
            )
        }
        let nonce = UUID().uuidString
        CefDistilledDOMRelay.shared.expect(nonce, from: id)
        evaluateJavaScript(CefInjectedScripts.domOutlineScript(nonce: nonce, maxNodes: maxNodes), frameID: frameID)
        return await CefDistilledDOMRelay.shared.wait(for: nonce, timeout: timeout)
    }


    /// The page's own addressable elements, by asking the page to report them.
    ///
    /// The same inverted direction as ``requestDistilledDOM(maxNodes:timeout:)`` and for the same reason —
    /// `executeJavaScript` cannot return a value across this seam, so the page *pushes* its report back
    /// through the console channel and this waits for it. Everything about the exchange that is not the
    /// script — the nonce, the timeout, the entry a late report must not find — belongs to
    /// ``CefElementHandlesRelay``.
    func consoleLog(limit: Int, level: EngineConsoleLevel?) -> EngineConsoleLog? {
        consoleBuffer.snapshot(limit: limit, level: level)
    }

    static func consoleLevel(_ severity: CefLogSeverity) -> EngineConsoleLevel {
        switch severity {
        case .warning: .warning
        case .error, .fatal: .error
        case .info: .info
        case .default, .verbose, .debug, .disable: .debug
        }
    }

    func requestElementHandles(
        _ query: EngineElementQuery,
        timeout: Duration
    ) async -> EngineElementRead? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        // Checked *before* the relay is told to expect anything, so this early return cannot leave an
        // entry behind that nothing will ever wait on. A zero bound is a caller that asked for nothing,
        // and it gets exactly that.
        guard query.maxHandles > 0 else {
            return .handles(EngineElementHandles(elements: [], isTruncated: false))
        }

        let scopeSelector: String?
        switch query.scope {
        case .interactive: scopeSelector = nil
        case .matching(let selector): scopeSelector = selector
        }

        let nonce = UUID().uuidString
        CefElementHandlesRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(
            CefInjectedScripts.elementHandlesScript(
                nonce: nonce, maxHandles: query.maxHandles, scopeSelector: scopeSelector
            ),
            frameID: query.frameID
        )
        guard let handles = await CefElementHandlesRelay.shared.wait(for: nonce, timeout: timeout) else {
            return nil
        }
        // Stamp the frame on every element so a later click can re-enter the document that owns the
        // handle. The script cannot know CEF's frame id; the engine can.
        guard let frameID = query.frameID else { return .handles(handles) }
        return .handles(EngineElementHandles(
            elements: handles.elements.map { element in
                var element = element
                element.frameID = frameID
                return element
            },
            isTruncated: handles.isTruncated,
            invalidSelector: handles.invalidSelector
        ))
    }

    /// One table's data rows, by asking the page to report them.
    ///
    /// The same inverted direction as the reads above — the page *pushes* its report back through the
    /// console channel and this waits for it — and the same bounding rule: the script stops walking at
    /// `query.limit` rows or `query.maxBytes` of JSON and says so, because a JSON body cut in transit is
    /// not JSON. Everything about the exchange that is not the script — the nonce, the timeout, the entry
    /// a late report must not find — belongs to ``CefTableRelay``.
    ///
    /// A zero limit is a caller that asked for nothing and gets exactly that, checked *before* the relay
    /// is told to expect anything so this early return cannot leave an entry nothing will wait on.
    func requestTable(_ query: EngineTableQuery, timeout: Duration) async -> EngineTableRead? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        guard query.limit > 0 else {
            return .table(EngineTable(headers: [], rows: [], rowCount: 0, nextOffset: 0))
        }

        let nonce = UUID().uuidString
        CefTableRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(CefInjectedScripts.tableScript(nonce: nonce, query: query), frameID: query.frameID)
        guard let table = await CefTableRelay.shared.wait(for: nonce, timeout: timeout) else {
            return nil
        }
        // Stamp the frame on every row handle, exactly as `requestElementHandles` stamps element
        // handles: the script cannot know CEF's frame id, and a handle without it makes a click
        // re-enter the top document instead of the frame the row lives in.
        guard let frameID = query.frameID, !table.rowHandles.isEmpty else { return .table(table) }
        var stamped = table
        stamped.rowHandles = table.rowHandles.map { row in
            var row = row
            row.frameID = frameID
            return row
        }
        return .table(stamped)
    }

    /// A literal search of one document's rendered text, by asking the page to search itself.
    ///
    /// The same inverted direction as the reads above — the page *pushes* its report back through the
    /// console channel and this waits for it — and the same bounding rule: the script stops collecting
    /// at `query.maxMatches` or at the body budget and says so, because a JSON body cut in transit is
    /// not JSON. It is the read that makes a large page searchable *without* returning it: the search
    /// runs where the text already is.
    ///
    /// A zero match bound is a caller that asked for nothing and gets exactly that, checked *before*
    /// the relay is told to expect anything so this early return cannot leave an entry nothing will
    /// wait on. An empty query is refused the same way: it would match at every position.
    func requestGrep(_ query: EngineGrepQuery, timeout: Duration) async -> EngineGrepRead? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        guard query.maxMatches > 0, !query.query.isEmpty else {
            return .grep(EngineGrep(matches: [], total: 0, isTruncated: false))
        }

        let nonce = UUID().uuidString
        CefGrepRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(CefInjectedScripts.grepPageScript(nonce: nonce, query: query), frameID: query.frameID)
        guard let grep = await CefGrepRelay.shared.wait(for: nonce, timeout: timeout) else { return nil }
        return .grep(grep)
    }

    /// One element's current box, by asking the page to measure it.
    ///
    /// The same inverted direction as the reads above — the page *pushes* its answer back through the
    /// console channel and this waits — and the one exchange whose answer is itself an *absence* when the
    /// handle no longer addresses anything. That is why the seam returns a *report* and not the value:
    /// `nil` here means the page never answered (the read timed out), while a report with a
    /// `found == false` slot means the page answered, and the answer was "no such element".
    func requestElementBox(handle: String, timeout: Duration) async -> EngineElementBoxReport? {
        await requestElementBox(frameID: nil, handle: handle, timeout: timeout)
    }

    func requestElementBox(frameID: String?, handle: String, timeout: Duration) async -> EngineElementBoxReport? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefElementBoxRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(CefInjectedScripts.elementBoxScript(nonce: nonce, handle: handle), frameID: frameID)
        guard let slot = await CefElementBoxRelay.shared.wait(for: nonce, timeout: timeout) else { return nil }
        return EngineElementBoxReport(nonce: nonce, slot: slot)
    }

    func requestScrollPosition(timeout: Duration) async -> EngineScrollPosition? {
        await requestScrollPosition(frameID: nil, timeout: timeout)
    }

    func requestScrollPosition(frameID: String?, timeout: Duration) async -> EngineScrollPosition? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefScrollPositionRelay.shared.expect(nonce, from: id)
        // Fire-and-forget, like the other reads: the answer arrives at the console callback.
        evaluateJavaScript(CefInjectedScripts.scrollPositionScript(nonce: nonce), frameID: frameID)
        return await CefScrollPositionRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func requestElementAtPoint(_ point: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport? {
        guard point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0,
              let timeout = await readyReadBudget(timeout),
              let coordinates = viewportCoordinates else { return nil }
        let nonce = UUID().uuidString
        CefElementAtPointRelay.shared.expect(nonce, from: id)
        evaluateJavaScript(CefInjectedScripts.elementAtPointScript(nonce: nonce, point: coordinates.cssPoint(fromNative: point)))
        return await CefElementAtPointRelay.shared.wait(for: nonce, timeout: timeout)
    }

    /// What `document.querySelector` matches right now, by asking the page to look.
    ///
    /// The same inverted direction as the reads above — the page *pushes* its report back through the
    /// console channel and this waits for it — and the one read **built to be polled**: a caller waiting
    /// for an element to appear calls this repeatedly, one nonce per probe, and `timeout` bounds a single
    /// probe rather than the whole wait. The budget across probes belongs to the caller, which is why this
    /// method has no opinion about it.
    ///
    /// `nil` here is "the page did not answer this probe", which a wait reports as `pageAnswered == false`
    /// — never as "the selector matched nothing", because the two are different facts with different
    /// repairs.
    func requestSelectorMatch(selector: String, timeout: Duration) async -> EngineSelectorMatchReport? {
        await requestSelectorMatch(frameID: nil, selector: selector, timeout: timeout)
    }

    func requestSelectorMatch(frameID: String?, selector: String, timeout: Duration) async -> EngineSelectorMatchReport? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefSelectorMatchRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(CefInjectedScripts.selectorMatchScript(nonce: nonce, selector: selector), frameID: frameID)
        return await CefSelectorMatchRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func requestField(selector: String, timeout: Duration) async -> EngineFieldReport? {
        await requestField(frameID: nil, selector: selector, timeout: timeout)
    }

    func requestField(frameID: String?, selector: String, timeout: Duration) async -> EngineFieldReport? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefFieldRelay.shared.expect(nonce, from: id)
        evaluateJavaScript(CefInjectedScripts.fieldReadScript(nonce: nonce, selector: selector), frameID: frameID)
        return await CefFieldRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func setField(selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport? {
        await setField(frameID: nil, selector: selector, value: value, timeout: timeout)
    }

    func selectOption(frameID: String?, request: EngineSelectOptionRequest, timeout: Duration) async -> EngineSelectOptionReport? {
        let generation = programmaticInputGeneration
        guard let timeout = await readyReadBudget(timeout), generation == programmaticInputGeneration,
              !Task.isCancelled, pageDialogs.pending == nil else { return nil }
        let nonce = UUID().uuidString
        CefSelectOptionRelay.shared.expect(nonce, from: id)
        nativeInterruptions[nonce] = { CefSelectOptionRelay.shared.abandon(nonce) }
        defer { nativeInterruptions[nonce] = nil }
        evaluateJavaScript(Self.selectOptionScript(nonce: nonce, request: request), frameID: frameID)
        return await CefSelectOptionRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func setField(frameID: String?, selector: String, value: String, timeout: Duration) async -> EngineFieldWriteReport? {
        await setField(
            frameID: frameID, selector: selector, value: value, commit: false, timeout: timeout
        )
    }

    func setField(
        frameID: String?, selector: String, value: String, commit: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefFieldWriteRelay.shared.expect(nonce, from: id)
        nativeInterruptions[nonce] = { CefFieldWriteRelay.shared.abandon(nonce) }
        defer { nativeInterruptions[nonce] = nil }
        evaluateJavaScript(
            CefInjectedScripts.fieldWriteScript(
                nonce: nonce, selector: selector, value: value, commit: commit
            ),
            frameID: frameID
        )
        return await CefFieldWriteRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func setChecked(
        frameID: String?, selector: String, checked: Bool, timeout: Duration
    ) async -> EngineFieldWriteReport? {
        guard let timeout = await readyReadBudget(timeout), !Task.isCancelled else { return nil }
        let nonce = UUID().uuidString
        CefFieldWriteRelay.shared.expect(nonce, from: id)
        nativeInterruptions[nonce] = { CefFieldWriteRelay.shared.abandon(nonce) }
        defer { nativeInterruptions[nonce] = nil }
        evaluateJavaScript(
            CefInjectedScripts.checkFieldScript(nonce: nonce, selector: selector, checked: checked),
            frameID: frameID
        )
        return await CefFieldWriteRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func uploadFile(
        frameID: String?, selector: String, fileName: String, mimeType: String,
        data: Data, timeout: Duration
    ) async -> EngineFieldWriteReport? {
        guard let timeout = await readyReadBudget(timeout), !Task.isCancelled else { return nil }
        let nonce = UUID().uuidString
        CefFieldWriteRelay.shared.expect(nonce, from: id)
        nativeInterruptions[nonce] = { CefFieldWriteRelay.shared.abandon(nonce) }
        defer { nativeInterruptions[nonce] = nil }
        evaluateJavaScript(
            CefInjectedScripts.fileUploadScript(
                nonce: nonce, selector: selector, fileName: fileName,
                mimeType: mimeType, base64: data.base64EncodedString()
            ),
            frameID: frameID
        )
        return await CefFieldWriteRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func requestFrames() -> [EngineFrame]? {
        browser.frames().map { frame in
            EngineFrame(
                id: frame.identifier,
                parentID: frame.parentIdentifier,
                name: frame.name,
                url: frame.url,
                isMain: frame.isMain
            )
        }
    }

    func frameOffset(frameID: String, timeout: Duration) async -> EnginePoint? {
        await frameOffset(frameID: frameID, timeout: timeout, depth: 0)
    }

    private func frameOffset(frameID: String, timeout: Duration, depth: Int) async -> EnginePoint? {
        guard depth < 16, let frames = requestFrames(),
              let target = frames.first(where: { $0.id == frameID }) else { return nil }
        if target.isMain { return EnginePoint(x: 0, y: 0) }
        guard let parentID = target.parentID,
              let parentOffset = await frameOffset(frameID: parentID, timeout: timeout, depth: depth + 1),
              let timeout = await readyReadBudget(timeout) else { return nil }

        let nonce = UUID().uuidString
        CefFrameOffsetRelay.shared.expect(nonce, from: id)
        evaluateJavaScript(
            CefInjectedScripts.frameOffsetScript(nonce: nonce, name: target.name, url: target.url),
            frameID: parentID
        )
        guard let report = await CefFrameOffsetRelay.shared.wait(for: nonce, timeout: timeout),
              report.found, report.x.isFinite, report.y.isFinite else { return nil }
        return EnginePoint(x: parentOffset.x + report.x, y: parentOffset.y + report.y)
    }

    /// Spend the same caller budget on pending native creation and the subsequent page report.
    private func readyReadBudget(_ timeout: Duration) async -> Duration? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while browser.id < 0 {
            guard !Task.isCancelled, clock.now < deadline else { return nil }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return nil }
        }
        let remaining = clock.now.duration(to: deadline)
        return remaining > .zero ? remaining : nil
    }

    /// Routes keys to this browser's native text-input view. The person may be typing in a
    /// different pane, so neither the window's first responder nor its event dispatcher is changed.
    /// Native key construction is pure and covered separately from renderer delivery.
    func sendKey(_ event: EngineKeyEvent) {
        guard let target = Self.textInputView(in: view),
              let nsEvent = Self.nsEvent(for: event, windowNumber: view.window?.windowNumber ?? 0),
              prepareProgrammaticInput()
        else { return }
        switch event.kind {
        case .rawKeyDown, .keyDown: target.keyDown(with: nsEvent)
        case .keyUp: target.keyUp(with: nsEvent)
        }
    }

    func insertText(_ text: String) {
        guard !text.isEmpty, prepareProgrammaticInput() else { return }
        // Native keyDown accepts BMP characters but drops multi-unit graphemes in this renderer.
        // The fixed native text-insertion command preserves the complete string.
        _ = CefNativeTextInsertion.insert(text, browserID: browser.id)
    }

    func selectAllText() {
        guard prepareProgrammaticInput() else { return }
        browser.selectAll()
    }

    private func prepareProgrammaticInput() -> Bool {
        programmaticInput?.isReady == true
    }

    func beginProgrammaticInput(timeout: Duration) async -> Bool {
        let generation = programmaticInputGeneration
        guard let remaining = await readyReadBudget(min(timeout, .seconds(5))), generation == programmaticInputGeneration,
              !Task.isCancelled else { return false }
        if programmaticInput == nil { programmaticInput = CefProgrammaticInputSession(browserID: browser.id) }
        guard let programmaticInput else { return false }
        let ready = await programmaticInput.begin(timeout: remaining)
        return ready && generation == programmaticInputGeneration && !Task.isCancelled
    }

    func endProgrammaticInput() {
        programmaticInputGeneration &+= 1
        programmaticInput?.end()
    }

    /// Chromium's windowed renderer supplies an NSTextInputClient view. Address that browser's
    /// input target directly; NSWindow.sendEvent would send input to whichever pane the person owns.
    static func textInputView(in root: NSView) -> NSView? {
        for child in root.subviews {
            if let target = textInputView(in: child) { return target }
        }
        return root is any NSTextInputClient ? root : nil
    }

    func scroll(by delta: EnginePoint) -> Bool {
        guard delta.x.isFinite, delta.y.isFinite,
              abs(delta.x) <= 100_000, abs(delta.y) <= 100_000,
              view.bounds.width > 0, view.bounds.height > 0,
              let target = Self.textInputView(in: view),
              let event = Self.scrollEvent(for: delta), prepareProgrammaticInput() else { return false }
        target.scrollWheel(with: event)
        return true
    }

    static func scrollEvent(for delta: EnginePoint) -> NSEvent? {
        guard delta.x.isFinite, delta.y.isFinite,
              abs(delta.x) <= 100_000, abs(delta.y) <= 100_000,
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32((-delta.y).rounded()),
                                  wheel2: Int32((-delta.x).rounded()), wheel3: 0) else { return nil }
        return NSEvent(cgEvent: event)
    }

    /// The `NSEvent` for a seam key phase.
    ///
    /// **AppKit has no character event.** A key press and the text it inserts are one event: the
    /// key-down carries its `characters`, and AppKit's text input derives the insertion from that
    /// key-down. So the seam's ``EngineKeyEvent/Kind`` maps as:
    ///
    ///   * ``EngineKeyEvent/Kind/keyDown`` → `NSEvent.EventType.keyDown`, carrying ``EngineKeyEvent/character``.
    ///   * ``EngineKeyEvent/Kind/rawKeyDown`` → `NSEvent.EventType.keyDown` too. There is no separate raw
    ///     key-down in AppKit; a key-down whose ``EngineKeyEvent/character`` is empty *is* the raw phase,
    ///     and that is exactly why the seam's ``Kind/char`` was deleted rather than mapped — it had no
    ///     AppKit event to become, and the key-down already inserts the text.
    ///   * ``EngineKeyEvent/Kind/keyUp`` → `NSEvent.EventType.keyUp`.
    ///
    /// Where each value comes from:
    ///
    ///   * `characters` / `charactersIgnoringModifiers` — ``EngineKeyEvent/character``. The seam carries
    ///     one string, so it is used for both, exactly as the old CEF path set `character` and
    ///     `unmodified_character` from the same value. A backend that later carries the unmodified form
    ///     separately can split them here; inventing an unshifted form from the character would be a
    ///     guess this seam cannot support.
    ///   * `keyCode` — ``EngineKeyEvent/nativeKeyCode``, the hardware code AppKit itself reports and the
    ///     field `NSEvent.keyCode` holds. `0` is "no platform code", which is what the seam's default
    ///     says, so it crosses unaltered rather than being invented here.
    ///   * `modifierFlags` — ``EngineKeyEvent/modifiers``, mapped by name rather than by value because
    ///     the seam's option set has its own bit assignments.
    ///   * `windowNumber` — the hosting window's number, passed in by ``sendKey(_:)``. An event with a
    ///     window number the window does not recognise is one the window would not have received, so it
    ///     is the real one or none at all.
    ///   * `timestamp` — the monotonic clock `NSEvent.timestamp` itself uses (seconds since system
    ///     startup), so the event carries a plausible time rather than `0`.
    ///
    /// The seam carries **one** key code — the platform code above — because this event type has no field
    /// for a DOM / `windows_key_code`. `NSEvent` names the physical key, and Chromium derives the DOM code
    /// from it on this platform, exactly as the kit's own working path leaves the DOM code to its conversion
    /// table rather than taking it from the event.
    static func nsEvent(for event: EngineKeyEvent, windowNumber: Int) -> NSEvent? {
        let type: NSEvent.EventType
        switch event.kind {
        case .rawKeyDown, .keyDown: type = .keyDown
        case .keyUp: type = .keyUp
        }
        return NSEvent.keyEvent(
            with: type,
            location: .zero,
            modifierFlags: Self.appKitModifiers(event.modifiers),
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber,
            context: nil,
            characters: event.character,
            charactersIgnoringModifiers: event.character,
            isARepeat: false,
            keyCode: UInt16(truncatingIfNeeded: event.nativeKeyCode)
        )
    }

    /// The `NSEvent.ModifierFlags` for the seam's modifier set.
    ///
    /// The four flags are mapped by name rather than by value: the seam's option set has its own bit
    /// assignments, and assuming the two agree would work until one of them changed. (It is the same
    /// rule the old `cef_event_flags_t` mapping used, kept in AppKit's vocabulary now that the event is
    /// an `NSEvent`.)
    private static func appKitModifiers(_ modifiers: EngineKeyModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }

    /// CSS-pixel point addressing. The engine owns the one place that converts: everything above this
    /// seam speaks the page's CSS pixels, and `sendClick(at:)` below speaks the view's native space.
    /// The tab view's size in native content-view points. A frame's element box is composed with
    /// its frame offset into this same space, so one bound answers "is the point on screen?" for
    /// both a top-document element and one inside an iframe.
    var viewportSize: EngineViewport? {
        guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        return EngineViewport(width: view.bounds.width, height: view.bounds.height)
    }

    var cssViewportSize: EngineViewport? {
        guard let coordinates = viewportCoordinates,
              view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        return EngineViewport(
            width: view.bounds.width / coordinates.scale,
            height: view.bounds.height / coordinates.scale
        )
    }

    func sendClick(cssPoint: EnginePoint, clickCount: Int) -> Bool {
        // No view is consulted: input travels over CEF's own dispatcher as CSS pixels, so rendering is
        // irrelevant. Whether the event is accepted depends on the programmatic-input session, and the
        // caller is responsible for beginning it.
        guard let coordinates = viewportCoordinates else { return false }
        sendClick(at: coordinates.nativePoint(fromCSS: cssPoint), clickCount: clickCount)
        return true
    }

    func elementAtPoint(cssPoint: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport? {
        guard let coordinates = viewportCoordinates else { return nil }
        return await requestElementAtPoint(coordinates.nativePoint(fromCSS: cssPoint), timeout: timeout)
    }

    /// The page's own pixels, as the view renders them.
    ///
    /// A windowed tab draws into `view`, so the view *is* the page — no DevTools round trip, no base64,
    /// no second coordinate space to get wrong. What it cannot do is capture a tab that is not on
    /// screen: there is nothing rendered to copy, and returning an empty image would be a lie a caller
    /// could not distinguish from a blank page. It returns `nil` there instead.
    func capturePNG(timeout: Duration) async -> Data? {
        // The view has nothing to draw: Chromium composites the page into its own layer, so an
        // `NSView` snapshot is a blank bitmap (measured). Ask the renderer for its pixels instead.
        await capturePNG(fullPage: false, timeout: timeout)?.png
    }

    /// The view's size in CSS pixels, or `nil` when it has not been laid out.
    ///
    /// The renderer's viewport is the view in points divided by the page zoom. This is the area the
    /// viewport capture covers; `CefPageCapture` attaches it to the capture rather than the tab
    /// assembling an `EnginePageCapture` itself.
    private var viewportCSSSize: (width: Int, height: Int)? {
        let zoom = zoomFactor ?? 1
        let bounds = view.bounds.size
        guard zoom > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        return (Int((bounds.width / zoom).rounded()), Int((bounds.height / zoom).rounded()))
    }

    func capturePNG(fullPage: Bool, timeout: Duration) async -> EnginePageCapture? {
        await acquireCapture()
        defer { releaseCapture() }
        let size = fullPage ? nil : viewportCSSSize
        return await CefPageCapture.png(
            fullPage: fullPage,
            browserID: browser.id,
            cssWidth: size?.width,
            cssHeight: size?.height,
            timeout: timeout
        )
    }

    private func acquireCapture() async {
        if !captureBusy {
            captureBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            captureWaiters.append(continuation)
        }
    }

    private func releaseCapture() {
        if captureWaiters.isEmpty {
            captureBusy = false
        } else {
            captureWaiters.removeFirst().resume()
        }
    }

    /// Sends a trusted click directly through this browser's input pipeline. CEF's SetFocus and
    /// NSWindow.makeFirstResponder both change native keyboard focus, so neither belongs here.
    func sendClick(at point: EnginePoint, clickCount: Int) {        guard let coordinates = viewportCoordinates else { return }
        let cssPoint = coordinates.cssPoint(fromNative: point)
        guard CefNativePointerInput.events(atCSS: cssPoint, clickCount: clickCount) != nil,
              prepareProgrammaticInput() else { return }
        _ = CefNativePointerInput.click(atCSS: cssPoint,
                                       clickCount: clickCount, browserID: browser.id)
    }

    /// A hover, through the same input path and activation as a click. Used by the acting verb when a
    /// control is covered: video players reveal their chrome on hover, and refusing before asking the
    /// page to show it is how a clickable button became "covered".
    func sendPointerMove(cssPoint: EnginePoint) -> Bool {
        guard prepareProgrammaticInput() else { return false }
        return CefNativePointerInput.move(atCSS: cssPoint, browserID: browser.id)
    }

    /// The native-space half: the box a read reports is in view points, so the acting verb hovers with
    /// the same point it would click.
    func sendPointerMove(at point: EnginePoint) -> Bool {
        guard let coordinates = viewportCoordinates else { return false }
        return sendPointerMove(cssPoint: coordinates.cssPoint(fromNative: point))
    }


    func close() {
        endProgrammaticInput()
        browser.delegate = nil
        // **Detach the view before closing the browser.** Closing the browser makes CEF tear down the
        // window that hosts its view — and that window is *ours*, not CEF's, so closing a tab was
        // destroying the app's window. Measured, not theorised: with `tab.close()` bypassed entirely the
        // window survives; with it, `count of windows` goes to 0 while the model stays correct
        // (`panes` decrements, the tab lands in the archive, `modelWindows` stays 1). Removing the view
        // from the hierarchy first means there is no window for CEF's teardown to reach.
        // Pending CEF creation still needs a parent in a window. Mark the wrapper first: if the
        // native view exists, its removal cleans up now; otherwise the SDK detaches it on creation.
        container.beginClosing()
        browser.nativeView?.removeFromSuperview()
        browser.close(force: true)
    }
    /// Applies a change and notifies only when something actually changed — SwiftUI and the
    /// agent event stream both care about real transitions, not CEF's chatter.
    private func mutate(_ body: (inout EngineNavigationState) -> Void) {
        var next = state
        body(&next)
        guard next != state else { return }
        state = next
        delegate?.engineTab(self, didUpdate: next)
    }
}

// MARK: - CefBrowserDelegate → EngineTabDelegate

extension CefEngineTab: CefBrowserDelegate {
    func browser(_ b: CefBrowser, runJSDialog dialog: CefJSDialog, callback: CefJSDialogCallback) -> Bool {
        let kind: EnginePageDialog.Kind
        switch dialog.kind { case .alert: kind = .alert; case .confirm: kind = .confirm; case .prompt: kind = .prompt }
        presentDialog(kind: kind, message: dialog.message, origin: dialog.origin,
                      defaultPromptText: dialog.defaultPromptText, callback: callback)
        return true
    }

    func browser(_ b: CefBrowser, runBeforeUnloadDialog message: String, isReload: Bool, callback: CefJSDialogCallback) -> Bool {
        presentDialog(kind: .beforeUnload, message: message.isEmpty ? "Changes you made may not be saved." : message,
                      origin: state.url?.absoluteString ?? "", isReload: isReload, callback: callback)
        return true
    }

    private func presentDialog(kind: EnginePageDialog.Kind, message: String, origin: String,
                               defaultPromptText: String = "", isReload: Bool = false, callback: CefJSDialogCallback) {
        pageDialogs.present(kind: kind, message: message, origin: origin, defaultPromptText: defaultPromptText,
                            isReload: isReload, window: view.window) { [weak self] id, accept, text in
            guard let self else { callback.cancel(); return }
            callback.continue(success: accept, userInput: text)
            self.delegate?.engineTab(self, didResolveDialog: id)
            self.surfacesDidChange()
        }
        surfacesDidChange()
        // A field event can synchronously open a dialog before reporting the write. Release the
        // tool now with an unknown outcome, leaving the actual dialog for an explicit response.
        let interruptions = Array(nativeInterruptions.values)
        nativeInterruptions.removeAll()
        interruptions.forEach { $0() }
    }

    func browserDidResetDialogState(_ b: CefBrowser) {
        pageDialogs.invalidate()
        surfacesDidChange()
    }

    /// A server asked for credentials. The sheet is the person's; the agent sees a blocking
    /// `http_auth` surface and may cancel it, never answer it.
    func browser(
        _ b: CefBrowser,
        didReceiveAuthChallenge challenge: CefAuthChallenge,
        callback: CefAuthCallback
    ) -> Bool {
        authSession.present(
            challenge: challenge,
            callback: callback,
            origin: challenge.origin,
            window: view.window
        )
        return true
    }

    /// A page opened a native file chooser. Present it as a sheet on this tab's window and let the
    /// person choose; the agent may cancel the pending surface.
    func browser(
        _ b: CefBrowser,
        runFileDialog dialog: CefFileDialog,
        callback: CefFileDialogCallback
    ) -> Bool {
        fileDialogSession.present(
            dialog: dialog,
            callback: callback,
            origin: state.url?.absoluteString ?? "",
            window: view.window
        )
        return true
    }

    func browser(_ b: CefBrowser, configureContextMenu menu: CefMenuModel, params: CefContextMenuParams) {
        let request = CefAskAgentContextMenu.request(from: params)
        guard askAgentContextMenu.offer(request, allowed: delegate?.engineTab(self, shouldOfferAskAgent: request) == true)
        else { return }
        askAgentContextMenuDocument = documentVersion
        if menu.count > 0 { menu.addSeparator() }
        menu.addItem(commandID: CefAskAgentContextMenu.commandID, title: "Ask agent")
    }

    func browser(_ b: CefBrowser, contextMenuCommand commandID: Int, params: CefContextMenuParams) -> Bool {
        guard commandID == CefAskAgentContextMenu.commandID else { return false }
        let offeredDocument = askAgentContextMenuDocument
        askAgentContextMenuDocument = nil
        guard let request = askAgentContextMenu.takeRequest(commandID: commandID, matching: CefAskAgentContextMenu.request(from: params)),
              offeredDocument == documentVersion,
              delegate?.engineTab(self, shouldOfferAskAgent: request) == true else { return true }
        delegate?.engineTab(self, didRequestAskAgent: request)
        return true
    }

    func browserContextMenuDidClose(_ b: CefBrowser) {
        askAgentContextMenu.dismiss()
        askAgentContextMenuDocument = nil
    }

    func browser(_ b: CefBrowser, didChangeTitle title: String) {
        mutate { $0.title = title }
    }

    func browser(_ b: CefBrowser, didChangeURL url: URL?) {
        if url != state.url { endProgrammaticInput() }
        mutate { $0.url = url }
    }

    func browser(_ b: CefBrowser, didChangeLoading isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        if isLoading && !state.isLoading {
            endProgrammaticInput()
            documentVersion &+= 1
            // A new document starts a new console: keeping the old one would let a page's messages
            // outlive the page that wrote them, and the next document never asked for that history.
            consoleBuffer.clear()
        }
        mutate {
            $0.isLoading = isLoading
            $0.canGoBack = canGoBack
            $0.canGoForward = canGoForward
            if !isLoading { $0.progress = 1 }
        }
        // Install the selection observer on every settled load. A navigation replaces `window` and the
        // listener with it, so this has to run per page; the script guards against installing twice
        // within one document, which keeps a same-document load from stacking listeners.
        if !isLoading {
            b.executeJavaScript(CefInjectedScripts.selectionObserverScript())
        }
    }

    func browser(_ b: CefBrowser, didChangeProgress progress: Double) {
        mutate { $0.progress = progress }
    }

    /// CEF reports a *list* of candidate icons, best first. We take the first and let the UI
    /// decide whether it can render it — passing the list through would push a CEF-shaped
    /// decision (ordering, fallbacks) across the seam.
    func browser(_ b: CefBrowser, didChangeFavicon urls: [URL]) {
        mutate { $0.faviconURL = urls.first }
    }

    func browser(_ b: CefBrowser, didFailLoad code: Int, errorText: String, failedURL: String) {
        delegate?.engineTab(
            self,
            didFail: EngineLoadFailure(code: code, message: errorText, url: failedURL)
        )
    }

    func browserDidClose(_ b: CefBrowser) {
        pageDialogs.invalidate()
        _ = authSession.cancel()
        _ = fileDialogSession.cancel()
        programmaticInputGeneration &+= 1
        programmaticInput?.browserClosed()
        programmaticInput = nil
        delegate?.engineTabDidClose(self)
    }

    /// The page's console — which is where a page read comes back.
    ///
    /// This channel rather than the JS bridge, and the reason is recorded in full in
    /// ``CefPageTextRelay``: the bridge's scheme handler is registered against the *global* request
    /// context while our tabs use a per-profile one, and CEF does not lend a global factory to a
    /// custom context. The property that makes this a good replacement looks incidental: CEF delivers
    /// this callback to the browser that logged it, so a report is already attributed to **this tab**
    /// before its nonce is read. Routing is structural rather than cryptographic, and the nonce then
    /// only has to separate the read in flight from a stale or invented report.
    ///
    /// Four reads share the channel — page text, the distilled DOM, the element list and the
    /// single-element box — so the message is split into its **frame** once (``EngineConsoleReport``) and
    /// routed **by sentinel** rather than by asking each report type in turn. That matters as the family
    /// grows: a fifth read is a decode-and-deliver case, not a fifth prose-shaped prefix check. The
    /// sentinels are distinct and none is a prefix of another, so matching one is enough to know the rest
    /// cannot match — which is what makes a page's own console noise cheap to drop.
    func browser(
        _ b: CefBrowser,
        didReceiveConsoleMessage message: String,
        level: CefLogSeverity,
        source: String,
        line: Int
    ) {
        // The selection report is **unsolicited**, so it has no nonce and is not one of the read
        // frames: it is asked for first, by its own sentinel, and routed straight to the delegate.
        if let report = EngineSelectionReport.parse(message) {
            delegate?.engineTab(self, didChangeSelection: viewportCoordinates?.native(report).selection)
            return
        }
        // Page text has its own frame — `<sentinel><nonce>:<totalBytes>:<text>` — so it is not one of the
        // JSON-bodied frames and is asked for first.
        if let report = EnginePageTextReport.parse(message) {
            CefPageTextRelay.shared.deliver(report, from: id)
            return
        }
        guard let frame = EngineConsoleReport.parse(
            message,
            sentinels: [
                EngineDistilledDOMReport.sentinel,
                EngineElementHandlesReport.sentinel,
                EngineElementBoxReport.sentinel,
                EngineScrollPositionReport.sentinel,
                EngineElementAtPointReport.sentinel,
                EngineSelectorMatchReport.sentinel,
                EngineFieldReport.sentinel,
                EngineFieldWriteReport.sentinel,
                EngineSelectOptionReport.sentinel,
                EngineFrameOffsetReport.sentinel,
                EngineTableReport.sentinel,
                EngineGrepReport.sentinel,
            ]
        ) else {
            // Not one of ours: this is the page's own console, and the one place it is kept. Bounded
            // by `CefConsoleBuffer`, cleared with the document, and never mixed with engine traffic.
            consoleBuffer.append(
                level: Self.consoleLevel(level),
                message: message,
                source: source,
                line: line
            )
            return
        }

        switch frame.sentinel {
        case EngineDistilledDOMReport.sentinel:
            if let report = EngineDistilledDOMReport.decode(frame) {
                CefDistilledDOMRelay.shared.deliver(report, from: id)
            }
        case EngineElementHandlesReport.sentinel:
            if let report = EngineElementHandlesReport.decode(frame), let coordinates = viewportCoordinates {
                CefElementHandlesRelay.shared.deliver(coordinates.native(report), from: id)
            }
        case EngineElementBoxReport.sentinel:
            if let report = EngineElementBoxReport.decode(frame), let coordinates = viewportCoordinates {
                CefElementBoxRelay.shared.deliver(coordinates.native(report), from: id)
            }
        case EngineScrollPositionReport.sentinel:
            // No coordinate transform: a scroll offset is CSS pixels by definition and never reaches
            // an input API, unlike the boxes this handler converts.
            if let report = EngineScrollPositionReport.decode(frame) {
                CefScrollPositionRelay.shared.deliver(report, from: id)
            }
        case EngineElementAtPointReport.sentinel:
            if let report = EngineElementAtPointReport.decode(frame), let coordinates = viewportCoordinates {
                CefElementAtPointRelay.shared.deliver(coordinates.native(report), from: id)
            }
        case EngineSelectorMatchReport.sentinel:
            if let report = EngineSelectorMatchReport.decode(frame), let coordinates = viewportCoordinates {
                CefSelectorMatchRelay.shared.deliver(coordinates.native(report), from: id)
            }
        case EngineFieldReport.sentinel:
            if let report = EngineFieldReport.decode(frame) {
                CefFieldRelay.shared.deliver(report, nonce: frame.nonce, from: id)
            }
        case EngineFieldWriteReport.sentinel:
            if let report = EngineFieldWriteReport.decode(frame) {
                CefFieldWriteRelay.shared.deliver(report, nonce: frame.nonce, from: id)
            }
        case EngineSelectOptionReport.sentinel:
            if frame.body.utf8.count <= 32_768,
               let report = try? JSONDecoder().decode(EngineSelectOptionReport.self, from: Data(frame.body.utf8)) {
                CefSelectOptionRelay.shared.deliver(report, nonce: frame.nonce, from: id)
            }
        case EngineFrameOffsetReport.sentinel:
            if let report = EngineFrameOffsetReport.decode(frame) {
                CefFrameOffsetRelay.shared.deliver(report, from: id)
            }
        case EngineTableReport.sentinel:
            // No coordinate transform: a table's cells carry no geometry, and the row handles are
            // resolved by the page's own registry rather than by a point.
            if let report = EngineTableReport.decode(frame) {
                CefTableRelay.shared.deliver(report, from: id)
            }
        case EngineGrepReport.sentinel:
            // No coordinate transform either: a match's context is text, and the read carries no
            // geometry at all — the caller's next step is another read or an outline, not a click.
            if let report = EngineGrepReport.decode(frame) {
                CefGrepRelay.shared.deliver(report, from: id)
            }
        default:
            break
        }
    }

    func browser(_ b: CefBrowser, didRequestNewTab url: URL?) -> Bool {
        guard let delegate else { return false }
        return delegate.engineTab(
            self,
            didRequestNewTab: EngineNewTabRequest(url: url, disposition: .foregroundTab)
        )
    }

    func browser(_ b: CefBrowser, decideWindowOpenFor request: CefWindowOpenRequest) -> CefWindowOpenAction {
        Self.routeWindowOpen(request) { request in
            delegate?.engineTab(self, didRequestNewTab: request) == true
        }
    }

    /// The product creates the managed tab. Returning `.handled` suppresses CEF's second native
    /// popup; `.allowNativePopup` would also share the opener's native client and escape tracking.
    ///
    /// One exception, because "managed tab" and "popup" are not the same thing. A popup is a *child
    /// browsing context*: `window.open` returns a live handle and `window.opener`/`postMessage` reach
    /// back. A managed tab has neither, so `window.open` returns **null** — which is fatal for every
    /// popup-based sign-in. Google Identity Services says so directly:
    ///
    ///     [GSI_LOGGER]: Failed to open popup window on url: https://accounts.google.com/o/oauth2/…
    ///
    /// and then falls back to a page that reads "This browser or app may not be secure", which looks
    /// like a UA verdict and is not one. So a **user-initiated** popup is handed to CEF, which makes a
    /// real one. Script-initiated popups keep the managed-tab route: that is how ad and tracker pages
    /// try to escape the tab model, and the gesture is what browsers use to tell the two apart.
    static func routeWindowOpen(_ request: CefWindowOpenRequest,
                                openManagedTab: (EngineNewTabRequest) -> Bool) -> CefWindowOpenAction {
        if request.disposition == .newPopup, request.userGesture, !request.isSourceOffscreen {
            return .allowNativePopup
        }
        let disposition: EngineNewTabRequest.Disposition
        switch request.disposition {
        case .newBackgroundTab: disposition = .backgroundTab
        case .newWindow, .newPopup: disposition = .newWindow
        default: disposition = .foregroundTab
        }
        let handled = openManagedTab(.init(url: request.targetURL, disposition: disposition,
                                          isUserInitiated: request.userGesture))
        return handled ? .handled : .deny
    }

    func browser(_ b: CefBrowser, requestsPermission request: CefPermissionRequest) -> CefPermissionDecision {
        let permission = Self.mapPermission(request.kinds)
        guard permission != .other else { return .deny }
        let engineRequest = EnginePermissionRequest(
            permission: permission,
            requestingOrigin: URL(string: request.origin)
        )
        switch delegate?.engineTab(self, decidePermission: engineRequest) ?? .prompt {
        case .grant: return .allow
        case .deny: return .deny
        case .prompt:
            // The controller records a request for the person. A later site retry observes the
            // person's decision; this synchronous CEF callback never waits on UI.
            return .dismiss
        }
    }

    // MARK: Navigation

    /// Asked before a navigation starts.
    ///
    /// CEF raises this for top-level *and* sub-frame navigations, which is what makes
    /// navigation-level filtering cover ad iframes rather than only whole-page redirects.
    ///
    /// A tab with no delegate allows, matching ``EngineTabDelegate``'s default — the backend must
    /// not quietly become the policy, or the seam would be decorative.
    func browser(
        _ b: CefBrowser,
        decidePolicyForNavigation url: URL?,
        isRedirect: Bool,
        userGesture: Bool
    ) -> CefNavigationDecision {
        guard let delegate, let url else { return .allow }
        let request = EngineNavigationRequest(
            url: url, isRedirect: isRedirect, userGesture: userGesture
        )
        switch delegate.engineTab(self, decideNavigation: request) {
        case .allow: return .allow
        case .cancel: return .cancel
        }
    }

    // MARK: Downloads

    /// Asked before anything reaches disk.
    ///
    /// The decision is routed through the delegate rather than answered here, because download
    /// policy is a product concern — and because the seam's default is `.deny`, a tab with no
    /// policy produces no file rather than a surprise in `~/Downloads`.
    func browser(
        _ b: CefBrowser,
        decidePolicyForDownload download: CefDownload,
        suggestedName: String
    ) -> CefDownloadDecision {
        guard let delegate else { return .deny }
        let request = EngineDownload(id: download.id, url: download.url, suggestedName: suggestedName)
        switch delegate.engineTab(self, decideDownload: request) {
        case .allow(let destination): return .allow(destination: destination)
        case .deny: return .deny
        }
    }

    func browser(_ b: CefBrowser, downloadDidProgress download: CefDownload) {
        delegate?.engineTab(
            self,
            didUpdateDownload: EngineDownload(
                id: download.id,
                url: download.url,
                suggestedName: download.fullPath?.lastPathComponent ?? "",
                receivedBytes: download.receivedBytes,
                totalBytes: download.totalBytes,
                isComplete: download.isComplete,
                isCanceled: download.isCanceled,
                destination: download.fullPath
            )
        )
    }

    /// CEF models permissions as an option set; the product-facing model is a closed enum.
    /// Anything unmapped collapses to `.other`, which no policy should ever grant.
    static func mapPermission(_ kinds: CefPermissionKind) -> EnginePermission {
        // Granting an option set grants every requested kind. Exact equality prevents a prompt
        // labelled "camera" from silently authorizing microphone or an unknown permission too.
        if kinds == [.camera, .microphone] { return .cameraAndMicrophone }
        if kinds == .camera { return .camera }
        if kinds == .microphone { return .microphone }
        if kinds == .geolocation { return .geolocation }
        if kinds == .notifications { return .notifications }
        if kinds == .clipboard { return .clipboardRead }
        return .other
    }
}
