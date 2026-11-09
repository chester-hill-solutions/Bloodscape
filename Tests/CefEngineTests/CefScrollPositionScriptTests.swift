import EngineBridge
import JavaScriptCore
import Testing

@testable import CefEngine

/// The scroll-position script is the page-side half of "did this scroll move anything"
/// (`FIELD-NOTES-16.md` §3): it must report the document's own offsets, and refuse to turn a page's
/// odd value into a JSON `null` that would fail the whole report.
@MainActor
@Suite("Scroll position is the document's own")
struct CefScrollPositionScriptTests {
    private func context(
        scrollX: Double = 0,
        scrollY: Double = 1_600,
        scrollWidth: Double = 1_280,
        scrollHeight: Double = 4_400,
        innerWidth: Double = 1_280,
        innerHeight: Double = 713
    ) throws -> JSContext {
        let context = try #require(JSContext())
        context.evaluateScript("""
        var window = this, reports = [];
        var console = { log: function (text) { reports.push(text); } };
        window.scrollX = \(scrollX);
        window.scrollY = \(scrollY);
        window.innerWidth = \(innerWidth);
        window.innerHeight = \(innerHeight);
        var document = {
          scrollingElement: { scrollWidth: \(scrollWidth), scrollHeight: \(scrollHeight) }
        };
        """)
        try #require(context.exception == nil)
        return context
    }

    private func read(_ context: JSContext) throws -> EngineScrollPositionReport {
        context.evaluateScript(CefInjectedScripts.scrollPositionScript(nonce: "scroll"))
        try #require(context.exception?.toString() == nil)
        let message = try #require(context.evaluateScript("reports.pop()")?.toString())
        return try #require(EngineScrollPositionReport.parse(message))
    }

    @Test("the report carries the document's offsets and extent in CSS pixels")
    func reportsTheDocumentsOwnPosition() throws {
        let report = try read(try context())

        #expect(report.nonce == "scroll")
        #expect(report.position.x == 0)
        #expect(report.position.y == 1_600)
        #expect(report.position.scrollWidth == 1_280)
        #expect(report.position.scrollHeight == 4_400)
        #expect(report.position.viewportWidth == 1_280)
        #expect(report.position.viewportHeight == 713)
    }

    @Test("a non-finite value becomes zero rather than a JSON null that fails the report")
    func nonFiniteValuesAreBounded() throws {
        let context = try context()
        context.evaluateScript("window.scrollY = NaN;")
        let report = try read(context)

        #expect(report.position.y == 0)
    }

    @Test("another sentinel's report is not mistaken for this one")
    func anotherSentinelsReportIsIgnored() throws {
        let message = "__crab_element_box__scroll:{\"x\":1}"
        #expect(EngineScrollPositionReport.parse(message) == nil)
    }
}
