import EngineBridge
import Foundation

/// The fixed JavaScript the CEF backend injects into a page.
///
/// These are pure string builders. They own the **agreement** between each script and its report
/// parser in `EngineBridge`, and they are tested with JavaScriptCore without a browser. Keeping them
/// here leaves `CefEngineTab` to orchestrate CEF — lifecycle, relay, input, capture — instead of also
/// being the place every script is written.
///
/// Nothing a page wrote is interpolated into a script: the only values are minted nonces, counts,
/// element handles, and caller strings encoded by ``jsStringLiteral(_:)``. Page-authored text travels
/// back inside a JSON body, which the relays treat as untrusted.
enum CefInjectedScripts {
    /// The script that asks the page to report itself.
    ///
    /// `innerText` rather than `textContent`, and that is the whole point of the verb: it is the
    /// rendered text a person would see. `textContent` would hand an agent the contents of
    /// `display: none` elements, of `<script>` bodies and of collapsed whitespace — a navigation
    /// menu would read as though every item were on screen and every hidden field were visible.
    ///
    /// It reports through **`console.log`**, on the channel described in ``CefPageTextRelay``, and it
    /// carries the sentinel that marks a report as ours, the nonce that ties it to this read, the
    /// page's own count of its whole text, the byte offset this slice starts at, and the document's
    /// mutation generation (DEC-21):
    ///
    ///     <sentinel><nonce>:<totalBytes>:<offset>:<mutationGen>:<text>
    ///
    /// ### Bytes, not code units
    ///
    /// `offset` is a **byte** offset into the page's UTF-8 text, while JavaScript strings are UTF-16
    /// and `.slice()` counts code units. Slicing a JS string by a byte offset would silently
    /// misalign on any accented letter, curly quote or em dash. So the text is encoded **once** with
    /// `TextEncoder`, the byte array is sliced, and the slice is decoded with `TextDecoder`. The
    /// decoder runs in `stream` mode only when the window stops before the document does: an
    /// incomplete trailing sequence is then buffered rather than repaired into `U+FFFD`, and the
    /// next read starts on the boundary. The final window is decoded whole, so the document's last
    /// character is never dropped.
    ///
    /// ### A hostile offset is advanced, not repaired
    ///
    /// An offset that lands inside a UTF-8 sequence advances to the next character boundary (at most
    /// three bytes — a sequence is at most four, so only its last byte can be the one landed on)
    /// rather than letting the decoder emit a replacement character. A caller paging by
    /// `next_offset` never hits this; a hostile or stale one gets a boundary and is told where the
    /// slice really started in the `offset` header field.
    ///
    /// ### The token is checked before the slice
    ///
    /// `expectedMutationGen` is `-1` when the caller sent no token (a first read, never refused).
    /// A non-negative token that does not match the page's current generation makes the script
    /// report **no text** — the header still carries the current generation and the offset, so the
    /// caller is refused with the token it must retry against. That check happening before the
    /// slice is the difference between "refused" and "silently handed a slice of a different
    /// document".
    ///
    /// The page's count is what lets a caller tell "this page is 8 kB" from "we stopped reading at
    /// 8 kB", and it is also how a report the *transport* cut short is detectable — so the text is
    /// sliced to a byte budget **plus one byte**, since anything longer than the budget is proof
    /// there was more. A character can be several bytes, so the decoder may drop the partial tail
    /// instead of filling the extra byte; `next_offset` is then computed from the bytes actually
    /// returned, not from the budget.
    ///
    /// Nothing a page wrote is ever spliced into this string: the interpolation is a minted UUID,
    /// four integers, the option-list threshold and a boolean. The collapse summary is built at run
    /// time from the page's own name attribute and our count, and it travels back inside the page
    /// text, which the relay treats as untrusted and caps on its own side.
    /// Long `<select>` option lists are collapsed by default: a country-code or saved-list picker can
    /// be most of a form's text while carrying almost none of its meaning. The threshold is high
    /// enough to leave ordinary short pickers alone and low enough to catch the lists that dominate.
    static let optionListCollapseThreshold = EnginePageText.optionListCollapseThreshold

