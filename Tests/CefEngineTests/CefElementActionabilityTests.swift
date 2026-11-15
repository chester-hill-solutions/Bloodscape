import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// Executes the production reporting scripts with a small DOM fixture. Renderer input delivery is
/// exercised by the live CEF smoke; these tests pin handle identity and the reported preconditions.
@MainActor
@Suite("Element identity and actionability")
struct CefElementActionabilityTests {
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
        function makeDocument() {
          var doc = {};
          var el = {
            tagName: 'INPUT', type: 'text', innerText: '', textContent: '', isConnected: true,
            ownerDocument: doc, parentElement: null, disabled: false, readOnly: false,
            style: { visibility: 'visible', display: 'block', opacity: '1' },
            rect: { left: 10, top: 20, width: 100, height: 24 }, attrs: {},
            getAttribute: function (key) { return this.attrs[key] || null; },
            setAttribute: function (key, value) { this.attrs[key] = value; },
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

    private func handles(_ context: JSContext, scope: String? = nil) throws -> [EngineElementHandles.Element] {
        context.evaluateScript(
            CefInjectedScripts.elementHandlesScript(nonce: "handles", maxHandles: 10, scopeSelector: scope)
        )
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineElementHandlesReport.parse(message)).handles.elements
    }

    private func box(_ context: JSContext, handle: String) throws -> EngineElementBoxSlot {
        context.evaluateScript(CefInjectedScripts.elementBoxScript(nonce: "box", handle: handle))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineElementBoxReport.parse(message)).slot
    }

