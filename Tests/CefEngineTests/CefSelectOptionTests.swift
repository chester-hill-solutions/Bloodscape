import EngineBridge
import Foundation
import JavaScriptCore
import Testing
@testable import CefEngine

@MainActor
@Suite("Native select semantics")
struct CefSelectOptionTests {
    private func context() -> JSContext {
        let context = JSContext()!
        context.evaluateScript("""
        var reports = [], window = this;
        var console = {log:function (s) {reports.push(s)}};
        var Event = function (type) {this.type=type};
        var select = {tagName:'SELECT',isConnected:true,disabled:false,multiple:false,
          options:[{value:'a',label:'Alpha',selected:true},{value:'b',label:'Café 🦀',selected:false}],
          events:[],dispatchEvent:function(e){this.events.push(e.type)}};
        var document = {querySelectorAll:function (selector) {
          if (selector === '[') throw Error('invalid');
          return selector === '#missing' ? [] : [select];
        }};
        """)
        return context
    }
    private func run(_ context: JSContext, target: EngineSelectOptionRequest.Target = .selector("#choice"),
                     choice: EngineSelectOptionRequest.Choice) throws -> EngineSelectOptionReport {
        context.evaluateScript(CefEngineTab.selectOptionScript(nonce: "test", request: .init(target: target, choice: choice)))
        let text = try #require(context.evaluateScript("reports.pop()")?.toString())
        let frame = try #require(EngineConsoleReport.parse(text, sentinel: EngineSelectOptionReport.sentinel))
        return try JSONDecoder().decode(EngineSelectOptionReport.self, from: Data(frame.body.utf8))
    }

    @Test("exact displayed label selects Unicode and dispatches each event once")
    func choosesLabel() throws {
        let c = context()
        let result = try run(c, choice: .label("Café 🦀"))
        #expect(result.status == .selected && result.verified && result.value == "b")
        #expect(result.events == ["input", "change"])
        #expect(c.evaluateScript("select.events.join(',')")?.toString() == "input,change")
    }

    @Test("empty option value works and choosing one value replaces a multiple selection")
    func choosesEmptyValue() throws {
        let c = context()
        c.evaluateScript("select.multiple=true;select.options[0].selected=true;select.options[1].value=''")
        let result = try run(c, choice: .value(""))
        #expect(result.status == .selected && result.verified && result.index == 1)
        #expect(c.evaluateScript("select.options[0].selected")?.toBool() == false)
    }

    @Test("duplicate labels or values are refused before any selection/event changes")
    func refusesAmbiguity() throws {
        for choice in [EngineSelectOptionRequest.Choice.label("Alpha"), .value("a")] {
            let c = context()
            c.evaluateScript("select.options[1].label='Alpha';select.options[1].value='a'")
            let result = try run(c, choice: choice)
            #expect(result.status == .ambiguousOption && result.count == 2)
            #expect(c.evaluateScript("select.events.length")?.toInt32() == 0)
            #expect(c.evaluateScript("select.options[0].selected")?.toBool() == true)
        }
    }

    @Test("disabled selects, inherited disabled state and disabled option groups are refused")
    func refusesDisabled() throws {
        for setup in ["select.disabled=true", "select.matches=function(){return true}",
                      "select.options[1].disabled=true", "select.options[1].parentElement={tagName:'OPTGROUP',disabled:true}"] {
            let c = context(); c.evaluateScript(setup)
            #expect(try run(c, choice: .value("b")).status == .refused)
            #expect(c.evaluateScript("select.events.length")?.toInt32() == 0)
        }
    }

    @Test("missing/invalid targets and missing choices never become a write")
    func refusesMissing() throws {
        #expect(try run(context(), target: .selector("#missing"), choice: .value("b")).status == .noSuchElement)
        #expect(try run(context(), target: .selector("["), choice: .value("b")).status == .refused)
        #expect(try run(context(), choice: .label("missing")).status == .noSuchOption)
    }

    @Test("page rewrites are reported as unverified rather than a verified selection")
    func detectsRewrite() throws {
        let c = context()
        c.evaluateScript("select.dispatchEvent=function(e){this.events.push(e.type);this.options[0].selected=true;this.options[1].selected=false}")
        #expect(try run(c, choice: .value("b")).verified == false)
    }

    @Test("handle selection uses the same document registry and rejects a replacement document")
    func documentScopedHandle() throws {
        let c = context()
        c.evaluateScript("""
        select.ownerDocument=document;
        window.__crabElementHandlesV2={document:document,byHandle:new Map([['eh_live',select]]),byElement:new WeakMap()};
        """)
        #expect(try run(c, target: .handle("eh_live"), choice: .value("b")).verified)
        c.evaluateScript("document={querySelectorAll:function(){return [select]}}")
        #expect(try run(c, target: .handle("eh_live"), choice: .value("a")).status == .noSuchElement)
    }

    @Test("large page-authored option values are capped and marked as prefixes")
    func capsOutput() throws {
        let c = context()
        c.evaluateScript("select.options[1].value='x'.repeat(50000)")
        let result = try run(c, choice: .label("Café 🦀"))
        #expect(result.verified && result.isTruncated == true && result.value?.count == 1024)
    }
}