    static func reportScript(
        nonce: String,
        offset: Int = 0,
        maxBytes: Int,
        expectedMutationGen: Int? = nil,
        includeOptionLists: Bool = false
    ) -> String {
        let expected = expectedMutationGen.map(String.init) ?? "-1"
        let includeOptions = includeOptionLists ? "true" : "false"
        return """
        (function () {
          try {
            var root = document.body || document.documentElement;
            var text = String(root ? (root.innerText || '') : '');
            // Collapse long option lists in place in the rendered string. The DOM is not mutated:
            // the select's own innerText is the exact substring `innerText` produced for it, so the
            // replacement is local to this read and cannot change the page or its mutation token.
            if (!\(includeOptions) && root && root.querySelectorAll) {
              var selects = root.querySelectorAll('select');
              for (var i = 0; i < selects.length; i++) {
                var select = selects[i];
                var count = select && select.options ? select.options.length : 0;
                if (count <= \(optionListCollapseThreshold)) continue;
                var selectText = String(select.innerText || '');
                if (!selectText) continue;
                var at = text.indexOf(selectText);
                if (at < 0) continue;
                var name = '';
                if (select.getAttribute) {
                  name = select.getAttribute('name') || select.getAttribute('id') || '';
                }
                name = String(name).replace(/\\s+/g, ' ').trim();
                if (name.length > 80) name = name.slice(0, 80);
                var summary = '[select' + (name ? ' ' + name : '') + ': ' + count
                  + ' options collapsed]';
                text = text.slice(0, at) + summary + text.slice(at + selectText.length);
              }
            }
            var encoder = window.TextEncoder ? new TextEncoder() : null;
            var decoder = window.TextDecoder ? new TextDecoder() : null;
            var generation = (typeof window.__crabMutationGen === 'number') ? window.__crabMutationGen : 0;
            var expected = \(expected);
            var requested = \(offset);
            var budget = \(maxBytes);
            // Both halves are required for a byte read: an encoder without a decoder would slice
            // bytes it cannot turn back into text and report an empty page. Without both, the count
            // and the offset are UTF-16 code units instead of bytes. That fallback is
            // self-consistent, so a caller paging by next_offset is not dropped or repeated — it is
            // only measured in a different unit.
            var bytes = (encoder && decoder) ? encoder.encode(text) : null;
            var total = bytes ? bytes.length : text.length;
            var start = requested > 0 ? requested : 0;
            if (start > total) start = total;
            if (bytes) {
              while (start < total && (bytes[start] & 0xC0) === 0x80) start += 1;
            }
            if (expected >= 0 && generation !== expected) {
              console.log('\(EnginePageTextReport.sentinel)' + '\(nonce)' + ':' + total + ':' + start + ':' + generation + ':');
              return;
            }
            var slice = '';
            if (!bytes) {
              slice = text.slice(start, start + budget + 1);
            } else {
              var end = Math.min(total, start + budget + 1);
              var windowBytes = bytes.subarray(start, end);
              // `stream` only when more of the document follows. An incomplete tail is buffered
              // (not turned into U+FFFD) and re-read from the boundary next time; the last window
              // is decoded whole so its final character is flushed, not buffered away.
              slice = decoder ? decoder.decode(windowBytes, { stream: end < total }) : '';
            }
            console.log('\(EnginePageTextReport.sentinel)' + '\(nonce)' + ':' + total + ':' + start + ':' + generation + ':' + slice);
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the read times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // read it and how.
          }
        })();
        """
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
    static func distilledDOMScript(nonce: String, maxNodes: Int) -> String {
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
    ///
    /// Each node also carries `in_viewport`/`is_clipped`, and the report carries the `viewport` they were
    /// judged against **once**, because that is one fact about the read rather than one per element. The
    /// rule and the rect are ``viewportHelpersJS``'s; the short version is viewport intersection only,
    /// computed in CSS pixels where the boxes are, so an element scrolled out of an inner scroll
    /// container still reads unclipped (`WS-R2`, v1).
    static func domOutlineScript(nonce: String, maxNodes: Int) -> String {
        """
        (function () {
          try {
            var considered = 0;
            var truncated = false;
            var nodes = [];
        \(viewportHelpersJS)
            // One rect for the whole report, measured before the walk: a scrollbar that appears
            // mid-walk must not make two rows of the same answer disagree about the viewport.
            var viewport = viewportRect();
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
              var fit = viewportFit({ x: r.left, y: r.top, width: r.width, height: r.height }, viewport);
              nodes.push({
                depth: depth,
                tag: String(el.tagName || '').toLowerCase(),
                id: el.id ? String(el.id) : null,
                classes: el.getAttribute('class') || null,
                role: el.getAttribute('role') || null,
                label: el.getAttribute('aria-label') || el.getAttribute('title') || null,
                text: ownText(el) || null,
                x: r.x, y: r.y, width: r.width, height: r.height,
                in_viewport: fit.inViewport, is_clipped: fit.isClipped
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
              viewport: viewport,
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

    /// The script that reports the page's text selection, installed on every settled load.
    ///
    /// It reports over the **console** channel the reads use, and it reports a **cleared** selection as
    /// `null` rather than staying silent — without that, an action bar built on the selection would
    /// float over text that is no longer selected after a click or a scroll.
    ///
    /// `mouseup` and `keyup` cover the two ways a person selects (a drag, and a keyboard range), both
    /// deferred a tick so the selection is settled by the time it is read. `scroll` clears, because the
    /// reported rectangle is viewport-relative and would otherwise point at the wrong place.
    static func selectionObserverScript() -> String {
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

    /// The viewport rect, and the one rule for judging a box against it.
    ///
    /// Kept apart from ``elementHelpersJS`` because the outline script needs this rule and nothing else
    /// from that block: pulling in the handle registry would install a mutation observer and set up a
    /// handle table for a read that addresses nothing. The two **reporting** scripts interpolate this
    /// constant; the list script gets it beside ``elementHelpersJS``.
    ///
    /// ### The comparison happens here, in the page, because of the space it is in
    ///
    /// Both values are **CSS pixels** — the space `boxOf`'s rectangle and `getBoundingClientRect` are in.
    /// That is the whole reason the two booleans are computed here rather than in Swift: the engine
    /// converts the reported box **and the viewport beside it** to content-view points on the way out
    /// (page zoom, see `CefViewportCoordinates`), so a comparison made above the bridge would be a second
    /// answer derived from two converted values — and the moment one of them was converted and the other
    /// not, every element on a zoomed page would read clipped. A boolean crosses the bridge needing no
    /// conversion at all.
    ///
    /// ### Which rect, and why
    ///
    /// `documentElement.clientWidth/clientHeight`: the box the page lays content into, which **excludes
    /// the scrollbar gutter**. `window.innerWidth/innerHeight` includes it, so an element running under
    /// a scrollbar would read unclipped although a click on the gutter does not reach the page. The
    /// fallback covers a document with no client box yet (mid-teardown, a frame with no root): a 0×0
    /// viewport would otherwise read every element on the page clipped, which is a lie about the page
    /// rather than a fact about the read.
    static let viewportHelpersJS = """
            function viewportRect() {
              var root = document.documentElement;
              var width = root ? root.clientWidth : 0;
              var height = root ? root.clientHeight : 0;
              if (!(width > 0)) width = window.innerWidth || 0;
              if (!(height > 0)) height = window.innerHeight || 0;
              return { width: width, height: height };
            }
            // **Viewport intersection only.** A box is clipped when any of its edges lies outside the
            // rect. An element scrolled out of an *inner* scroll container still has a box inside the
            // viewport and reads unclipped — v1 does not model ancestor clipping, and saying so is the
            // point of reporting the two facts separately rather than deriving one from the other.
            //
            // The rect is passed in rather than re-measured per element, so every element in one report
            // is judged against the same box even if a scrollbar appears mid-walk.
            //
            // A box of no extent is *inside* the rect it has nothing outside of, so a zero-area element
            // reads unclipped: its degenerate 0×0 box is what tells a caller it is not a target, and
            // "clipped" would be the wrong name for that. A missing box (unreachable in both reporting
            // scripts, which only report elements they measured) is nothing in the viewport and nothing
            // to clip.
            function viewportFit(box, viewport) {
              if (!box) return { inViewport: false, isClipped: false };
              var inside = box.x >= 0 && box.y >= 0
                && box.x + box.width <= viewport.width
                && box.y + box.height <= viewport.height;
              return { inViewport: inside, isClipped: !inside };
            }
            """

    /// The element-role vocabulary, the box rule, and the **handle table** the element scripts share.
    ///
    /// Extracted rather than written twice, because the list script, the box re-derivation and the
    /// selector probe must agree about what an element *is* and about what it is *called*: a role computed
    /// one way in the read and another way at click time would make the same element look like two
    /// different things. `roleOf` classifies semantic roles; `boxOf` measures geometry; the registry
    /// supplies one opaque document-scoped identity for each surviving node. Each rule lives once.
    ///
    /// The viewport rule is *not* here: ``viewportHelpersJS`` is its own constant, because the outline
    /// script needs that rule without the registry. Note that ``elementBoxScript(nonce:handle:)`` keeps
    /// its own inline in-view test, and deliberately: that one decides whether to **scroll** an element,
    /// which is a side effect on the page, not whether to report it as clipped.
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
            // The mutation generation (DEC-21): one counter per document, incremented once per
            // mutation batch. No records are kept and nothing is walked — the callback only counts —
            // so a page that mutates heavily costs O(1) here no matter how large its batches are.
            //
            // **Attributes are deliberately NOT observed**, and the reason is one line below this
            // block: `handleFor` stamps `data-crab-h` on every element it names, and an observer
            // that watched attributes would see our own stamping, increment on it, and thereby
            // self-trigger forever — every read would report a moving document. A class change or
            // a `<details>` toggle is a real mutation this counter will not see; that is the
            // accepted cost, and the element read itself (which re-walks visible elements) is what
            // catches visibility flips. Do not add `attributes: true` back without solving the
            // self-trigger — the fingerprint's `document_changed` silently becomes "always true".
            //
            // The guard is `typeof`, not truthiness: a generation of 0 is a legitimate state (a
            // document that has not mutated since the observer was installed), and `!window.__crabMutationGen`
            // would re-enter this block on every script and install one observer per read. A page
            // that forbids observation reports 0 forever, which reads as "never moved" — the
            // honest limit of asking a page that refuses to be asked.
            if (typeof window.__crabMutationGen !== 'number') {
              window.__crabMutationGen = 0;
              try {
                new MutationObserver(function () { window.__crabMutationGen += 1; })
                  .observe(document, { childList: true, characterData: true, subtree: true });
              } catch (e) { /* a page that forbids observation reports 0 forever */ }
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

    /// The script that reads one document's own scroll position, in its own CSS pixels.
    ///
    /// No input, no scrolling and no page mutation: this is a measurement, and it exists because a
    /// delivered wheel event cannot report whether it moved anything (`FIELD-NOTES-16.md` §3). The
    /// offsets are the document's `window`; an inner scroll container can move without changing them,
    /// which is why the result names the document it measured rather than claiming the whole page moved.
    ///
    /// Every number is coerced through `isFinite`, so a page that has replaced `window.scrollY` with
    /// something odd yields `0` rather than a JSON `null` that would fail the whole decode. `scrollingElement`
    /// is the standards-correct scroller; the two document elements are only a fallback for pages that
    /// predate it.
    static func scrollPositionScript(nonce: String) -> String {
        """
        (function () {
          try {
            var el = document.scrollingElement || document.documentElement || document.body;
            function finite(n) { return (typeof n === 'number' && isFinite(n)) ? n : 0; }
            console.log('\(EngineScrollPositionReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
              x: finite(Number(window.scrollX || window.pageXOffset || 0)),
              y: finite(Number(window.scrollY || window.pageYOffset || 0)),
              scroll_width: finite(el ? Number(el.scrollWidth || 0) : 0),
              scroll_height: finite(el ? Number(el.scrollHeight || 0) : 0),
              viewport_width: finite(Number(window.innerWidth || 0)),
              viewport_height: finite(Number(window.innerHeight || 0))
            }));
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports, and the read times
            // out. Letting it escape would tell the page that we measured it and how.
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
    /// A non-`nil` scope replaces that selector rather than narrowing it: the point is to reach a node
    /// the interactive list never contains (a file listing's text row), so the page runs the caller's
    /// selector and reports every visible match. The selector is spliced as a JS **string literal**, and
    /// a selector the page refuses is reported as `invalid_selector` rather than swallowed.
    ///
    /// Each element also carries its tag and own `id`/`name` when it has them, so a repeated row can be
    /// told apart by identity instead of by position.
    ///
    /// ### Is it on the page? (`WS-R2`, v1)
    ///
    /// Every element reports `in_viewport` and `is_clipped`, and the report carries the `viewport` they
    /// were judged against **once per result** — one fact about the read, not one per element. The rule
    /// and the rect live in ``viewportHelpersJS``: the comparison is made here, in **CSS pixels**, which
    /// is the space `boxOf` measures in, so a boolean crosses the bridge needing no conversion while the
    /// box beside it is converted to content-view points by `CefViewportCoordinates`.
    ///
    /// It is **viewport intersection only**: an element scrolled out of an inner scroll container still
    /// has a box inside the viewport and reads unclipped. That limit is stated in the tool's note as
    /// well, so a caller meets it before trusting the flag.
    ///
    /// The report also carries `mutation_gen`, the document's mutation generation (DEC-21): the
    /// number the change diff compares across an action and the settle loop polls until it stops
    /// moving. It is additive on the wire — an older report without it decodes as 0.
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
    /// Nothing a page wrote is spliced into the *frame*: the interpolations are a minted UUID, one
    /// integer, and — only for a scoped read — the caller's selector encoded as a **JS string literal**
    /// by ``jsStringLiteral(_:)``. The page-authored strings travel inside the JSON body, which the relay
    /// treats as untrusted.
    static func elementHandlesScript(nonce: String, maxHandles: Int, scopeSelector: String? = nil) -> String {
        let scope = scopeSelector == nil ? "null" : jsStringLiteral(scopeSelector!)
        return """
        (function () {
          try {
            var doc = document;
        \(elementHelpersJS)
        \(viewportHelpersJS)
            var roleSelector = roles.map(function (r) { return '[role=' + r + ']'; }).join(',');
            var selector = 'a[href],button,input:not([type=hidden]),select,textarea,[contenteditable]:not([contenteditable=false]),' + roleSelector;
            // A caller-supplied scope replaces the interactive selector rather than adding to it. That is
            // the point: a plain-text row is not interactive by any role, so narrowing *within* the
            // interactive set could never reach it. The scope is data, carried as a JS string literal.
            var scope = \(scope);
            if (scope !== null) selector = scope;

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
            // One rect for the whole report, measured before the walk: a scrollbar that appears
            // mid-walk must not make two elements of the same answer disagree about the viewport.
            var viewport = viewportRect();
            function identityOf(el) {
              function attribute(key) {
                try { return el.getAttribute ? (el.getAttribute(key) || null) : null; }
                catch (e) { return null; }
              }
              var tag = String(el.tagName || '').toLowerCase();
              return { tag: tag || null, id: attribute('id'), name: attribute('name') };
            }
            function hrefOf(el) {
              if (String(el.tagName || '').toLowerCase() !== 'a') return null;
              try {
                var v = String(el.href || '');
                return v ? v.slice(0, 2048) : null;
              } catch (e) { return null; }
            }
            var nodes;
            try {
              nodes = doc.querySelectorAll(selector);
            } catch (e) {
              // Valid JSON, not a throw: the page refused the selector and the caller must be able to
              // tell that from "the document has no such element". The generation rides even here —
              // a refusal is still a read of the page's state, and the settle loop treats every
              // report as a poll.
              console.log('\(EngineElementHandlesReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
                elements: [], is_truncated: false, invalid_selector: true,
                mutation_gen: window.__crabMutationGen, viewport: viewport
              }));
              return;
            }
            for (var i = 0; i < nodes.length; i++) {
              var el = nodes[i];
              if (el.tagName && el.tagName.toLowerCase() === 'input') {
                var kind = String((el.getAttribute && el.getAttribute('type')) || '').toLowerCase();
                if (kind === 'hidden') continue;
              }
              var box = boxOf(el);
              if (!visible(el, box)) continue;
              if (elements.length >= \(maxHandles)) { truncated = true; break; }
              var identity = identityOf(el);
              var fit = viewportFit(box, viewport);
              elements.push({
                handle: handleFor(el), role: roleOf(el), text: textOf(el), box: box,
                nativeControl: nativeControlOf(el),
                tag: identity.tag, id: identity.id, name: identity.name, href: hrefOf(el),
                in_viewport: fit.inViewport, is_clipped: fit.isClipped
              });
            }

            // `mutation_gen` is the document's mutation generation (DEC-21) as of this read — the
            // number the change diff compares and the settle loop polls. It is additive on the wire:
            // an older report without it decodes as 0, which reads as "a document that never moved".
            // `viewport` rides once, not per element: it is the rect the flags above were judged
            // against, and the same CSS-pixel rect for all of them.
            var report = {
              elements: elements, is_truncated: truncated,
              mutation_gen: window.__crabMutationGen, viewport: viewport
            };
            console.log('\(EngineElementHandlesReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(report));
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the read times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // read it and how.
          }
        })();
        """
    }

    /// The script that asks the page to report one table's data rows.
    ///
    /// ### What a data row is, and why that is the whole fix
    ///
    /// A row is a `tr` whose parent is **the table's own `tbody`**. That single property is what makes
    /// this verb worth having: a `tfoot` total is a `tr` whose parent is the `tfoot`, a header row's
    /// parent is the `thead`, and a nested table's rows have their own `tbody`. None of them is a child
    /// of the body scope, so none of them can be returned as data — no matter what a caller's selector
    /// would have matched (`FIELD-NOTES-12.md` §4: `#grid tr:nth-child(1)` picks up the footer because
    /// the footer row is the first child of *its* parent).
    ///
    /// The row selector is applied with `Element.matches` **to the rows that survived that rule**, never
    /// as a document-wide search. That is the second half of the same fix: `tr:nth-child(1)` can now
    /// only ever name a row inside the body scope, so a positional selector is safe here.
    ///
    /// A table built by script, or parsed as XHTML, may have no `tbody` at all; the table itself is then
    /// the row scope, and `thead`/`tfoot` rows are still excluded because their parent is the section
    /// rather than the table.
    ///
    /// ### Headers
    ///
    /// `thead th`, in column order. A table with no `thead` that declares its header inline falls back
    /// to the first row's cells — but **only when every one of them is a `th`**. A row-header row
    /// (`<th>Total</th><td>5</td>`) is data with a header cell, not a header row, and consuming it would
    /// silently drop a row. When the fallback does fire, that row *is* the headers and is not returned
    /// as data as well: the same row counted twice is the failure this read exists to avoid.
    ///
    /// ### The bound lives here
    ///
    /// As in ``elementHandlesScript(nonce:maxHandles:scopeSelector:)``, the answer is JSON, so a byte
    /// cap in transit would produce invalid JSON. The script therefore decides **per row** whether the
    /// row fits the remaining budget, and reports `next_offset`/`truncated` when it stops — and it only
    /// advances `next_offset` for rows it actually returned, so a page never starts mid-row.
    ///
    /// The **first** row of a read is returned even when it alone exceeds the budget. Without that, one
    /// pathological row would refuse every read of it and `next_offset` would stand still, which is a
    /// caller looping forever on the same offset rather than a bounded read.
    ///
    /// ### The refusal path is valid JSON
    ///
    /// A selector the page refuses, a selector that matches nothing and a selector that matches
    /// something which is not a table are three different answers, and each is reported as a status
    /// inside a well-formed body rather than as a throw. A throw would look exactly like a page that
    /// never answered, and `mutation_gen` rides even a refusal: the settle loop treats every report as
    /// a poll.
    ///
    /// Nothing a page wrote is spliced into the *frame*: the interpolations are a minted UUID, five
    /// integers and — only when the caller supplied them — two selectors encoded as JS **string
    /// literals** by ``jsStringLiteral(_:)``. The page-authored text travels inside the JSON body, which
    /// the relay treats as untrusted.
    static func tableScript(nonce: String, query: EngineTableQuery) -> String {
        let selector = query.selector.map(jsStringLiteral) ?? "null"
        let rowSelector = query.rowSelector.map(jsStringLiteral) ?? "null"
        return """
        (function () {
          try {
            var doc = document;
        \(elementHelpersJS)
            var wanted = \(selector);
            var rowWanted = \(rowSelector);
            var offset = \(query.offset);
            var limit = \(query.limit);
            var maxBytes = \(query.maxBytes);
            var withHandles = \(query.includeRowHandles ? "true" : "false");
            var encoder = window.TextEncoder ? new TextEncoder() : null;
            function bytesOf(value) {
              if (encoder) return encoder.encode(value).length;
              return String(value).length;
            }
            function report(status, headers, rows, rowCount, nextOffset, rowHandles, truncated) {
              console.log('\(EngineTableReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
                status: status, headers: headers, rows: rows, row_count: rowCount,
                next_offset: nextOffset, row_handles: rowHandles, truncated: truncated,
                mutation_gen: window.__crabMutationGen
              }));
            }
            // A refusal is a report like any other: valid JSON, the generation included, and no rows.
            // The caller is told which of the three refusals it was, because the repairs differ.
            function refuse(status) {
              report(status, [], [], 0, 0, [], false);
            }

            // The rendered text of a cell, whitespace-collapsed and cut at the read's cell ceiling.
            // `innerText` rather than `textContent` for the same reason the page-text read uses it: a
            // cell hidden from a person is not data they can see, and a cell longer than the ceiling is
            // prose in a table rather than a value.
            function textOf(node) {
              var raw = node.innerText === undefined ? '' : node.innerText;
              var text = String(raw).replace(/\\s+/g, ' ').trim();
              if (text.length <= \(EngineTable.cellCharacterLimit)) return text;
              var cut = text.slice(0, \(EngineTable.cellCharacterLimit));
              // Never leave half a surrogate pair: a lone high surrogate is not text, and a JSON body
              // carrying one is a body that may not decode — which would turn one long cell into a
              // read that never answers. The same care `capByBytes` takes with a half character.
              var last = cut.charCodeAt(cut.length - 1);
              if (last >= 0xD800 && last <= 0xDBFF) cut = cut.slice(0, cut.length - 1);
              return cut;
            }
            // The page's own span, as an integer. Absent, negative or unparseable means the HTML
            // default of 1; `0` is a legal `rowspan` ("to the end of the row group") and is reported as
            // the page wrote it rather than folded into the default.
            function spanOf(raw) {
              var n = parseInt(raw, 10);
              if (!isFinite(n) || n < 0) return 1;
              return n;
            }
            function cellElements(tr) {
              var out = [];
              var kids = tr.children || [];
              for (var i = 0; i < kids.length; i++) {
                var tag = String(kids[i].tagName || '').toLowerCase();
                if (tag === 'td' || tag === 'th') out.push(kids[i]);
              }
              return out;
            }
            function cellsOf(tr) {
              var elements = cellElements(tr);
              var out = [];
              for (var i = 0; i < elements.length; i++) {
                var node = elements[i];
                out.push({
                  text: textOf(node),
                  rowspan: spanOf(node.getAttribute ? node.getAttribute('rowspan') : null),
                  colspan: spanOf(node.getAttribute ? node.getAttribute('colspan') : null)
                });
              }
              return out;
            }

            var table = null;
            if (wanted === null) {
              table = doc.querySelector('table');
            } else {
              try {
                table = doc.querySelector(wanted);
              } catch (e) {
                refuse('invalid_selector'); return;
              }
              if (table && String(table.tagName || '').toLowerCase() !== 'table') {
                refuse('not_a_table'); return;
              }
            }
            if (!table) { refuse('no_such_table'); return; }

            // **The row scope.** A data row is a `tr` whose parent is one of this table's own `tbody`
            // elements. A `tfoot` row, a `thead` row and a nested table's row are each children of
            // something else, so the rule excludes all three without naming any of them.
            var scopes = [];
            var bodies = table.tBodies;
            if (bodies && bodies.length) {
              for (var b = 0; b < bodies.length; b++) scopes.push(bodies[b]);
            } else {
              scopes.push(table);
            }
            var dataRows = [];
            for (var s = 0; s < scopes.length; s++) {
              var scopeKids = scopes[s].children || [];
              for (var k = 0; k < scopeKids.length; k++) {
                if (String(scopeKids[k].tagName || '').toLowerCase() === 'tr') {
                  dataRows.push(scopeKids[k]);
                }
              }
            }

            // Headers first, from the unfiltered rows: the header row must be recognised before a row
            // selector can remove it, or a table whose header row matches the selector would report no
            // headers at all.
            var headers = [];
            var headCells = table.querySelectorAll ? table.querySelectorAll('thead th') : [];
            for (var h = 0; h < headCells.length; h++) headers.push(textOf(headCells[h]));
            if (headers.length === 0 && dataRows.length > 0) {
              var firstRow = cellElements(dataRows[0]);
              var allHeaderCells = firstRow.length > 0;
              for (var f = 0; f < firstRow.length; f++) {
                if (String(firstRow[f].tagName || '').toLowerCase() !== 'th') allHeaderCells = false;
              }
              if (allHeaderCells) {
                for (var g = 0; g < firstRow.length; g++) headers.push(textOf(firstRow[g]));
                // The fallback row *is* the headers. Returning it as data too would count the same row
                // twice, which is the class of error this read exists to remove.
                dataRows.shift();
              }
            }

            // The row selector is applied to the rows that already survived the same-`tbody` rule, with
            // the page's own `matches`. A selector the page refuses is a refusal, not an empty table.
            if (rowWanted !== null) {
              var kept = [];
              try {
                for (var r = 0; r < dataRows.length; r++) {
                  if (dataRows[r].matches(rowWanted)) kept.push(dataRows[r]);
                }
              } catch (e) {
                refuse('invalid_selector'); return;
              }
              dataRows = kept;
            }

            var total = dataRows.length;
            var start = offset > 0 ? offset : 0;
            if (start > total) start = total;
            var rows = [];
            var handles = [];
            var next = start;
            var used = 0;
            for (var i = start; i < total && rows.length < limit; i++) {
              var cells = cellsOf(dataRows[i]);
              var size = bytesOf(JSON.stringify(cells)) + 1;
              // The first row of a read is always returned whole: a budget that could refuse every row
              // would leave `next_offset` where it was and make a paging caller loop forever.
              if (rows.length > 0 && used + size > maxBytes) break;
              used += size;
              rows.push(cells);
              if (withHandles) handles.push({ handle: handleFor(dataRows[i]) });
              // Only a row that was actually returned moves the cursor, so `next_offset` is always a
              // row start and a partial row is never handed back as a whole one.
              next = i + 1;
            }

            report('ok', headers, rows, total, next, handles, next < total);
          } catch (e) {
            // Swallowed on purpose: a page that throws here simply never reports and the read times
            // out, which is the honest outcome — and letting it escape would tell the page that we
            // read it and how.
          }
        })();
        """
    }

    /// The script that searches a page's rendered text for a **literal** string.
    ///
    /// ### Why the search is here and not in the host
    ///
    /// The whole point of `grep_page` is that a large page is *not* returned so that someone else can
    /// search it: a 100 KB document sent across the bridge to be grepped costs the document, the byte
    /// cap and the copy. So the page walks its own `innerText` and reports only the bounded match
    /// list. `innerText` rather than `textContent`, for the same reason the page-text read uses it —
    /// a person's rendered text is the thing being searched, not hidden `<script>` bodies and
    /// collapsed whitespace.
    ///
    /// ### Literal, and that is a security decision
    ///
    /// There is no `RegExp` anywhere in this script. A caller-supplied pattern compiled against a
    /// page is a ReDoS surface (a page can be 100 KB of `a`s and a caller can send `(a+)+$`), and it
    /// is a capability this surface has not decided to grant. A query that *looks* like a regex is
    /// therefore searched for literally, which the tool's own summary says.
    ///
    /// ### Whitespace is collapsed once, before the search
    ///
    /// `innerText` carries newlines and runs of spaces from the layout. Collapsing them to one space
    /// makes a snippet a single readable line, and it makes `foo bar` find a sentence the page broke
    /// across two lines — which is what a person searching rendered text means. The consequence, said
    /// plainly: a query containing a newline or a double space will not match, because no such
    /// sequence survives the collapse.
    ///
    /// ### The bounds, and where they are applied
    ///
    /// Three, and all of them here, because the answer is JSON and a JSON body cut in transit is not
    /// JSON:
    ///
    ///   * `maxMatches` — how many matches are returned. The script keeps counting past it.
    ///   * `context` — ``EngineGrep/contextCharacterLimit`` characters either side of a match, so a
    ///     snippet locates a hit instead of reproducing the page. The cut is surrogate-safe: half of
    ///     a pair is not text, and a JSON body carrying a lone surrogate may not decode.
    ///   * `maxBytes` — the body budget, checked *before* a match is appended, so the body that is
    ///     sent is always the body that was measured.
    ///
    /// `total` is counted over the whole document regardless of any of the three, so "2 of 9" is a
    /// fact a caller can act on rather than a guess, and `truncated` is `matches.length < total` —
    /// computed from the two numbers it describes, so it cannot disagree with them.
    ///
    /// Nothing a page wrote is spliced into the *frame*: the interpolations are a minted UUID, three
    /// integers and the caller's query encoded as a JS **string literal** by ``jsStringLiteral(_:)``.
    /// The page-authored text travels inside the JSON body, which the relay treats as untrusted.
    static func grepPageScript(nonce: String, query: EngineGrepQuery) -> String {
        """
        (function () {
          try {
            var root = document.body || document.documentElement;
            var text = String(root ? (root.innerText || '') : '');
            // Collapsed once, for the whole search: see the note above on why a newline in the page
            // does not survive, and why that is the useful behaviour for rendered text.
            text = text.replace(/\\s+/g, ' ');
            var needle = \(jsStringLiteral(query.query));
            var maxMatches = \(query.maxMatches);
            var context = \(EngineGrep.contextCharacterLimit);
            var maxBytes = \(query.maxBytes);
            var encoder = window.TextEncoder ? new TextEncoder() : null;
            function bytesOf(value) {
              if (encoder) return encoder.encode(value).length;
              return String(value).length;
            }
            function report(matches, total) {
              console.log('\(EngineGrepReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify({
                matches: matches, total: total, truncated: matches.length < total
              }));
            }
            // An empty needle would match at every position and never advance the cursor. The
            // catalogue refuses it; this guard is what keeps a bypass from becoming a hang.
            if (!needle) { report([], 0); return; }

            // Never hand back half a surrogate pair: a lone half is not text, and a JSON body
            // carrying one may not decode — which would turn one long snippet into a read that
            // never answers. `atStart` is the cut that landed mid-pair on the left, `!atStart` the
            // one on the right.
            function clip(value, atStart) {
              if (!value) return value;
              var code = atStart ? value.charCodeAt(0) : value.charCodeAt(value.length - 1);
              if (atStart && code >= 0xDC00 && code <= 0xDFFF) return value.slice(1);
              if (!atStart && code >= 0xD800 && code <= 0xDBFF) return value.slice(0, value.length - 1);
              return value;
            }

            var matches = [];
            var total = 0;
            var used = 0;
            var collecting = true;
            var index = text.indexOf(needle);
            while (index >= 0) {
              total += 1;
              // The caller's window closes before the snippet is built, so a cut list costs nothing to
              // collect — and the count keeps going, which is what makes `truncated` actionable.
              if (collecting && matches.length >= maxMatches) collecting = false;
              if (collecting) {
                var start = index - context;
                if (start < 0) start = 0;
                var end = index + needle.length + context;
                if (end > text.length) end = text.length;
                var before = clip(text.slice(start, index), true);
                var after = clip(text.slice(index + needle.length, end), false);
                // The cost of this entry in the body, measured before it is appended: the braces, the
                // three keys and the JSON punctuation are a constant, and 32 bytes covers them.
                var cost = bytesOf(before) + bytesOf(needle) + bytesOf(after) + 32;
                if (used + cost > maxBytes) {
                  // Stop collecting, keep counting: `total` must stay the document's count even when
                  // the budget is what stopped the list, or `truncated` would be a smaller lie than
                  // the one it is meant to prevent.
                  collecting = false;
                } else {
                  used += cost;
                  matches.push({ before: before, match: text.slice(index, index + needle.length), after: after });
                }
              }
              index = text.indexOf(needle, index + needle.length);
            }
            report(matches, total);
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
    static func selectorMatchScript(nonce: String, selector: String) -> String {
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

    static func fieldWriteScript(
        nonce: String, selector: String, value: String, commit: Bool = false
    ) -> String {        """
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
                var options = el.options || [];
                function missingValues(values) {
                  return values.filter(function (value) {
                    return !Array.prototype.some.call(options, function (o) {
                      return String(o.value) === String(value);
                    });
                  });
                }
                function unmatchedReason(values) {
                  var shown = String(values.length === 1 ? values[0] : JSON.stringify(values));
                  if (shown.length > 96) shown = shown.slice(0, 96);
                  // The option **labels** are page-authored, so they stay out of an error message that
                  // reads as ours; the count is our own fact. `select_option` is where a label is used.
                  return 'no option has value ' + JSON.stringify(shown) + '; ' + options.length
                    + ' options exist — use select_option with the visible label';
                }
                if (el.multiple) {
                  var chosen = [];
                  try { chosen = JSON.parse(wantedValue); } catch (e) { chosen = [wantedValue]; }
                  if (!Array.isArray(chosen)) chosen = [String(chosen)];
                  var missing = missingValues(chosen);
                  if (missing.length > 0) {
                    writable = false;
                    slot.reason = unmatchedReason(missing);
                  } else {
                    Array.prototype.forEach.call(options, function (o) {
                      o.selected = chosen.indexOf(String(o.value)) >= 0;
                    });
                    expected = JSON.stringify(Array.prototype.map.call(el.selectedOptions || [], function (o) { return String(o.value); }));
                  }
                } else {
                  if (missingValues([wantedValue]).length > 0) {
                    // Writing `el.value` here would leave the control with **no selection**, and the
                    // page would post back an empty field — the failure in `FIELD-NOTES-9.md` §2.
                    // Refuse before mutating instead.
                    writable = false;
                    slot.reason = unmatchedReason([wantedValue]);
                  } else {
                    el.value = wantedValue;
                    expected = wantedValue;
                  }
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
                // `commit` is for forms that validate on **blur**, not on change: their validity flag
                // is only ever set by the blur handler, so a write that never blurs can never become
                // valid (`FIELD-NOTES-16.md` §5). Dispatched after `change` and before the read-back,
                // so `verified` describes the state a focused person's tab-away would have produced.
                if (\(commit ? "true" : "false")) fire('blur');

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

    /// Sets one checkbox/radio's boolean state, refusing anything that is not one.
    ///
    /// The guard is the point: `set_field(value: "true")` also works on a checkbox, but on a text
    /// field it would write the string `"true"`. This script resolves the selector, checks the tag and
    /// type **before** mutating, then dispatches `input`/`change` once each and reads the state back.
    /// The report is ``EngineFieldWriteReport``'s, so the wire shape is the one callers already know
    /// (`FIELD-NOTES-16.md` §4).
    static func checkFieldScript(nonce: String, selector: String, checked: Bool) -> String {
        return """
        (function () {
          try {
            var wanted = \(jsStringLiteral(selector));
            var want = \(checked);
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
              if (tag !== 'input' || (type !== 'checkbox' && type !== 'radio')) {
                slot.status = 'refused';
                slot.reason = 'not a checkbox or radio; use set_field for a text field';
              } else {
                // `want` is a boolean literal, not the string "true"/"false": assigning a string
                // would coerce "false" to truthy.
                el.checked = want;
                var fire = function (name) {
                  var event;
                  try { event = new Event(name, { bubbles: true, composed: true }); }
                  catch (e) { event = document.createEvent('Event'); event.initEvent(name, true, true); }
                  el.dispatchEvent(event);
                  slot.events.push(name);
                };
                fire('input');
                fire('change');
                slot.verified = !!el.checked === want;
                if (!slot.verified) {
                  slot.reason = 'the page rewrote the checked state after input/change';
                }
              }
            }
            console.log('\(EngineFieldWriteReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
          } catch (e) {
            // A page that throws does not report; the write times out rather than claiming success.
          }
        })();
        """
    }

    /// Assigns a file to one `<input type=file>` and reports whether the page kept it.
    ///
    /// The bytes are base64 in the injected source because the bridge carries text; the page sees a
    /// real `File` with the caller's name and MIME type and a `DataTransfer` assignment to
    /// `input.files`, then `input`/`change` once each. It is deliberately **not** `input.click()`:
    /// that would open the person's native panel, which the agent may not answer.
    static func fileUploadScript(
        nonce: String, selector: String, fileName: String, mimeType: String, base64: String
    ) -> String {
        """
        (function () {
          try {
            var wanted = \(jsStringLiteral(selector));
            var name = \(jsStringLiteral(fileName));
            var mime = \(jsStringLiteral(mimeType));
            var b64 = \(jsStringLiteral(base64));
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
              var type = tag === 'input' ? String(el.type || '').toLowerCase() : null;
              slot.tag = tag;
              slot.type = type;
              if (tag !== 'input' || type !== 'file') {
                slot.status = 'refused';
                slot.reason = 'not a file input';
              } else {
                try {
                  var binary = atob(b64);
                  var bytes = new Uint8Array(binary.length);
                  for (var i = 0; i < binary.length; i++) { bytes[i] = binary.charCodeAt(i); }
                  var file = new File([bytes], name, { type: mime });
                  var transfer = new DataTransfer();
                  transfer.items.add(file);
                  el.files = transfer.files;
                  var fire = function (eventName) {
                    var event;
                    try { event = new Event(eventName, { bubbles: true, composed: true }); }
                    catch (e) { event = document.createEvent('Event'); event.initEvent(eventName, true, true); }
                    el.dispatchEvent(event);
                    slot.events.push(eventName);
                  };
                  fire('input');
                  fire('change');
                  var got = el.files && el.files[0];
                  slot.value_length = got ? got.size : 0;
                  slot.verified = !!got && got.name === name && got.size === bytes.length;
                  if (!slot.verified) { slot.reason = 'the page did not keep the file'; }
                } catch (e) {
                  slot.status = 'refused';
                  slot.reason = 'the page refused the file input';
                }
              }
            }
            console.log('\(EngineFieldWriteReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
          } catch (e) {
            // A page that throws does not report; the upload times out rather than claiming success.
          }
        })();
        """
    }
}