    @Test("a control already inside the viewport is not scrolled before measurement")
    func visibleControlIsNotScrolled() throws {
        let context = try context()
        context.evaluateScript("window.innerWidth = 800; window.innerHeight = 600;")
        let handle = try #require(try handles(context).first?.handle)
        _ = try box(context, handle: handle)
        #expect(context.evaluateScript("document.elements[0].scrolled")?.toBool() != true,
                "scrolling a fixed control bar moved the target and made the stability check refuse a clickable button")
    }

    @Test("a control outside the viewport is scrolled into view before measurement")
    func offsetControlIsScrolled() throws {
        let context = try context()
        context.evaluateScript("window.innerWidth = 800; window.innerHeight = 600; document.elements[0].rect = { left: -200, top: 20, width: 100, height: 24 };")
        let handle = try #require(try handles(context).first?.handle)
        _ = try box(context, handle: handle)
        #expect(context.evaluateScript("document.elements[0].scrolled")?.toBool() == true)
    }

    @Test("a surviving element keeps its handle and the native target is scrolled before measurement")
    func survivingIdentity() throws {
        let context = try context()
        let first = try #require(try handles(context).first)
        #expect(try handles(context).first?.handle == first.handle)
        let element = try #require(try box(context, handle: first.handle).element)
        #expect(element.canType)
        #expect(context.evaluateScript("document.elements[0].scrolled")?.toBool() == true)
    }

    @Test("a new document never reuses the old document's handle")
    func navigationInvalidatesHandles() throws {
        let context = try context()
        let first = try #require(try handles(context).first)
        context.evaluateScript("document = makeDocument();")
        let next = try #require(try handles(context).first)
        #expect(next.handle != first.handle)
        #expect(try box(context, handle: first.handle).found == false)
    }

    @Test("copying the data attribute cannot transfer a handle to a replacement node")
    func copiedAttributeDoesNotTransferIdentity() throws {
        let context = try context()
        let first = try #require(try handles(context).first)
        context.evaluateScript("""
        var old = document.elements[0];
        var replacement = makeDocument().elements[0];
        old.isConnected = false;
        replacement.ownerDocument = document;
        replacement.attrs['data-crab-h'] = old.attrs['data-crab-h'];
        document.elements = [replacement]; document.hit = replacement;
        """)
        #expect(try box(context, handle: first.handle).found == false)
        #expect(try handles(context).first?.handle != first.handle)
    }

    @Test("a covered or disabled element remains identifiable but cannot be clicked")
    func coveredAndDisabled() throws {
        let context = try context()
        let handle = try #require(try handles(context).first?.handle)
        context.evaluateScript("document.hit = {}; document.elements[0].disabled = true;")
        let element = try #require(try box(context, handle: handle).element)
        #expect(!element.receivesEvents)
        #expect(!element.isEnabled)
        #expect(!element.isActionable)
        #expect(!element.canType)
    }

    @Test("a field reports its current value, and a password never does")
    func fieldValuesAreReadable() throws {
        let context = try context()
        context.evaluateScript("document.elements[0].value = 'Member update';")
        #expect(try handles(context).first?.text == "Member update",
                "an input's value is the part of it an agent has to be able to read back")

        context.evaluateScript("""
        document.elements[0].type = 'password';
        document.elements[0].value = 'hunter2';
        """)
        #expect(try handles(context).first?.text == "",
                "a password field's value is a secret, not a label")
    }

    @Test("a link reports its resolved href and a non-link reports none")
    func linkReportsHref() throws {
        let c = try context()
        c.evaluateScript("""
        var link = document.elements[0];
        link.tagName = 'A';
        link.innerText = 'Docs';
        link.textContent = 'Docs';
        link.href = 'https://example.com/docs';
        link.attrs = { href: '/docs' };
        """)
        let link = try #require(try handles(c).first)
        #expect(link.href == "https://example.com/docs")

        let fresh = try context()
        fresh.evaluateScript("window.innerWidth = 800; window.innerHeight = 600;")
        #expect(try handles(fresh).first?.href == nil)
    }

    @Test("a read-only field cannot receive text even when it can receive a click")
    func readOnlyField() throws {
        let context = try context()
        let handle = try #require(try handles(context).first?.handle)
        context.evaluateScript("document.elements[0].readOnly = true;")
        let element = try #require(try box(context, handle: handle).element)
        #expect(element.isActionable)
        #expect(!element.isEditable)
        #expect(!element.canType)
    }

    @Test("movement between the two measurements prevents an action")
    func movingElement() throws {
        let context = try context()
        let handle = try #require(try handles(context).first?.handle)
        context.evaluateScript("""
        var measurements = 0;
        document.elements[0].getBoundingClientRect = function () {
          return { left: ++measurements * 10, top: 20, width: 100, height: 24 };
        };
        """)
        let element = try #require(try box(context, handle: handle).element)
        #expect(!element.isStable)
        #expect(!element.isActionable)
    }

    @Test("an ancestor with zero opacity prevents a hidden field from being offered")
    func hiddenAncestor() throws {
        let context = try context()
        context.evaluateScript("document.elements[0].parentElement = { style: { opacity: '0' }, parentElement: null };")
        #expect(try handles(context).isEmpty)
    }

    // MARK: Scoped reads — the row that is text, not a control

    /// The default read answers "what can I act on", and a plain-text file row is not on that list. A
    /// scope is how a caller says "these nodes", and the report has to carry enough identity to tell
    /// one repeated row from its neighbour (`FIELD-NOTES-10.md` §1, `FIELD-NOTES-8.md` N7/N8).
    @Test("a scoped read makes a plain-text row addressable and reports its tag, id and name")
    func scopedReadAddressesPlainTextRow() throws {
        let context = try context()
        context.evaluateScript("""
        var row = document.elements[0];
        row.tagName = 'STRONG';
        row.type = '';
        row.innerText = 'Q3 report.xlsx';
        row.textContent = 'Q3 report.xlsx';
        row.attrs = { id: 'row-1', name: 'q3-report' };
        // The fixture's `querySelectorAll` is identity by default; make it answer only the scope so the
        // test also proves the selector reached the page's own parser.
        document.querySelectorAll = function (sel) { return sel === '.DNoYtb' ? this.elements : []; };
        """)

        #expect(try handles(context).isEmpty, "a plain row is not part of the interactive read")
        let elements = try handles(context, scope: ".DNoYtb")
        let row = try #require(elements.first)
        #expect(row.role == "passage")
        #expect(row.tag == "strong")
        #expect(row.id == "row-1")
        #expect(row.name == "q3-report")
        #expect(row.text == "Q3 report.xlsx")
    }

    /// A selector the page cannot parse is reported as its own fact. An empty list would tell the
    /// caller the document has no such row, which is the wrong repair.
    @Test("an invalid scope is reported as invalid, not as an empty page")
    func invalidScopeIsReported() throws {
        let context = try context()
        context.evaluateScript("document.querySelectorAll = function () { throw new Error('bad selector'); };")
        context.evaluateScript(
            CefInjectedScripts.elementHandlesScript(nonce: "bad", maxHandles: 10, scopeSelector: ".not(")
        )
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        let report = try #require(EngineElementHandlesReport.parse(message))
        #expect(report.handles.elements.isEmpty)
        #expect(report.handles.invalidSelector == true)
    }
}
