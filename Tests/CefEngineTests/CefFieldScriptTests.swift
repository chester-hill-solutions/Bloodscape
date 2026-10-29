import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The fixed scripts that read and write one form field.
///
/// JavaScriptCore is enough for the script half: the page's DOM is replaced by a small object that
/// answers `querySelectorAll`, and the console channel by an array. What this proves is the part
/// that must not drift — the exact bytes of a hidden model, the password refusal, the ambiguous
/// count, the two dispatched events, and the honest `verified` read-back. The CEF delivery half is
/// verified live.
@MainActor
@Suite("Form field scripts")
struct CefFieldScriptTests {

    private func context() -> JSContext {
        let context = JSContext()!
        context.evaluateScript("""
            var reports = [];
            var console = { log: function (m) { reports.push(m); } };
            var TextEncoder = function () {};
            TextEncoder.prototype.encode = function (s) {
                var encoded = unescape(encodeURIComponent(String(s)));
                return { length: encoded.length };
            };
            var Event = function (name, options) {
                this.type = name;
                this.bubbles = options && options.bubbles;
                this.composed = options && options.composed;
            };
            function makeField(properties) {
                var field = {
                    tagName: properties.tagName || 'INPUT',
                    type: properties.type || 'text',
                    value: properties.value === undefined ? '' : properties.value,
                    checked: !!properties.checked,
                    isContentEditable: !!properties.isContentEditable,
                    events: [],
                    dispatchEvent: function (event) { this.events.push(event.type); }
                };
                if (properties.rewrite !== undefined) {
                    var stored = field.value;
                    Object.defineProperty(field, 'value', {
                        get: function () { return stored; },
                        set: function (next) { stored = properties.rewrite; }
                    });
                }
                return field;
            }
            var matches = {};
            var document = {
                querySelectorAll: function (selector) {
                    if (selector === '[') { throw new Error('invalid selector'); }
                    return matches[selector] || [];
                }
            };
            """)
        return context
    }

    private func report(_ context: JSContext, sentinel: String) -> [String: Any]? {
        guard let message = context.evaluateScript("reports.pop()")?.toString(),
              message.hasPrefix(sentinel),
              let colon = message.dropFirst(sentinel.count).firstIndex(of: ":") else { return nil }
        let body = String(message[message.index(after: colon)...])
        return try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
    }

    @Test("a hidden 15 KB textarea returns the exact bytes and whole length")
    func readsAHiddenTextarea() throws {
        let context = context()
        let value = String(repeating: #"{"template":"campaign"}"#, count: 700)
        context.setObject([value], forKeyedSubscript: "hiddenValue" as NSString)
        context.evaluateScript("""
            matches['#model'] = [makeField({ tagName: 'TEXTAREA', value: hiddenValue })];
            """)
        context.evaluateScript(
            CefEngineTab.fieldReadScript(nonce: "n1", selector: "#model")
        )
        let body = try #require(report(context, sentinel: EngineFieldReport.sentinel))
        #expect(body["status"] as? String == "ok")
        #expect(body["tag"] as? String == "textarea")
        #expect(body["value"] as? String == value)
        #expect(body["value_length"] as? Int == value.utf8.count)
    }

    @Test("a password field is refused by the script, not by a caller remembering to ask")
    func refusesPassword() throws {
        let context = context()
        context.evaluateScript("""
            matches['#pw'] = [makeField({ tagName: 'INPUT', type: 'password', value: 'secret' })];
            """)
        context.evaluateScript(CefEngineTab.fieldReadScript(nonce: "n2", selector: "#pw"))
        let body = try #require(report(context, sentinel: EngineFieldReport.sentinel))
        #expect(body["status"] as? String == "refused")
        #expect(body["value"] == nil, "a refused field must not carry the value")
    }

    @Test("an ambiguous selector reports the page's own count")
    func reportsAmbiguity() throws {
        let context = context()
        context.evaluateScript("""
            matches['.field'] = [makeField({}), makeField({}), makeField({})];
            """)
        context.evaluateScript(CefEngineTab.fieldReadScript(nonce: "n3", selector: ".field"))
        let body = try #require(report(context, sentinel: EngineFieldReport.sentinel))
        #expect(body["status"] as? String == "ambiguousField")
        #expect(body["count"] as? Int == 3)
    }

    @Test("a write sets the value, dispatches input and change once each, and verifies")
    func writesAndDispatchesBothEvents() throws {
        let context = context()
        context.evaluateScript("""
            matches['#model'] = [makeField({ tagName: 'TEXTAREA', value: 'old' })];
            """)
        context.evaluateScript(
            CefEngineTab.fieldWriteScript(nonce: "n4", selector: "#model", value: "new model")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["status"] as? String == "written")
        #expect(body["verified"] as? Bool == true)
        #expect(body["events"] as? [String] == ["input", "change"])
        #expect(context.evaluateScript("matches['#model'][0].value")?.toString() == "new model")
        #expect(context.evaluateScript("matches['#model'][0].events.join(',')")?.toString() == "input,change")
    }

    @Test("a page that rewrites the field yields verified false, not a false success")
    func reportsARewrite() throws {
        let context = context()
        context.evaluateScript("""
            matches['#model'] = [makeField({ tagName: 'INPUT', value: 'old', rewrite: 'rewritten' })];
            """)
        context.evaluateScript(
            CefEngineTab.fieldWriteScript(nonce: "n5", selector: "#model", value: "new")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["verified"] as? Bool == false)
        #expect((body["reason"] as? String)?.contains("rewrote") == true)
    }

    @Test("an invalid selector is refused rather than waiting out a timeout")
    func refusesAnInvalidSelector() throws {
        let context = context()
        context.evaluateScript(CefEngineTab.fieldReadScript(nonce: "n7", selector: "["))
        let body = try #require(report(context, sentinel: EngineFieldReport.sentinel))
        #expect(body["status"] as? String == "refused")
        #expect((body["reason"] as? String)?.contains("invalid CSS selector") == true)
    }

    @Test("a checkbox write is a boolean and is verified as one")
    func writesACheckbox() throws {
        let context = context()
        context.evaluateScript("""
            matches['#agree'] = [makeField({ tagName: 'INPUT', type: 'checkbox', checked: false })];
            """)
        context.evaluateScript(
            CefEngineTab.fieldWriteScript(nonce: "n6", selector: "#agree", value: "true")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["verified"] as? Bool == true)
        #expect(context.evaluateScript("matches['#agree'][0].checked")?.toBool() == true)
    }
}
