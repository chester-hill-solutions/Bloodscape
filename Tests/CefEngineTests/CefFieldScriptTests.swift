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
                    multiple: !!properties.multiple,
                    options: properties.options || [],
                    selectedOptions: properties.selectedOptions || [],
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
                // A select's selectedOptions follow the flags the script sets, as the DOM's do.
                Object.defineProperty(field, 'selectedOptions', {
                    get: function () {
                        return (this.options || []).filter(function (o) { return o.selected; });
                    }
                });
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
            CefInjectedScripts.fieldReadScript(nonce: "n1", selector: "#model")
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
        context.evaluateScript(CefInjectedScripts.fieldReadScript(nonce: "n2", selector: "#pw"))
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
        context.evaluateScript(CefInjectedScripts.fieldReadScript(nonce: "n3", selector: ".field"))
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
            CefInjectedScripts.fieldWriteScript(nonce: "n4", selector: "#model", value: "new model")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["status"] as? String == "written")
        #expect(body["verified"] as? Bool == true)
        #expect(body["events"] as? [String] == ["input", "change"])
        #expect(context.evaluateScript("matches['#model'][0].value")?.toString() == "new model")
        #expect(context.evaluateScript("matches['#model'][0].events.join(',')")?.toString() == "input,change")
    }

    /// `FIELD-NOTES-16.md` §5: a form can validate only on **blur**. `commit` dispatches it after
    /// change and before the read-back, so the verification describes the committed state.
    @Test("commit dispatches blur after change, and the read-back comes after both")
    func commitDispatchesBlur() throws {
        let context = context()
        context.evaluateScript("""
            matches['#zip'] = [makeField({ tagName: 'INPUT', value: '' })];
            """)
        context.evaluateScript(
            CefInjectedScripts.fieldWriteScript(
                nonce: "n5-blur", selector: "#zip", value: "H0H 0H0", commit: true
            )
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["events"] as? [String] == ["input", "change", "blur"])
        #expect(body["verified"] as? Bool == true)
        #expect(context.evaluateScript("matches['#zip'][0].events.join(',')")?.toString() == "input,change,blur")
    }

    @Test("a page that rewrites the field yields verified false, not a false success")
    func reportsARewrite() throws {
        let context = context()
        context.evaluateScript("""
            matches['#model'] = [makeField({ tagName: 'INPUT', value: 'old', rewrite: 'rewritten' })];
            """)
        context.evaluateScript(
            CefInjectedScripts.fieldWriteScript(nonce: "n5", selector: "#model", value: "new")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["verified"] as? Bool == false)
        #expect((body["reason"] as? String)?.contains("rewrote") == true)
    }

    @Test("an invalid selector is refused rather than waiting out a timeout")
    func refusesAnInvalidSelector() throws {
        let context = context()
        context.evaluateScript(CefInjectedScripts.fieldReadScript(nonce: "n7", selector: "["))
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
            CefInjectedScripts.fieldWriteScript(nonce: "n6", selector: "#agree", value: "true")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["verified"] as? Bool == true)
        #expect(context.evaluateScript("matches['#agree'][0].checked")?.toBool() == true)
    }

    /// `FIELD-NOTES-9.md` §2: writing a `<select>` value that matches no option leaves the control with
    /// no selection, and the page posts back an empty field. That looked like a successful write. The
    /// script must refuse **before** mutating, and the repair is `select_option` with the visible label.
    @Test("a select write refuses a value no option holds, before mutating the control")
    func refusesAnUnmatchedSelectValue() throws {
        let context = context()
        context.evaluateScript("""
            matches['#q'] = [makeField({ tagName: 'SELECT', value: '739279', options: [
                { value: '111', label: 'Question A' },
                { value: '222', label: 'Question B' }
            ] })];
            """)
        context.evaluateScript(
            CefInjectedScripts.fieldWriteScript(nonce: "n8", selector: "#q", value: "999")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["status"] as? String == "refused")
        #expect((body["reason"] as? String)?.contains("no option has value") == true)
        #expect(body["events"] as? [String] == [], "a refused write must not dispatch input/change")
        #expect(
            context.evaluateScript("matches['#q'][0].value")?.toString() == "739279",
            "the control's previous selection must survive the refusal"
        )
    }

    @Test("a select write with a value an option holds is written and verified")
    func writesAMatchingSelectValue() throws {
        let context = context()
        context.evaluateScript("""
            matches['#q'] = [makeField({ tagName: 'SELECT', value: '111', options: [
                { value: '111', label: 'Question A' },
                { value: '222', label: 'Question B' }
            ] })];
            """)
        context.evaluateScript(
            CefInjectedScripts.fieldWriteScript(nonce: "n9", selector: "#q", value: "222")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["status"] as? String == "written")
        #expect(body["verified"] as? Bool == true)
        #expect(context.evaluateScript("matches['#q'][0].value")?.toString() == "222")
    }

    @Test("a multi-select write refuses when any value has no option, before mutating")
    func refusesAnUnmatchedMultiSelectValue() throws {
        let context = context()
        context.evaluateScript("""
            matches['#tags'] = [makeField({ tagName: 'SELECT', multiple: true, options: [
                { value: 'a', selected: false },
                { value: 'b', selected: false }
            ] })];
            """)
        context.evaluateScript(
            CefInjectedScripts.fieldWriteScript(nonce: "n10", selector: "#tags", value: "[\"a\",\"zzz\"]")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["status"] as? String == "refused")
        #expect((body["reason"] as? String)?.contains("no option has value") == true)
        #expect(body["events"] as? [String] == [])
        #expect(
            context.evaluateScript("matches['#tags'][0].options.some(function (o) { return o.selected; })")?.toBool() == false,
            "a refused multi-select write must not select any option"
        )
    }

    @Test("a multi-select write with values options hold is written and verified")
    func writesAMatchingMultiSelectValue() throws {
        let context = context()
        context.evaluateScript("""
            matches['#tags'] = [makeField({ tagName: 'SELECT', multiple: true, options: [
                { value: 'a', selected: false },
                { value: 'b', selected: false },
                { value: 'c', selected: false }
            ] })];
            """)
        context.evaluateScript(
            CefInjectedScripts.fieldWriteScript(nonce: "n11", selector: "#tags", value: "[\"a\",\"c\"]")
        )
        let body = try #require(report(context, sentinel: EngineFieldWriteReport.sentinel))
        #expect(body["status"] as? String == "written")
        #expect(body["verified"] as? Bool == true)
        let selected = context.evaluateScript(
            "matches['#tags'][0].options.filter(function (o) { return o.selected; }).map(function (o) { return o.value; }).join(',')"
        )?.toString()
        #expect(selected == "a,c")
    }
}
