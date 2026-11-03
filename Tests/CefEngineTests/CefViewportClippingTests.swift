import EngineBridge
import Foundation
import JavaScriptCore
import Testing

@testable import CefEngine

/// `in_viewport` / `is_clipped` on the two reporting scripts (`WS-R2`, v1).
///
/// The decision these pin is **where** the comparison happens: in the page, in CSS pixels, against the
/// rect the page itself measured. The engine converts a reported box to content-view points on the way
/// out (page zoom) and has no viewport to convert with it, so a comparison made in Swift would be a
/// native-space box against a CSS-space viewport — and every element on a zoomed page would read
/// clipped. That is why there is a script test rather than only a payload test: the space is the bug.
///
/// v1 is viewport intersection only. An element scrolled out of an inner scroll container still has a
/// box inside the viewport and reads unclipped; that limit is stated in the tool's note.
@Suite("Viewport intersection on element reads")
struct CefViewportClippingTests {

    /// A minimal document whose viewport the test sets and whose one element's rectangle it can move.
    ///
    /// `documentElement.clientWidth/clientHeight` is the rect the scripts are supposed to use, so it is
    /// a first-class part of the fixture rather than something the fallback hides. `window.innerWidth`
    /// is set too, and differently, so a test can prove which one the script read.
    private func context(width: Double = 800, height: Double = 600) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this;
        var reports = [];
        var console = { log: function (text) { reports.push(text); } };
        var location = { href: 'https://example.test/fixture' };
        var generation = 0;
        var crypto = { randomUUID: function () { return 'document-' + (++generation); } };
        window.setTimeout = function (callback) { callback(); };
        window.requestAnimationFrame = function (callback) { callback(); };
        window.getComputedStyle = function (el) { return el.style; };
        // Deliberately larger than the client box: `innerWidth` includes the scrollbar gutter, so a
        // script that read it would report a wider viewport than the page can lay content into.
        window.innerWidth = \(width + 20);
        window.innerHeight = \(height + 20);
        function makeNode(tag, rect, kids) {
          return {
            tagName: tag.toUpperCase(), id: '', children: kids || [],
            firstChild: null, nextSibling: null,
            rect: { x: rect.left, y: rect.top, left: rect.left, top: rect.top,
                    width: rect.width, height: rect.height },
            attrs: {},
            getAttribute: function (key) { return this.attrs[key] || null; },
            getBoundingClientRect: function () { return this.rect; }
          };
        }
        function makeDocument() {
          var doc = {};
          var el = {
            tagName: 'BUTTON', innerText: 'Go', textContent: 'Go', isConnected: true,
            ownerDocument: doc, parentElement: null, disabled: false, readOnly: false,
            style: { visibility: 'visible', display: 'block', opacity: '1' },
            rect: { left: 0, top: 0, width: 100, height: 24 }, attrs: {},
            getAttribute: function (key) { return this.attrs[key] || null; },
            setAttribute: function (key, value) { this.attrs[key] = value; },
            getBoundingClientRect: function () { return this.rect; },
            contains: function (hit) { return hit === this; },
            closest: function () { return null; },
            matches: function () { return false; }
          };
          doc.elements = [el];
          doc.querySelectorAll = function () { return this.elements; };
          doc.documentElement = {
            clientWidth: \(width), clientHeight: \(height), lang: 'en-GB'
          };
          doc.title = 'Fixture';
          doc.body = makeNode('body', { left: 0, top: 0, width: \(width), height: \(height) }, []);
          return doc;
        }
        var document = makeDocument();
        """)
        try #require(context.exception == nil, "the DOM fixture must initialize")
        return context
    }

    private func handles(_ context: JSContext) throws -> EngineElementHandles {
        context.evaluateScript(CefInjectedScripts.elementHandlesScript(nonce: "handles", maxHandles: 10))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineElementHandlesReport.parse(message)).handles
    }

    private func outline(_ context: JSContext) throws -> EngineDistilledDOM {
        context.evaluateScript(CefInjectedScripts.domOutlineScript(nonce: "outline", maxNodes: 10))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineDistilledDOMReport.parse(message)).dom
    }

    private func rect(_ context: JSContext, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        context.evaluateScript(
            "document.elements[0].rect = { left: \(x), top: \(y), width: \(width), height: \(height) };"
        )
    }

    // MARK: The element list

    /// A viewport smaller than the element: the element is neither fully visible nor unclipped, and the
    /// viewport is reported once so a caller can see *why* without a screenshot.
    @Test("an element larger than the viewport is not in the viewport and is clipped")
    func elementLargerThanViewport() throws {
        let context = try context(width: 400, height: 300)
        rect(context, 0, 0, 900, 100)

        let handles = try handles(context)
        let element = try #require(handles.elements.first)
        #expect(element.inViewport == false)
        #expect(element.isClipped == true)
        #expect(handles.viewport == EngineViewport(width: 400, height: 300))
    }

    /// The boundary: an element that fills the viewport exactly is fully visible. "Inside" is inclusive,
    /// so an element whose right/bottom edge lands on the viewport's edge is not clipped — otherwise the
    /// flag would call every full-bleed layout clipped by a rounding error.
    @Test("an element exactly filling the viewport is in it and not clipped")
    func elementExactlyFillingViewport() throws {
        let context = try context(width: 800, height: 600)
        rect(context, 0, 0, 800, 600)

        let element = try #require(try handles(context).elements.first)
        #expect(element.inViewport == true)
        #expect(element.isClipped == false)
    }

    /// One case per edge. Each moves a 100×24 element just outside one boundary; all four must read the
    /// same way, because a flag that only noticed the left edge would be worse than no flag.
    @Test("an element partly outside each edge is not in the viewport and is clipped")
    func partiallyOutsideEachEdge() throws {
        let viewportWidth = 800.0, viewportHeight = 600.0
        let cases: [(name: String, x: Double, y: Double)] = [
            ("above", 100, -1),
            ("below", 100, viewportHeight - 20),
            ("left", -1, 100),
            ("right", viewportWidth - 50, 100),
        ]
        for testCase in cases {
            let context = try context(width: viewportWidth, height: viewportHeight)
            rect(context, testCase.x, testCase.y, 100, 24)
            let element = try #require(try handles(context).elements.first)
            #expect(element.inViewport == false, "\(testCase.name) must not read as on the page")
            #expect(element.isClipped == true, "\(testCase.name) must read as clipped")
        }
    }

    /// The rect is the **client** box, not `innerWidth`: the fixture's `innerWidth` is 20 points wider
    /// than `clientWidth`, so a script reading the wrong one would call a 810-wide element unclipped.
    @Test("the viewport is the client box, so the scrollbar gutter is not counted as visible page")
    func clientBoxIsTheViewport() throws {
        let context = try context(width: 800, height: 600)
        rect(context, 0, 0, 810, 24)

        let handles = try handles(context)
        #expect(handles.viewport == EngineViewport(width: 800, height: 600))
        #expect(handles.elements.first?.isClipped == true, "810 does not fit the 800-point client box")
    }

    /// A document with no client box yet (mid-teardown, no root) must not read as a 0×0 viewport — that
    /// would call every element on the page clipped, which is a lie about the page. The fallback is
    /// `window.innerWidth`/`innerHeight`.
    @Test("a missing client box falls back to the window instead of reading every element clipped")
    func missingClientBoxFallsBack() throws {
        let context = try context(width: 800, height: 600)
        context.evaluateScript("document.documentElement.clientWidth = 0; document.documentElement.clientHeight = 0;")

        let handles = try handles(context)
        #expect(handles.viewport == EngineViewport(width: 820, height: 620))
        #expect(handles.elements.first?.inViewport == true)
    }

    /// The viewport is one fact about the read, so it rides **once**: on the report, never on a row.
    /// Repeating it per element would be a per-row cost for a per-result fact, and would invite a caller
    /// to believe two elements could have been measured against different viewports.
    @Test("the viewport is reported once per result, not on each element")
    func viewportIsReportedOnce() throws {
        let context = try context(width: 800, height: 600)
        context.evaluateScript(CefInjectedScripts.elementHandlesScript(nonce: "handles", maxHandles: 10))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        let body = try #require(message.split(separator: ":", maxSplits: 1).last.map(String.init))
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        )

        #expect(object["viewport"] != nil, "the result carries the rect the flags were judged against")
        let elements = try #require(object["elements"] as? [[String: Any]])
        #expect(elements.first?["viewport"] == nil, "a per-element copy is not the contract")
        #expect(elements.first?["in_viewport"] != nil)
        #expect(elements.first?["is_clipped"] != nil)
    }

    // MARK: The outline

    /// The outline script consumes a different helper block (no handle registry), so its viewport rule
    /// is its own wiring and is pinned here rather than assumed from the element list.
    @Test("the outline judges every node against one reported viewport")
    func outlineReportsTheSameFacts() throws {
        let context = try context(width: 400, height: 300)
        context.evaluateScript("""
        var child = makeNode('button', { left: 0, top: 0, width: 900, height: 100 }, []);
        document.body = makeNode('body', { left: 0, top: 0, width: 400, height: 300 }, [child]);
        """)

        let dom = try outline(context)
        let nodes = try #require(dom.outline)
        #expect(dom.viewport == EngineViewport(width: 400, height: 300))
        #expect(nodes.count == 2, "the body and its one child")

        let body = nodes[0]
        #expect(body.inViewport == true, "the body exactly fills the viewport")
        #expect(body.isClipped == false)

        let child = nodes[1]
        #expect(child.tag == "button")
        #expect(child.inViewport == false)
        #expect(child.isClipped == true)
    }

    /// The outline's boundary and its per-edge cases, so the two scripts cannot drift: one script saying
    /// "clipped" where the other says "visible" would make a handle and its outline row disagree.
    @Test("the outline agrees with the element list at the boundary and on each edge")
    func outlineAgreesWithTheElementList() throws {
        let cases: [(name: String, x: Double, y: Double, width: Double, height: Double, clipped: Bool)] = [
            ("exact", 0, 0, 800, 600, false),
            ("above", 100, -1, 100, 24, true),
            ("below", 100, 580, 100, 24, true),
            ("left", -1, 100, 100, 24, true),
            ("right", 750, 100, 100, 24, true),
        ]
        for testCase in cases {
            let context = try context(width: 800, height: 600)
            context.evaluateScript("""
            var child = makeNode('button', { left: \(testCase.x), top: \(testCase.y),
              width: \(testCase.width), height: \(testCase.height) }, []);
            document.body = makeNode('body', { left: 0, top: 0, width: 800, height: 600 }, [child]);
            """)
            let child = try #require(try outline(context).outline?.last)
            #expect(child.isClipped == testCase.clipped, "\(testCase.name)")
            #expect(child.inViewport == !testCase.clipped, "\(testCase.name)")
        }
    }

    /// The outline's own report shape: the viewport once, on the result.
    @Test("the outline reports its viewport once, on the result")
    func outlineViewportIsOnTheResult() throws {
        let context = try context(width: 800, height: 600)
        context.evaluateScript(CefInjectedScripts.domOutlineScript(nonce: "outline", maxNodes: 10))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        let body = try #require(message.split(separator: ":", maxSplits: 1).last.map(String.init))
        let object = try #require(
            try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
        )

        #expect(object["viewport"] != nil)
        let nodes = try #require(object["outline"] as? [[String: Any]])
        #expect(nodes.isEmpty == false)
        for node in nodes {
            #expect(node["viewport"] == nil, "the viewport belongs to the result, not to a node")
            #expect(node["in_viewport"] != nil)
            #expect(node["is_clipped"] != nil)
        }
    }
}
