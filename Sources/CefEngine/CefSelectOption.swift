import EngineBridge
import Foundation

final class CefSelectOptionRelay: @unchecked Sendable {
    static let shared = CefSelectOptionRelay()
    private let relay = ConsoleReportRelay<EngineSelectOptionReport, EngineSelectOptionReport>()
    func expect(_ nonce: String, from owner: EngineTabID) { relay.expect(nonce, from: owner) { $0 } }
    func wait(for nonce: String, timeout: Duration) async -> EngineSelectOptionReport? { await relay.wait(for: nonce, timeout: timeout) }
    func abandon(_ nonce: String) { relay.abandon(nonce) }
    func deliver(_ report: EngineSelectOptionReport, nonce: String, from owner: EngineTabID) {
        _ = relay.deliver(nonce: nonce, from: owner, value: report)
    }
}

extension CefEngineTab {
    static func selectOptionScript(nonce: String, request: EngineSelectOptionRequest) -> String {
        let locate: String
        switch request.target {
        case .selector(let selector):
            locate = "var matches = document.querySelectorAll(\(CefInjectedScripts.jsStringLiteral(selector))); if (matches.length !== 1) { report({status: matches.length ? 'ambiguousElement' : 'noSuchElement', count: matches.length}); return; } var el = matches[0];"
        case .handle(let handle):
            locate = CefInjectedScripts.elementHelpersJS + "\nvar el = registry.byHandle.get(\(CefInjectedScripts.jsStringLiteral(handle))); if (!el || !el.isConnected || el.ownerDocument !== document) { report({status:'noSuchElement'}); return; }"
        }
        let choice: String, byLabel: Bool
        switch request.choice { case .label(let label): choice = label; byLabel = true; case .value(let value): choice = value; byLabel = false }
        return """
        (function () {
          function report(slot) {
            slot.events = slot.events || []; slot.verified = !!slot.verified;
            slot.is_truncated = false;
            ['value','label'].forEach(function (key) {
              if (slot[key] === undefined) return;
              var characters = Array.from(String(slot[key]));
              if (characters.length > 1024) { slot.is_truncated = true; slot[key] = characters.slice(0,1024).join(''); }
            });
            console.log('\(EngineSelectOptionReport.sentinel)' + '\(nonce)' + ':' + JSON.stringify(slot));
          }
          try {
            \(locate)
            if (String(el.tagName).toLowerCase() !== 'select') { report({status:'refused', reason:'not a native select'}); return; }
            if (el.disabled || (el.matches && el.matches(':disabled'))) { report({status:'refused', reason:'select is disabled'}); return; }
            var normalize = function (s) { return String(s).replace(/\\s+/g, ' ').trim(); };
            var wanted = \(CefInjectedScripts.jsStringLiteral(choice));
            var byLabel = \(byLabel ? "true" : "false");
            if (byLabel) wanted = normalize(wanted);
            var matches = [];
            for (var i = 0; i < el.options.length; i++) {
              var option = el.options[i];
              if ((byLabel ? normalize(option.label) : String(option.value)) === wanted) matches.push({option:option,index:i});
            }
            if (matches.length !== 1) { report({status:matches.length ? 'ambiguousOption' : 'noSuchOption',count:matches.length}); return; }
            var target = matches[0], option = target.option, group = option.parentElement;
            if (option.disabled || (group && String(group.tagName).toLowerCase() === 'optgroup' && group.disabled)) {
              report({status:'refused',reason:'option or option group is disabled'}); return;
            }
            var slot = {status:'selected', value:String(option.value), label:normalize(option.label), index:target.index, events:[]};
            for (var j = 0; j < el.options.length; j++) el.options[j].selected = j === target.index;
            el.dispatchEvent(new Event('input', {bubbles:true,composed:true})); slot.events.push('input');
            el.dispatchEvent(new Event('change', {bubbles:true,composed:true})); slot.events.push('change');
            var selected = Array.prototype.filter.call(el.options, function (o) { return o.selected; });
            slot.verified = el.isConnected !== false && selected.length === 1 && selected[0] === option;
            if (!slot.verified) slot.reason = 'the page changed the selection after input/change';
            report(slot);
          } catch (e) { report({status:'refused',reason:'invalid selector or select operation failed'}); }
        })();
        """
    }
}
