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
    private let pageDialogs = CefPageDialogSession()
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
        container.windowChanged = { [weak self] window in self?.pageDialogs.attach(to: window) }
    }

    // MARK: EngineTab

    var pageDialogState: EnginePageDialogState? { .init(dialog: pageDialogs.pending) }
    func handlePageDialog(id: String, accept: Bool, promptText: String?) -> Bool {
        pageDialogs.resolve(id: id, accept: accept, promptText: promptText)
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
    /// identifies the answer, the cap, the timeout — belongs to ``CefPageTextRelay``.
    func requestPageText(maxBytes: Int, timeout: Duration) async -> EnginePageText? {
        await requestPageText(frameID: nil, maxBytes: maxBytes, timeout: timeout)
    }

    func requestPageText(frameID: String?, maxBytes: Int, timeout: Duration) async -> EnginePageText? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        // Checked *before* the relay is told to expect anything, so this early return cannot leave an
        // entry behind that nothing will ever wait on.
        guard maxBytes > 0 else { return EnginePageText(text: "", isTruncated: false) }

        let nonce = UUID().uuidString
        CefPageTextRelay.shared.expect(nonce, maxBytes: maxBytes, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the bridge.
        evaluateJavaScript(Self.reportScript(nonce: nonce, maxBytes: maxBytes), frameID: frameID)
        return await CefPageTextRelay.shared.wait(for: nonce, timeout: timeout)
    }

    /// The script that asks the page to report itself.
    ///
    /// `innerText` rather than `textContent`, and that is the whole point of the verb: it is the
    /// rendered text a person would see. `textContent` would hand an agent the contents of
    /// `display: none` elements, of `<script>` bodies and of collapsed whitespace — a navigation
    /// menu would read as though every item were on screen and every hidden field were visible.
    ///
    /// It reports through **`console.log`**, on the channel described in ``CefPageTextRelay``, and it
    /// carries three things: the sentinel that marks a report as ours, the nonce that ties it to this
    /// read, and the page's own count of its whole text.
    ///
    /// The count is what lets a caller tell "this page is 8 kB" from "we stopped reading at 8 kB", and
    /// it is also how a report the *transport* cut short is detectable — so the text is sliced to a
    /// byte budget **plus one character**, since a character is never fewer than a byte, and anything
    /// longer than the budget is proof there was more.
    ///
    /// Nothing a page wrote is ever spliced into this string: the interpolation is a minted UUID and
    /// two integers. The only things crossing *into* the page are identifiers we made; the only thing
    /// crossing back is page text, which the relay treats as untrusted and caps on its own side. No tab
    /// id travels back either — it would be a field sent and never checked, which looks like a guard
    /// while being decoration. The browser that logged the report *is* the tab.
    private static func reportScript(nonce: String, maxBytes: Int) -> String {
        """
        (function () {
          try {
            var root = document.body || document.documentElement;
            var text = String(root ? (root.innerText || '') : '');
            var encoder = window.TextEncoder ? new TextEncoder() : null;
            var total = encoder ? encoder.encode(text).length : text.length;
            console.log('\(EnginePageTextReport.sentinel)' + '\(nonce)' + ':' + total + ':' + text.slice(0, \(maxBytes + 1)));
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the read times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // read it and how.
          }
        })();
        """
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
        evaluateJavaScript(Self.distilledDOMScript(nonce: nonce, maxNodes: maxNodes), frameID: frameID)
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
        evaluateJavaScript(Self.domOutlineScript(nonce: nonce, maxNodes: maxNodes), frameID: frameID)
        return await CefDistilledDOMRelay.shared.wait(for: nonce, timeout: timeout)
    }

    /// The script that asks the page to report its own structure.
    ///
    /// Kept small and readable on purpose — it runs in whatever page is open, and a script that is hard
    /// to read is one nobody will notice is wrong. It takes the title, the document language, the
    /// current address, every `h1`–`h6` and every `a[href]`, and it **bounds itself by node count**: it
    /// walks up to `maxNodes` structural nodes and reports `node_count` and `is_truncated` honestly.
    ///
    /// The bound lives here rather than in the relay, and that is the decision this verb turns on. The
    /// page-text read caps *bytes* on arrival because a prefix of a string is still a string; a JSON body
    /// cut in transit is not JSON at all, so the only safe place to stop is where the DOM is walked — and
    /// `is_truncated` then means "there was more structure", which a caller can act on, rather than "the
    /// transport lost the end", which it cannot.
    ///
    /// It reports through **`console.log`** on the channel described in ``CefDistilledDOMRelay``, carrying
    /// the sentinel that marks a report as ours and the nonce that ties it to this read. Nothing a page
    /// wrote is ever spliced into the *frame*: the interpolation is a minted UUID and one integer, and the
    /// page-authored strings travel inside the JSON body, which the relay treats as untrusted.
    private static func distilledDOMScript(nonce: String, maxNodes: Int) -> String {
        """
        (function () {
          try {
            var doc = document;
            var considered = 0;
            var truncated = false;
            function take() {
              if (considered >= \(maxNodes)) { truncated = true; return false; }
              considered++;
              return true;
            }
            function textOf(el) {
              var raw = el.innerText || el.textContent || '';
              return String(raw).replace(/\\s+/g, ' ').trim();
            }
            var headings = [];
            var hs = doc.querySelectorAll('h1,h2,h3,h4,h5,h6');
            for (var i = 0; i < hs.length; i++) {
              if (!take()) break;
              var ht = textOf(hs[i]);
              if (ht) headings.push({ level: parseInt(hs[i].tagName.substring(1), 10), text: ht });
            }
            var links = [];
            var as = doc.querySelectorAll('a[href]');
            for (var j = 0; j < as.length; j++) {
              if (!take()) break;
              links.push({ text: textOf(as[j]), href: String(as[j].href) });
            }
            var report = {
              title: String(doc.title || ''),
              lang: doc.documentElement && doc.documentElement.lang ? String(doc.documentElement.lang) : null,
              url: String(location.href),
              headings: headings,
              links: links,
              node_count: considered,
              is_truncated: truncated
            };
            console.log('\(EngineDistilledDOMReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(report));
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the read times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // read it and how.
          }
        })();
        """
    }

    /// The script that outlines the top document.
    ///
    /// It reports each element's **own** text, not `innerText`: a container's `innerText` is its whole
    /// subtree, and an outline whose every row repeats the page's prose is useless for choosing a
    /// control. Leaf text plus `class`, `id`, `role`, `aria-label`/`title` and the viewport box is what
    /// a caller needs to write a selector and then aim at it.
    ///
    /// Same bounding rule and same channel as ``distilledDOMScript(nonce:maxNodes:)`` — a nonce minted
    /// here, a sentinel, and the page's JSON travelling as an untrusted body.
    private static func domOutlineScript(nonce: String, maxNodes: Int) -> String {
        """
        (function () {
          try {
            var considered = 0;
            var truncated = false;
            var nodes = [];
            function take() {
              if (considered >= \(maxNodes)) { truncated = true; return false; }
              considered++;
              return true;
            }
            function ownText(el) {
              var s = '';
              for (var n = el.firstChild; n; n = n.nextSibling) {
                if (n.nodeType === 3) { s += n.nodeValue; }
              }
              return String(s).replace(/\\s+/g, ' ').trim().slice(0, 80);
            }
            function walk(el, depth) {
              if (!take()) { return; }
              var r = el.getBoundingClientRect();
              nodes.push({
                depth: depth,
                tag: String(el.tagName || '').toLowerCase(),
                id: el.id ? String(el.id) : null,
                classes: el.getAttribute('class') || null,
                role: el.getAttribute('role') || null,
                label: el.getAttribute('aria-label') || el.getAttribute('title') || null,
                text: ownText(el) || null,
                x: r.x, y: r.y, width: r.width, height: r.height
              });
              var kids = el.children;
              for (var i = 0; i < kids.length; i++) {
                if (considered >= \(maxNodes)) { truncated = true; break; }
                walk(kids[i], depth + 1);
              }
            }
            if (document.body) { walk(document.body, 0); }
            var report = {
              title: String(document.title || ''),
              lang: document.documentElement && document.documentElement.lang
                ? String(document.documentElement.lang) : null,
              url: String(location.href),
              headings: [],
              links: [],
              outline: nodes,
              node_count: considered,
              is_truncated: truncated
            };
            console.log('\(EngineDistilledDOMReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(report));
          } catch (e) {
            // Swallowed: a page that throws here never reports, and the read times out honestly.
          }
        })();
        """
    }

    /// The page's own addressable elements, by asking the page to report them.
    ///
    /// The same inverted direction as ``requestDistilledDOM(maxNodes:timeout:)`` and for the same reason —
    /// `executeJavaScript` cannot return a value across this seam, so the page *pushes* its report back
    /// through the console channel and this waits for it. Everything about the exchange that is not the
    /// script — the nonce, the timeout, the entry a late report must not find — belongs to
    /// ``CefElementHandlesRelay``.
    func requestElementHandles(maxHandles: Int, timeout: Duration) async -> EngineElementHandles? {
        await requestElementHandles(frameID: nil, maxHandles: maxHandles, timeout: timeout)
    }

    func requestElementHandles(frameID: String?, maxHandles: Int, timeout: Duration) async -> EngineElementHandles? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        // Checked *before* the relay is told to expect anything, so this early return cannot leave an
        // entry behind that nothing will ever wait on. A zero bound is a caller that asked for nothing,
        // and it gets exactly that.
        guard maxHandles > 0 else {
            return EngineElementHandles(elements: [], isTruncated: false)
        }

        let nonce = UUID().uuidString
        CefElementHandlesRelay.shared.expect(nonce, from: id)
        // Fire-and-forget: the answer does not come back through this call. It arrives at the callback.
        evaluateJavaScript(Self.elementHandlesScript(nonce: nonce, maxHandles: maxHandles), frameID: frameID)
        guard let handles = await CefElementHandlesRelay.shared.wait(for: nonce, timeout: timeout) else {
            return nil
        }
        // Stamp the frame on every element so a later click can re-enter the document that owns the
        // handle. The script cannot know CEF's frame id; the engine can.
        guard let frameID else { return handles }
        return EngineElementHandles(
            elements: handles.elements.map { element in
                var element = element
                element.frameID = frameID
                return element
            },
            isTruncated: handles.isTruncated
        )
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
        evaluateJavaScript(Self.elementBoxScript(nonce: nonce, handle: handle), frameID: frameID)
        guard let slot = await CefElementBoxRelay.shared.wait(for: nonce, timeout: timeout) else { return nil }
        return EngineElementBoxReport(nonce: nonce, slot: slot)
    }

    func requestElementAtPoint(_ point: EnginePoint, timeout: Duration) async -> EngineElementAtPointReport? {
        guard point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0,
              let timeout = await readyReadBudget(timeout),
              let coordinates = viewportCoordinates else { return nil }
        let nonce = UUID().uuidString
        CefElementAtPointRelay.shared.expect(nonce, from: id)
        evaluateJavaScript(Self.elementAtPointScript(nonce: nonce, point: coordinates.cssPoint(fromNative: point)))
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
        evaluateJavaScript(Self.selectorMatchScript(nonce: nonce, selector: selector), frameID: frameID)
        return await CefSelectorMatchRelay.shared.wait(for: nonce, timeout: timeout)
    }

    func requestField(selector: String, timeout: Duration) async -> EngineFieldReport? {
        await requestField(frameID: nil, selector: selector, timeout: timeout)
    }

    func requestField(frameID: String?, selector: String, timeout: Duration) async -> EngineFieldReport? {
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefFieldRelay.shared.expect(nonce, from: id)
        evaluateJavaScript(Self.fieldReadScript(nonce: nonce, selector: selector), frameID: frameID)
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
        guard let timeout = await readyReadBudget(timeout) else { return nil }
        let nonce = UUID().uuidString
        CefFieldWriteRelay.shared.expect(nonce, from: id)
        nativeInterruptions[nonce] = { CefFieldWriteRelay.shared.abandon(nonce) }
        defer { nativeInterruptions[nonce] = nil }
        evaluateJavaScript(Self.fieldWriteScript(nonce: nonce, selector: selector, value: value), frameID: frameID)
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
            Self.frameOffsetScript(nonce: nonce, name: target.name, url: target.url),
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

    func capturePNG(fullPage: Bool, timeout: Duration) async -> EnginePageCapture? {
        await acquireCapture()
        defer { releaseCapture() }
        return await CefPageCapture.png(fullPage: fullPage, browserID: browser.id, timeout: timeout)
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

    /// The script that reports the page's text selection, installed on every settled load.
    ///
    /// It reports over the **console** channel the reads use, and it reports a **cleared** selection as
    /// `null` rather than staying silent — without that, an action bar built on the selection would
    /// float over text that is no longer selected after a click or a scroll.
    ///
    /// `mouseup` and `keyup` cover the two ways a person selects (a drag, and a keyboard range), both
    /// deferred a tick so the selection is settled by the time it is read. `scroll` clears, because the
    /// reported rectangle is viewport-relative and would otherwise point at the wrong place.
    private static func selectionObserverScript() -> String {
        """
        (function () {
          try {
            if (window.__crabSelectionInstalled) return;
            window.__crabSelectionInstalled = true;
            function report() {
              try {
                var sel = window.getSelection ? window.getSelection() : null;
                var text = sel ? String(sel.toString()) : '';
                if (!sel || sel.rangeCount === 0 || text.length === 0) {
                  console.log('\(EngineSelectionReport.sentinel)' + 'null');
                  return;
                }
                var rect = sel.getRangeAt(0).getBoundingClientRect();
                console.log('\(EngineSelectionReport.sentinel)' + JSON.stringify({
                  text: text,
                  box: { x: rect.left, y: rect.top, width: rect.width, height: rect.height }
                }));
              } catch (e) { }
            }
            document.addEventListener('mouseup', function () { setTimeout(report, 0); }, true);
            document.addEventListener('keyup', function () { setTimeout(report, 0); }, true);
            document.addEventListener('scroll', function () {
              try { console.log('\(EngineSelectionReport.sentinel)' + 'null'); } catch (e) { }
            }, true);
          } catch (e) { }
        })();
        """
    }

    /// The element-role vocabulary, the box rule, and the **handle table** the element scripts share.
    ///
    /// Extracted rather than written twice, because the list script, the box re-derivation and the
    /// selector probe must agree about what an element *is* and about what it is *called*: a role computed
    /// one way in the read and another way at click time would make the same element look like two
    /// different things. `roleOf` classifies semantic roles; `boxOf` measures geometry; the registry
    /// supplies one opaque document-scoped identity for each surviving node. Each rule lives once.
    static let elementHelpersJS = """
            var roles = ['button', 'link', 'textbox', 'checkbox', 'radio', 'menuitem', 'tab', 'combobox', 'switch', 'option'];
            function nativeControlOf(el) {
              if (String(el.tagName).toLowerCase() === 'label' && el.control) el = el.control;
              var tag = String(el.tagName).toLowerCase();
              if (tag === 'select') return 'select';
              var type = tag === 'input' ? String(el.type).toLowerCase() : '';
              return ['file','color','date','datetime-local','time','month','week'].indexOf(type) >= 0 ? type : null;
            }
            function roleOf(el) {
              if (el.isContentEditable) return 'textbox';
              var attr = el.getAttribute ? el.getAttribute('role') : null;
              if (attr) {
                var named = String(attr).trim().toLowerCase();
                if (roles.indexOf(named) !== -1) return named;
              }
              var tag = el.tagName ? el.tagName.toLowerCase() : '';
              if (tag === 'a' && el.getAttribute('href')) return 'link';
              if (tag === 'button') return 'button';
              if (tag === 'select') return 'combobox';
              if (tag === 'textarea') return 'textbox';
              if (tag === 'input') {
                var type = String((el.getAttribute && el.getAttribute('type')) || 'text').toLowerCase();
                if (type === 'checkbox') return 'checkbox';
                if (type === 'radio') return 'radio';
                if (type === 'submit' || type === 'button' || type === 'reset' || type === 'image') return 'button';
                return 'textbox';
              }
              return 'passage';
            }
            function boxOf(el) {
              var rect = el.getBoundingClientRect();
              if (!rect || !(rect.width > 0 && rect.height > 0)) return null;
              return { x: rect.left, y: rect.top, width: rect.width, height: rect.height };
            }
            // Registry identity belongs to this document. A copied attribute or a new document
            // cannot make a stale handle address a different node.
            var registry = window.__crabElementHandlesV2;
            if (!registry || registry.document !== document) {
              var generation = (window.crypto && window.crypto.randomUUID)
                ? window.crypto.randomUUID().replace(/-/g, '')
                : Date.now().toString(36) + Math.random().toString(36).slice(2);
              registry = { document: document, prefix: 'eh_' + generation + '_', next: 1,
                           byElement: new WeakMap(), byHandle: new Map() };
              window.__crabElementHandlesV2 = registry;
            }
            registry.byHandle.forEach(function (node, handle) {
              if (!node.isConnected || node.ownerDocument !== document) registry.byHandle.delete(handle);
            });
            function handleFor(el) {
              var current = registry.byElement.get(el);
              if (current) return current;
              var minted = registry.prefix + registry.next++;
              registry.byElement.set(el, minted);
              registry.byHandle.set(minted, el);
              if (el.setAttribute) el.setAttribute('data-crab-h', minted);
              return minted;
            }
            function visible(el, box) {
              if (!box || !el.isConnected) return false;
              for (var node = el; node; node = node.parentElement) {
                var style = window.getComputedStyle(node);
                if (style.visibility === 'hidden' || style.visibility === 'collapse'
                    || style.display === 'none' || parseFloat(style.opacity || '1') <= 0) return false;
              }
              return true;
            }
            function enabled(el) {
              return !el.disabled && !(el.matches && el.matches(':disabled'))
                && !(el.closest && el.closest('[inert],[aria-disabled="true"]'));
            }
            function editable(el) {
              if (!enabled(el) || el.readOnly || (el.closest && el.closest('[aria-readonly="true"]'))) return false;
              if (el.isContentEditable) return true;
              var tag = String(el.tagName || '').toLowerCase();
              if (tag === 'textarea') return true;
              if (tag !== 'input') return false;
              var type = String(el.type || 'text').toLowerCase();
              return ['text','search','email','password','tel','url','number'].indexOf(type) !== -1;
            }
            """

    /// A Swift string as a **JS string literal**.
    ///
    /// Used for the one value that is neither ours nor a number: a handle an agent passed in. A handle is
    /// validated only by prefix, so it is untrusted text as far as this string is concerned, and splicing
    /// it raw into a script would let a crafted handle close the literal and run. JSON's string encoding
    /// is a subset of JavaScript's literal syntax, so encoding through it is escaping that is already
    /// correct rather than a hand-rolled table.
    static func jsStringLiteral(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The script that re-derives **one** element's current box, by the handle the read assigned it.
    ///
    /// ### Why re-derive rather than remember
    ///
    /// The read that handed out the handle also reported a box, and that box may be stale by the time a
    /// caller acts: the page may have scrolled or re-laid-out in between. So the box is measured *here*,
    /// in the same walk that resolves the handle, which is the only way the position and the element are
    /// guaranteed to belong to the same moment. Re-deriving is a correctness step, not an optimisation.
    ///
    /// A per-document registry resolves opaque handles to node identity. Copied DOM attributes do
    /// not transfer that identity. The script scrolls the node, checks geometry across frames, and
    /// reports visibility, hit testing and editability before the controller decides to send input.
    static func elementBoxScript(nonce: String, handle: String) -> String {
        """
        (function () {
          try {
        \(elementHelpersJS)
            var wanted = \(jsStringLiteral(handle));
            var el = registry.byHandle.get(wanted);
            var completed = false;
            function report(slot) {
              if (completed) return;
              completed = true;
              console.log('\(EngineElementBoxReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
            }
            if (!el || !el.isConnected || el.ownerDocument !== document) {
              report({ found: false }); return;
            }
            // Scroll only when the element is **not already in view**. An unconditional
            // `scrollIntoView` moved fixed/sticky chrome — a video player's control bar is the measured
            // case — and the two-frame stability check then refused a button that a person could click
            // (`FIELD-NOTES-4.md` F7's cousin). Scrolling something already visible is a side effect
            // with no benefit.
            var initial = boxOf(el);
            var inView = !!initial && initial.x >= 0 && initial.y >= 0
              && initial.x + initial.width <= window.innerWidth
              && initial.y + initial.height <= window.innerHeight;
            if (!inView) {
              try { el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' }); } catch (e) {}
            }
            var before = boxOf(el);
            function measure() {
              try {
                if (!el.isConnected || el.ownerDocument !== document) { report({ found: false }); return; }
                var box = boxOf(el);
                if (!box) { report({ found: false }); return; }
                var stable = !!before && Math.abs(before.x - box.x) < 0.5 && Math.abs(before.y - box.y) < 0.5
                  && Math.abs(before.width - box.width) < 0.5 && Math.abs(before.height - box.height) < 0.5;
                var x = box.x + box.width / 2, y = box.y + box.height / 2;
                var hit = document.elementFromPoint(x, y);
                report({ found: true, role: roleOf(el), box: box, nativeControl: nativeControlOf(el),
                         isVisible: visible(el, box), isEnabled: enabled(el), isEditable: editable(el),
                         receivesEvents: !!hit && (hit === el || el.contains(hit)), isStable: stable });
              } catch (e) { report({ found: false }); }
            }
            // Background tabs can throttle animation frames, so the timer also completes the read.
            if (window.requestAnimationFrame) window.requestAnimationFrame(function () { window.requestAnimationFrame(measure); });
            window.setTimeout(measure, 50);
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the call times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // acted on it and how.
          }
        })();
        """
    }

    /// A bounded ancestor walk finds a semantic control or the nearest passage. No input event,
    /// scrolling, field value, or guessed generic button is used to create this context.
    static func elementAtPointScript(nonce: String, point: EnginePoint) -> String {
        guard point.x.isFinite, point.y.isFinite, point.x >= 0, point.y >= 0 else { return "" }
        return """
        (function () {
          try {
        \(elementHelpersJS)
            function report(value) {
              console.log('\(EngineElementAtPointReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(value));
            }
            var hit = document.elementFromPoint(\(point.x), \(point.y));
            if (!hit) { report({ found: false }); return; }
            function interactive(el) {
              var tag = String(el.tagName || '').toLowerCase();
              var role = String((el.getAttribute && el.getAttribute('role')) || '').trim().toLowerCase();
              return roles.indexOf(role) !== -1 || el.isContentEditable
                || (tag === 'a' && !!el.getAttribute('href')) || tag === 'button'
                || tag === 'select' || tag === 'textarea' || (tag === 'label' && nativeControlOf(el))
                || (tag === 'input' && String(el.type || 'text').toLowerCase() !== 'hidden');
            }
            var target = null, node = hit, depth = 0;
            for (; node && depth <= 6; node = node.parentElement, depth++) {
              if (interactive(node)) { target = node; break; }
            }
            var role;
            if (target) { role = roleOf(target); }
            else {
              target = hit;
              var passages = ['p','li','blockquote','pre','h1','h2','h3','h4','h5','h6','article','section','figure','figcaption','td','th'];
              for (node = hit, depth = 0; node && depth <= 6; node = node.parentElement, depth++) {
                if (passages.indexOf(String(node.tagName || '').toLowerCase()) !== -1) { target = node; break; }
              }
              role = 'passage';
            }
            var box = boxOf(target);
            if (!visible(target, box)) { report({ found: false }); return; }
            var label = target.getAttribute ? target.getAttribute('aria-label') : '';
            var text = String(label || target.innerText || target.textContent || '').replace(/\\s+/g, ' ').trim();
            text = Array.from(text).slice(0, 2048).join('');
            report({ found: true, handle: handleFor(target), role: role, text: text, box: box,
                     isEditable: editable(target), nativeControl: nativeControlOf(target) });
          } catch (e) {}
        })();
        """
    }

    /// The script that asks the page to report the elements an agent can act on.
    ///
    /// ### What is addressable, in one readable list
    ///
    /// `a[href]`, `button`, `input` (**excluding `type=hidden`**), `select`, `textarea`, and any element
    /// carrying an interactive `role` — `button`, `link`, `textbox`, `checkbox`, `radio`, `menuitem`,
    /// `tab`, `combobox`, `switch`, `option`. **Only elements with a non-empty box are addressable**: a
    /// click needs a point, so an invisible element has nothing to offer, and including it would hand the
    /// caller a handle that cannot be used.
    ///
    /// ### Identity survives only while the document and node survive
    ///
    /// A document registry owns a random generation and monotonically increasing node numbers.
    /// WeakMap identity keeps surviving nodes stable; copied attributes, detached nodes and a later
    /// document cannot reuse a previous handle.
    ///
    /// ### The bound lives here
    ///
    /// As in ``distilledDOMScript(nonce:maxNodes:)``, `maxHandles` bounds the *structure* the script
    /// walks and `is_truncated` is reported inside the JSON, because a JSON body cut in transit is not
    /// JSON. The last check is honest at an exact fit: the (max + 1)th addressable element trips it, so a
    /// page with exactly `maxHandles` of them is not truncated.
    ///
    /// Nothing a page wrote is spliced into the *frame* — the interpolations are a minted UUID and one
    /// integer — and the page-authored strings travel inside the JSON body, which the relay treats as
    /// untrusted.
    static func elementHandlesScript(nonce: String, maxHandles: Int) -> String {
        """
        (function () {
          try {
            var doc = document;
        \(elementHelpersJS)
            var roleSelector = roles.map(function (r) { return '[role=' + r + ']'; }).join(',');
            var selector = 'a[href],button,input:not([type=hidden]),select,textarea,[contenteditable]:not([contenteditable=false]),' + roleSelector;

            // A field's **value** is the part of it a person can see and an agent needs back. `innerText`
            // alone reports nothing for an `<input>` and only the default text for a `<textarea>`, so a
            // written subject could not be read back (`FIELD-NOTES-4.md` F5). A password is the one
            // exception: its value is a secret with no legitimate read-back, so it stays a label.
            function textOf(el) {
              var tag = String(el.tagName || '').toLowerCase();
              var kind = String(el.type || (el.getAttribute && el.getAttribute('type')) || '').toLowerCase();
              var raw;
              if ((tag === 'input' || tag === 'textarea' || tag === 'select') && kind !== 'password') {
                raw = el.value;
              }
              if (raw === undefined || raw === null || raw === '') {
                raw = el.innerText || el.textContent || '';
              }
              var text = String(raw).replace(/\\s+/g, ' ').trim();
              // 200 characters is enough to name an element a person would recognise; anything longer is
              // prose, not a label, and would make the report cost more than the page is worth reading.
              return text.length > 200 ? text.slice(0, 200) : text;
            }

            // The handle table (minting, and why a number is never reused) is in `elementHelpersJS`,
            // above, because the selector probe must mint the *same* token for the *same* element:
            // two implementations of "what is this element called" would let a handle from a wait
            // resolve to a different node than a click.

            var elements = [];
            var truncated = false;
            var nodes = doc.querySelectorAll(selector);
            for (var i = 0; i < nodes.length; i++) {
              var el = nodes[i];
              if (el.tagName && el.tagName.toLowerCase() === 'input') {
                var kind = String((el.getAttribute && el.getAttribute('type')) || '').toLowerCase();
                if (kind === 'hidden') continue;
              }
              var box = boxOf(el);
              if (!visible(el, box)) continue;
              if (elements.length >= \(maxHandles)) { truncated = true; break; }
              elements.push({ handle: handleFor(el), role: roleOf(el), text: textOf(el), box: box, nativeControl: nativeControlOf(el) });
            }

            var report = { elements: elements, is_truncated: truncated };
            console.log('\(EngineElementHandlesReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(report));
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the read times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // read it and how.
          }
        })();
        """
    }

    /// The script that asks the page what a CSS selector currently matches.
    ///
    /// ### One question, three honest answers
    ///
    /// The report carries `invalid`, `matched` and `found` rather than a single boolean, because "is it
    /// there yet" has more than two truthful answers. `document.querySelector` throwing means the
    /// selector is not valid CSS (`invalid`); finding nothing means no match (`matched === false`);
    /// finding an element with a zero-area box means it is present but **not addressable**
    /// (`matched === true`, `found === false`). The last is the distinction §8's acting verbs care about:
    /// a click needs a point, so a hidden element is not "there" for the purpose of waiting to act on it,
    /// and a caller waiting on a spinner to vanish must be able to tell that from a selector that matches
    /// nothing.
    ///
    /// ### It reuses the shared helpers on purpose
    ///
    /// `boxOf`, `roleOf` and `handleFor` come from ``elementHelpersJS``, so an element matched here gets
    /// the **same role and the same handle** the element read would give it — a probe that minted its own
    /// handle would hand a caller a token `click` could not resolve. `handleFor` writes `data-crab-h` into
    /// the DOM exactly as the list script does, which is what keeps the wait and the act on the same
    /// element.
    ///
    /// ### The selector is data, never code
    ///
    /// It is an agent-supplied string, and it reaches `querySelector` **as a string value**
    /// (``jsStringLiteral``), so a crafted selector cannot close the literal and run. `querySelector`
    /// itself will still throw on invalid CSS — caught here and reported as `invalid`, never escaped.
    ///
    /// Nothing a page wrote is spliced into the *frame*: the interpolations are a minted UUID and the
    /// encoded selector, and the page-authored strings travel inside the JSON body, which the relay treats
    /// as untrusted.
    private static func selectorMatchScript(nonce: String, selector: String) -> String {
        """
        (function () {
          try {
        \(elementHelpersJS)
            var wanted = \(jsStringLiteral(selector));
            var el = null;
            var invalid = false;
            try {
              el = document.querySelector(wanted);
            } catch (e) {
              invalid = true;
            }
            var slot = { invalid: invalid, matched: false, found: false };
            if (el) {
              slot.matched = true;
              var box = boxOf(el);
              if (box) {
                slot.found = true;
                slot.handle = handleFor(el);
                slot.role = roleOf(el);
                slot.box = box;
              }
            }
            console.log('\(EngineSelectorMatchReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the probe times
            // out, which the wait reports as "the page did not answer" — and letting it escape would
            // tell the page that we looked at it and how.
          }
        })();
        """
    }

    /// The field read. Fixed script, nonce and JSON-encoded selector only — no caller code crosses.
    ///
    /// `value_length` is UTF-8 bytes, computed in the page because that is where the whole value is.
    /// The host applies the caller's byte cap afterwards and can therefore report a prefix honestly.
    static func fieldReadScript(nonce: String, selector: String) -> String {
        """
        (function () {
          try {
            var wanted = \(jsStringLiteral(selector));
            var byteLength = function (s) {
              try { return new TextEncoder().encode(String(s)).length; } catch (e) { return String(s).length; }
            };
            var all;
            try {
              all = document.querySelectorAll(wanted);
            } catch (e) {
              console.log('\(EngineFieldReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
                status: 'refused', selector: wanted, reason: 'invalid CSS selector'
              }));
              return;
            }
            var slot = { status: 'ok', selector: wanted, count: all.length };
            if (all.length === 0) {
              slot.status = 'noSuchField';
            } else if (all.length > 1) {
              slot.status = 'ambiguousField';
            } else {
              var el = all[0];
              var tag = (el.tagName || '').toLowerCase();
              var type = tag === 'input' ? String(el.type || 'text').toLowerCase() : null;
              slot.tag = tag;
              slot.type = type;
              if (tag === 'input' && (type === 'password' || type === 'file')) {
                slot.status = 'refused';
                slot.reason = 'password and file inputs are never read';
              } else if (tag === 'input' || tag === 'textarea') {
                slot.value = el.value == null ? '' : String(el.value);
                slot.value_length = byteLength(slot.value);
                if (type === 'checkbox' || type === 'radio') slot.checked = !!el.checked;
              } else if (tag === 'select') {
                slot.value = el.value == null ? '' : String(el.value);
                slot.value_length = byteLength(slot.value);
                slot.selected = Array.prototype.map.call(el.selectedOptions || [], function (o) { return String(o.value); });
              } else if (el.isContentEditable) {
                slot.value = el.innerText == null ? '' : String(el.innerText);
                slot.value_length = byteLength(slot.value);
              } else {
                slot.status = 'refused';
                slot.reason = 'not a form field';
              }
            }
            console.log('\(EngineFieldReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
          } catch (e) {
            // A page that throws simply does not report; the read times out rather than inventing
            // a field value.
          }
        })();
        """
    }

    /// The field write. Sets the platform value, dispatches `input` and `change` once each, then reads
    /// back and reports whether the page kept it. No framework model is touched.
    /// Asks a parent document where its child frame sits. Runs in the **parent**, so a cross-origin
    /// child is not a barrier: the iframe element belongs to the parent document.
    static func frameOffsetScript(nonce: String, name: String, url: String) -> String {
        """
        (function () {
          try {
            var wantedName = \(jsStringLiteral(name));
            var wantedURL = \(jsStringLiteral(url));
            var frames = document.querySelectorAll('iframe, frame');
            for (var i = 0; i < frames.length; i++) {
              var el = frames[i];
              var matches = (wantedName && el.name === wantedName)
                || (wantedURL && el.src === wantedURL);
              if (!matches) { continue; }
              var rect = el.getBoundingClientRect();
              console.log('\(EngineFrameOffsetReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
                nonce: '\(nonce)', found: true,
                x: rect.left + (el.clientLeft || 0),
                y: rect.top + (el.clientTop || 0)
              }));
              return;
            }
            console.log('\(EngineFrameOffsetReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
              nonce: '\(nonce)', found: false, x: 0, y: 0
            }));
          } catch (e) {
            // A document that throws simply does not report; the caller treats that as "offset
            // unavailable" rather than guessing a point.
          }
        })();
        """
    }

    static func fieldWriteScript(nonce: String, selector: String, value: String) -> String {        """
        (function () {
          try {
            var wanted = \(jsStringLiteral(selector));
            var wantedValue = \(jsStringLiteral(value));
            var byteLength = function (s) {
              try { return new TextEncoder().encode(String(s)).length; } catch (e) { return String(s).length; }
            };
            var all;
            try {
              all = document.querySelectorAll(wanted);
            } catch (e) {
              console.log('\(EngineFieldWriteReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
                status: 'refused', selector: wanted, events: [], verified: false,
                reason: 'invalid CSS selector'
              }));
              return;
            }
            var slot = { status: 'written', selector: wanted, count: all.length, events: [], verified: false };
            if (all.length === 0) {
              slot.status = 'noSuchField';
            } else if (all.length > 1) {
              slot.status = 'ambiguousField';
            } else {
              var el = all[0];
              var tag = (el.tagName || '').toLowerCase();
              var type = tag === 'input' ? String(el.type || 'text').toLowerCase() : null;
              slot.tag = tag;
              slot.type = type;
              var expected = wantedValue;
              var writable = true;
              if (tag === 'input') {
                if (type === 'password' || type === 'file') {
                  writable = false; slot.reason = 'password and file inputs are never written';
                } else if (type === 'submit' || type === 'button' || type === 'image' || type === 'reset') {
                  writable = false; slot.reason = 'button-like inputs are not writable fields';
                } else if (type === 'checkbox' || type === 'radio') {
                  var truthy = ['true', '1', 'on', 'checked', 'yes'];
                  var falsy = ['false', '0', 'off', '', 'no'];
                  var lower = String(wantedValue).toLowerCase();
                  if (truthy.indexOf(lower) >= 0) { el.checked = true; expected = 'true'; }
                  else if (falsy.indexOf(lower) >= 0) { el.checked = false; expected = 'false'; }
                  else { writable = false; slot.reason = 'checkbox and radio values must be true or false'; }
                } else {
                  el.value = wantedValue;
                  expected = wantedValue;
                }
              } else if (tag === 'textarea') {
                el.value = wantedValue;
                expected = wantedValue;
              } else if (tag === 'select') {
                if (el.multiple) {
                  var chosen = [];
                  try { chosen = JSON.parse(wantedValue); } catch (e) { chosen = [wantedValue]; }
                  if (!Array.isArray(chosen)) chosen = [String(chosen)];
                  Array.prototype.forEach.call(el.options || [], function (o) {
                    o.selected = chosen.indexOf(String(o.value)) >= 0;
                  });
                  expected = JSON.stringify(Array.prototype.map.call(el.selectedOptions || [], function (o) { return String(o.value); }));
                } else {
                  el.value = wantedValue;
                  expected = wantedValue;
                }
              } else {
                writable = false;
                slot.reason = 'not a writable form field (contenteditable is refused in v1)';
              }

              if (!writable) {
                slot.status = 'refused';
              } else {
                var fire = function (name) {
                  var event;
                  try { event = new Event(name, { bubbles: true, composed: true }); }
                  catch (e) { event = document.createEvent('Event'); event.initEvent(name, true, true); }
                  el.dispatchEvent(event);
                  slot.events.push(name);
                };
                fire('input');
                fire('change');

                var actual;
                if (tag === 'input' && (type === 'checkbox' || type === 'radio')) {
                  actual = String(!!el.checked);
                } else if (tag === 'select' && el.multiple) {
                  actual = JSON.stringify(Array.prototype.map.call(el.selectedOptions || [], function (o) { return String(o.value); }));
                } else {
                  actual = el.value == null ? '' : String(el.value);
                }
                slot.value_length = byteLength(wantedValue);
                slot.verified = actual === expected;
                if (!slot.verified) slot.reason = 'the page rewrote the field after input/change';
              }
            }
            console.log('\(EngineFieldWriteReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
          } catch (e) {
            // A page that throws does not report; the write times out rather than claiming success.
          }
        })();
        """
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
        }
        // A field event can synchronously open a dialog before reporting the write. Release the
        // tool now with an unknown outcome, leaving the actual dialog for an explicit response.
        let interruptions = Array(nativeInterruptions.values)
        nativeInterruptions.removeAll()
        interruptions.forEach { $0() }
    }

    func browserDidResetDialogState(_ b: CefBrowser) { pageDialogs.invalidate() }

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
            b.executeJavaScript(Self.selectionObserverScript())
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
                EngineElementAtPointReport.sentinel,
                EngineSelectorMatchReport.sentinel,
                EngineFieldReport.sentinel,
                EngineFieldWriteReport.sentinel,
                EngineSelectOptionReport.sentinel,
                EngineFrameOffsetReport.sentinel,
            ]
        ) else { return }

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
