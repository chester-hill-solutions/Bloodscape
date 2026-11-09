import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The `check` script is the one write that must look **before** it mutates: `set_field(value:"true")`
/// would happily write the string into a text field (`FIELD-NOTES-16.md` §4). The fake DOM here is
/// deliberately able to answer "what did I match" so the guard can be exercised on every shape.
@MainActor
@Suite("Checkbox writes look before they mutate")
struct CefCheckFieldScriptTests {
    private func context(elements: String = "[]") throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this, reports = [];
        var console = { log: function (text) { reports.push(text); } };
        function make(tag, type) {
          return {
            tagName: tag, type: type, checked: false, events: [],
            dispatchEvent: function (event) { this.events.push(event.type); return true; }
          };
        }
        var document = {
          elements: \(elements),
          querySelectorAll: function () { return this.elements; },
          createEvent: function () {
            return { initEvent: function (name) { this.type = name; } };
          }
        };
        """)
        try #require(context.exception == nil)
        return context
    }

    private func run(
        _ context: JSContext, selector: String = "#consent", checked: Bool = true
    ) throws -> EngineFieldWriteReport {
        context.evaluateScript(
            CefInjectedScripts.checkFieldScript(nonce: "check", selector: selector, checked: checked)
        )
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        let frame = try #require(
            EngineConsoleReport.parse(message, sentinel: EngineFieldWriteReport.sentinel)
        )
        return try #require(EngineFieldWriteReport.decode(frame))
    }

    @Test("a checkbox is set, input and change are dispatched, and the state is read back")
    func checksACheckbox() throws {
        let context = try context(elements: "[make('INPUT', 'checkbox')]")
        let report = try run(context)

        #expect(report.status == .written)
        #expect(report.tag == "input")
        #expect(report.type == "checkbox")
        #expect(report.events == ["input", "change"])
        #expect(report.verified)
        #expect(context.evaluateScript("document.elements[0].checked")?.toBool() == true)
        #expect(context.evaluateScript("document.elements[0].events.length")?.toInt32() == 2)
    }

    @Test("unchecking writes false rather than treating it as absent")
    func unchecks() throws {
        let context = try context(elements: "[make('INPUT', 'checkbox')]")
        context.evaluateScript("document.elements[0].checked = true")
        let report = try run(context, checked: false)

        #expect(report.verified)
        #expect(context.evaluateScript("document.elements[0].checked")?.toBool() == false)
    }

    @Test("a text field is refused before anything is written")
    func refusesATextField() throws {
        let context = try context(elements: "[make('INPUT', 'text')]")
        let report = try run(context)

        #expect(report.status == .refused)
        #expect(report.reason == "not a checkbox or radio; use set_field for a text field")
        #expect(report.events.isEmpty, "nothing was dispatched")
        #expect(context.evaluateScript("document.elements[0].checked")?.toBool() == false)
    }

    @Test("no match and more than one match are different refusals")
    func matchesAreCounted() throws {
        let none = try context(elements: "[]")
        #expect(try run(none).status == .noSuchField)

        let two = try context(elements: "[make('INPUT', 'checkbox'), make('INPUT', 'checkbox')]")
        let report = try run(two)
        #expect(report.status == .ambiguousField)
        #expect(report.count == 2)
    }
}
