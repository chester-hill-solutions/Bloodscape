import CCef
import EngineBridge
import Foundation

/// Fixed browser-owned pointer input through CEF's in-process dispatcher. No socket, arbitrary
/// method, script, clipboard or native window focus is exposed by this leaf.
@MainActor
enum CefNativePointerInput {
    enum Phase: String { case moved = "mouseMoved", pressed = "mousePressed", released = "mouseReleased" }
    struct Event: Equatable {
        let phase: Phase
        let point: EnginePoint
        let clickCount: Int
        var button: String { phase == .moved ? "none" : "left" }
        var buttons: Int32 { phase == .pressed ? 1 : 0 }
    }

    /// CDP Input.dispatchMouseEvent explicitly takes main-frame viewport CSS pixels:
    /// https://chromedevtools.github.io/devtools-protocol/tot/Input/#method-dispatchMouseEvent
    static func events(atCSS point: EnginePoint, clickCount: Int) -> [Event]? {
        guard point.x.isFinite, point.y.isFinite, (0...1_000_000).contains(point.x),
              (0...1_000_000).contains(point.y), (1...2).contains(clickCount) else { return nil }
        return [.init(phase: .moved, point: point, clickCount: 0),
                .init(phase: .pressed, point: point, clickCount: clickCount),
                .init(phase: .released, point: point, clickCount: clickCount)]
    }

    /// A pointer move with no button state. Same dispatcher, same browser-owned path; the only
    /// difference is the phase and `buttons: 0`, which is what a real hover carries.
    static func move(atCSS point: EnginePoint, browserID: Int32) -> Bool {
        guard point.x.isFinite, point.y.isFinite, (0...1_000_000).contains(point.x),
              (0...1_000_000).contains(point.y), browserID >= 0,
              let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return false }
        defer { release(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return false }
        defer { release(host) }
        guard let parameters = cef_dictionary_value_create() else { return false }
        defer { release(parameters) }
        return dispatch(Event(phase: .moved, point: point, clickCount: 0), host: host, parameters: parameters)
    }

    /// Acceptance means CEF accepted the commands, not that a page received them. Live DOM evidence
    /// verifies delivery separately. Release is attempted even when a preceding phase was rejected.
    static func click(atCSS point: EnginePoint, clickCount: Int, browserID: Int32) -> Bool {        guard let events = events(atCSS: point, clickCount: clickCount), browserID >= 0,
              let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return false }
        defer { release(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return false }
        defer { release(host) }
        var accepted = true
        for event in events {
            guard let parameters = cef_dictionary_value_create() else { accepted = false; continue }
            let result = dispatch(event, host: host, parameters: parameters)
            release(parameters)
            accepted = result && accepted
        }
        return accepted
    }

    /// The caller retains its dictionary reference. CEF consumes a second reference on every execute
    /// path, including rejection. Kept separate so framework-free tests can verify C API ownership.
    static func dispatch(_ event: Event, host: UnsafeMutablePointer<cef_browser_host_t>,
                         parameters: UnsafeMutablePointer<cef_dictionary_value_t>) -> Bool {
        guard let execute = host.pointee.execute_dev_tools_method else { return false }
        func string(_ key: String, _ text: String) -> Bool {
            var name = cef_string_t(), value = cef_string_t()
            defer { ccef_string_clear(&name); ccef_string_clear(&value) }
            return CefNativeTextInsertion.set(key, into: &name) && CefNativeTextInsertion.set(text, into: &value)
                && parameters.pointee.set_string?(parameters, &name, &value) == 1
        }
        func number(_ key: String, _ value: Double) -> Bool {
            var name = cef_string_t()
            defer { ccef_string_clear(&name) }
            return CefNativeTextInsertion.set(key, into: &name)
                && parameters.pointee.set_double?(parameters, &name, value) == 1
        }
        func integer(_ key: String, _ value: Int32) -> Bool {
            var name = cef_string_t()
            defer { ccef_string_clear(&name) }
            return CefNativeTextInsertion.set(key, into: &name)
                && parameters.pointee.set_int?(parameters, &name, value) == 1
        }
        var method = cef_string_t()
        defer { ccef_string_clear(&method) }
        guard CefNativeTextInsertion.set("Input.dispatchMouseEvent", into: &method),
              string("type", event.phase.rawValue), string("button", event.button), string("pointerType", "mouse"),
              number("x", event.point.x), number("y", event.point.y),
              integer("buttons", event.buttons), integer("clickCount", Int32(event.clickCount)) else { return false }
        let base = UnsafeMutableRawPointer(parameters).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        base.pointee.add_ref?(base)
        return execute(host, 0, &method, parameters) > 0
    }

    private static func release<T>(_ reference: UnsafeMutablePointer<T>) {
        let base = UnsafeMutableRawPointer(reference).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        _ = base.pointee.release?(base)
    }
}
