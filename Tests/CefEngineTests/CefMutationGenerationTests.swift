import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The mutation generation (DEC-21) — the one mechanism `document_changed`, the settle loop and the
/// read cursor all share, executed against the fake-DOM idiom `CefElementActionabilityTests` uses.
///
/// JavaScriptCore has no DOM, so the fixture owns what "observing" means: a `MutationObserver` fake
/// that records the options it was given and delivers records only for the mutation kinds those
/// options name — which is exactly the contract the real observer has, and exactly the part the
/// no-attributes rule depends on. The **self-trigger trap** is the load-bearing test: the handle
/// registry stamps `data-crab-h` on every element it names, and an observer that watched attributes
/// would increment on our own stamping and never stop. Here the stamping runs through the *real*
/// `handleFor` path, so the test asks the page the real question — does our own write reach the
/// counter? — rather than asserting on an option flag and hoping the wiring matches.
@MainActor
@Suite("The mutation generation")
struct CefMutationGenerationTests {
    private func context() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var reports = [];
        var console = { log: function (text) { reports.push(text); } };
        var generation = 0;
        var crypto = { randomUUID: function () { return 'document-' + (++generation); } };
        window.setTimeout = function (callback) { callback(); };
        window.requestAnimationFrame = function (callback) { callback(); };
        window.getComputedStyle = function (el) { return el.style; };
        // The observer fake. `observe` records the options verbatim; the notify helpers deliver a
        // record only to observers that asked for that mutation kind — the real observer's rule.
        var observers = [];
        var MutationObserver = function (callback) {
          this.observe = function (target, options) {
            observers.push({ callback: callback, options: options || {}, target: target });
          };
          this.disconnect = function () {};
        };
        function childListMutation() {
          observers.forEach(function (o) {
            if (o.options.childList) o.callback([{ type: 'childList', target: o.target }]);
          });
        }
        function attributeMutation(el, name) {
          observers.forEach(function (o) {
            if (o.options.attributes) o.callback([{ type: 'attributes', attributeName: name, target: el }]);
          });
        }
        function makeDocument() {
          var doc = {};
          var el = {
            tagName: 'INPUT', type: 'text', innerText: '', textContent: '', isConnected: true,
            ownerDocument: doc, parentElement: null, disabled: false, readOnly: false,
            style: { visibility: 'visible', display: 'block', opacity: '1' },
            rect: { left: 10, top: 20, width: 100, height: 24 }, attrs: {},
            getAttribute: function (key) { return this.attrs[key] || null; },
            // Every attribute write asks the fixture's question: would an observer that watches
            // attributes see this? The registry's own data-crab-h stamping goes through here.
            setAttribute: function (key, value) { this.attrs[key] = value; attributeMutation(this, key); },
            getBoundingClientRect: function () { return this.rect; },
            contains: function (hit) { return hit === this; },
            closest: function () { return null; },
            matches: function () { return false; },
            scrollIntoView: function () { this.scrolled = true; }
          };
          doc.elements = [el]; doc.hit = el;
          doc.querySelectorAll = function () { return this.elements; };
          doc.elementFromPoint = function () { return this.hit; };
          return doc;
        }
        var document = makeDocument();
        """)
        try #require(context.exception == nil, "the DOM fixture must initialize")
        return context
    }

    /// One element-handles read, parsed into the report the engine would consume.
    private func readHandles(_ context: JSContext) throws -> EngineElementHandles {
        context.evaluateScript(
            CefInjectedScripts.elementHandlesScript(nonce: "mutation", maxHandles: 10)
        )
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineElementHandlesReport.parse(message)).handles
    }

    @Test("the report carries the generation, and a child-list mutation moves it")
    func theCounterRidesTheReportAndIncrements() throws {
        let context = try context()
        #expect(try readHandles(context).mutationGen == 0, "a freshly observed document starts at zero")

        context.evaluateScript("childListMutation();")
        #expect(try readHandles(context).mutationGen == 1, "one mutation batch, one increment — O(1), no records")

        context.evaluateScript("childListMutation(); childListMutation();")
        #expect(try readHandles(context).mutationGen == 3, "the counter accumulates across reads, not resets per read")
    }

    /// **The self-trigger trap.** Reading handles stamps `data-crab-h` on every element named — the
    /// registry's own write — and that stamping must not reach the counter. The stamping here runs
    /// through the real `handleFor` path; `attributeMutation` is the fixture's faithful rendering of
    /// "an attribute record is delivered only to observers that asked for attributes".
    @Test("the registry's own data-crab-h stamping does not increment the generation")
    func stampingHandlesDoesNotSelfTrigger() throws {
        let context = try context()
        let first = try readHandles(context)
        #expect(first.elements.first?.handle.isEmpty == false)
        #expect(
            context.evaluateScript("document.elements[0].attrs['data-crab-h']")?.toString() == first.elements.first?.handle,
            "the fixture exercised the real stamping path — the attribute the observer must not see was written"
        )
        #expect(try readHandles(context).mutationGen == 0, "our own stamping left the counter alone")

        // And the direct question, so a future re-add of `attributes: true` fails *here* rather
        // than in the field: if the observer watched attributes, this call would increment.
        context.evaluateScript("attributeMutation(document.elements[0], 'data-crab-h');")
        #expect(try readHandles(context).mutationGen == 0, "no observer asked for attributes, so the stamping is invisible to the counter")

        // The options themselves, pinned: childList, characterData and subtree — and no attributes.
        let options = try #require(
            context.evaluateScript("JSON.stringify(observers[0].options)")?.toString()
        )
        #expect(options.contains("\"childList\":true"), "child-list mutations are the signal the diff exists for")
        #expect(options.contains("\"characterData\":true"), "a text swap with no new node is still a change")
        #expect(options.contains("\"subtree\":true"), "a menu appends deep in the body, not at the root")
        #expect(
            !options.contains("\"attributes\":true"),
            "attributes must stay unobserved: the registry's own data-crab-h stamping would self-trigger forever"
        )
    }

    /// Idempotence, and the trap inside it: a generation of **0 is a legitimate state**, so a
    /// truthiness guard (`!window.__crabMutationGen`) would re-install one observer per script. The
    /// handles script is spliced into every element-touching read, so this is not a corner — it is
    /// the difference between one observer and one per read.
    @Test("one observer per document, including while the counter reads zero")
    func theObserverIsInstalledOnce() throws {
        let context = try context()
        _ = try readHandles(context)
        _ = try readHandles(context)
        #expect(
            context.evaluateScript("observers.length")?.toInt32() == 1,
            "two reads on a document that never mutated must still install exactly one observer"
        )

        // After a real increment the guard is trivially safe; the zero case above is the one that
        // breaks naive guards, and it is already asserted. This pins the non-zero case too, so a
        // rewrite of the guard cannot pass by accident of ordering.
        context.evaluateScript("childListMutation();")
        _ = try readHandles(context)
        #expect(context.evaluateScript("observers.length")?.toInt32() == 1, "a moved generation re-runs no install either")
    }

    /// The generation is per-document: a navigation installs a fresh counter, which is why the diff
    /// compares for **inequality** and never for magnitude.
    ///
    /// A real navigation replaces the whole JS context, so the fixture models one by clearing the
    /// counter as well as the document — the counter and the observer both live on `window`, and
    /// what a fresh context means is precisely that neither survived.
    @Test("a new document starts a fresh counter")
    func aNewDocumentResetsTheCounter() throws {
        let context = try context()
        _ = try readHandles(context)
        context.evaluateScript("childListMutation();")
        #expect(try readHandles(context).mutationGen == 1)

        context.evaluateScript("document = makeDocument(); observers = []; window.__crabMutationGen = undefined;")
        #expect(try readHandles(context).mutationGen == 0, "the new document's observer starts counting from zero")
        #expect(context.evaluateScript("observers.length")?.toInt32() == 1)
    }
}
