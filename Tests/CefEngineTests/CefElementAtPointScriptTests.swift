import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

@MainActor
@Suite("Point context uses the actual node and document identity")
struct CefElementAtPointScriptTests {
    private func context() throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this, reports = [], generation = 0, scrollCount = 0;
        var console = { log: function (text) { reports.push(text); } };
        var crypto = { randomUUID: function () { return 'document-' + (++generation); } };
        window.getComputedStyle = function (el) { return el.style; };
        window.setTimeout = function (callback) { callback(); };
        window.requestAnimationFrame = function (callback) { callback(); };
        function makeNode(tag, text, parent, attrs) {
          return {
            tagName: tag, type: 'text', innerText: text, textContent: text,
            attrs: attrs || {}, parentElement: parent || null, ownerDocument: document,
            isConnected: true, isContentEditable: false, disabled: false, readOnly: false,
            style: { display: 'block', visibility: 'visible', opacity: '1' },
            getAttribute: function (key) { return this.attrs[key] || null; },
            setAttribute: function (key, value) { this.attrs[key] = value; },
            getBoundingClientRect: function () { return { left: 10, top: 20, width: 100, height: 30 }; },
            matches: function () { return false; }, closest: function () { return null; },
            contains: function (other) { for (; other; other = other.parentElement) { if (other === this) return true; } return false; },
            scrollIntoView: function () { scrollCount++; }
          };
        }
        function makeDocument() {
          return {
            elements: [], hit: null,
            querySelectorAll: function () { return this.elements; },
            elementFromPoint: function (x, y) {
              this.lastPoint = [x, y];
              return x < 0 || y < 0 || x >= 800 || y >= 600 ? null : this.hit;
            }
          };
        }
        var document = makeDocument();
        var button = makeNode('BUTTON', 'Save draft 🦀');
        var icon = makeNode('SPAN', 'icon', button);
        document.elements = [button]; document.hit = icon;
        """)
        try #require(context.exception == nil)
        return context
    }

    private func read(_ context: JSContext, point: EnginePoint = .init(x: 12, y: 34)) throws -> EngineElementAtPointReport {
        context.evaluateScript(CefInjectedScripts.elementAtPointScript(nonce: "point", point: point))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineElementAtPointReport.parse(message))
    }

    @Test("an icon resolves to its semantic control with the same handle as the ordinary element read")
    func interactiveAncestorSharesHandle() throws {
        let context = try context()
        context.evaluateScript(CefInjectedScripts.elementHandlesScript(nonce: "list", maxHandles: 10))
        let list = try #require(context.evaluateScript("reports.pop()")?.toString())
        let existing = try #require(EngineElementHandlesReport.parse(list)?.handles.elements.first)
        let target = try #require(try read(context).element)
        #expect(target.handle == existing.handle)
        #expect(target.role == "button")
        #expect(target.text == "Save draft 🦀")
        #expect(context.evaluateScript("document.lastPoint.join(',')")?.toString() == "12,34")
        #expect(context.evaluateScript("scrollCount")?.toInt32() == 0)
    }

    @Test("plain nested text reports the nearest passage and keeps that role on a later box read")
    func passageIsNotAnInventedButton() throws {
        let context = try context()
        context.evaluateScript("""
        var paragraph = makeNode('P', 'The nearby passage.');
        document.hit = makeNode('SPAN', 'nearby', paragraph);
        """)
        let passage = try #require(try read(context).element)
        #expect(passage.role == "passage")
        #expect(passage.text == "The nearby passage.")
        context.evaluateScript(CefInjectedScripts.elementBoxScript(nonce: "box", handle: passage.handle))
        let box = try #require(context.evaluateScript("reports.pop()")?.toString())
        #expect(EngineElementBoxReport.parse(box)?.slot.element?.role == "passage")
    }

    @Test("the ancestor walk is bounded and an off-viewport point reports no hit")
    func boundedWalkAndViewport() throws {
        let context = try context()
        context.evaluateScript("""
        var nested = button;
        for (var i = 0; i < 8; i++) nested = makeNode('SPAN', 'deep text', nested);
        document.hit = nested;
        """)
        #expect(try read(context).element?.role == "passage")
        #expect(try read(context, point: .init(x: 900, y: 34)).element == nil)
        #expect(CefInjectedScripts.elementAtPointScript(nonce: "invalid", point: .init(x: .nan, y: 0)).isEmpty)
    }

    @Test("point handles change with the document and Unicode context remains bounded")
    func documentIdentityAndTextBound() throws {
        let context = try context()
        let original = try #require(try read(context).element?.handle)
        context.evaluateScript("""
        document = makeDocument();
        document.hit = makeNode('P', new Array(3001).join('🦀'));
        """)
        let next = try #require(try read(context).element)
        #expect(next.handle != original)
        #expect(next.role == "passage")
        #expect(next.text.unicodeScalars.count == 2_048)
        #expect(next.text.hasSuffix("🦀"))
    }

    @Test("a field label is context, while its private current value is never read")
    func fieldContextOmitsValue() throws {
        let context = try context()
        context.evaluateScript("""
        document.hit = makeNode('INPUT', '', null, { 'aria-label': 'Account secret', type: 'password' });
        document.hit.type = 'password';
        document.hit.value = 'do not report this';
        """)
        let field = try #require(try read(context).element)
        #expect(field.role == "textbox")
        #expect(field.text == "Account secret")
        #expect(!field.text.contains("do not report"))
        #expect(field.isEditable)
    }
}
