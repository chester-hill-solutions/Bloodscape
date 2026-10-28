import CCef
import Foundation

/// Browser-owned native text insertion. The method and parameter key are fixed here; callers can
/// supply text only. This uses CEF's in-process DevTools dispatcher without opening a CDP port,
/// evaluating JavaScript, borrowing the clipboard, or changing native window focus.
@MainActor
enum CefNativeTextInsertion {
    static func insert(_ text: String, browserID: Int32) -> Bool {
        guard !text.isEmpty else { return true }
        guard let browser = cef_browser_host_get_browser_by_identifier(browserID) else { return false }
        defer { release(browser) }
        guard let host = browser.pointee.get_host?(browser) else { return false }
        defer { release(host) }
        guard let parameters = cef_dictionary_value_create() else { return false }
        defer { release(parameters) }

        var method = cef_string_t()
        var key = cef_string_t()
        var value = cef_string_t()
        defer {
            ccef_string_clear(&method)
            ccef_string_clear(&key)
            ccef_string_clear(&value)
        }
        guard set("Input.insertText", into: &method), set("text", into: &key), set(text, into: &value),
              parameters.pointee.set_string?(parameters, &key, &value) == 1,
              let execute = host.pointee.execute_dev_tools_method else { return false }
        // CefRefPtr arguments transfer one C API reference into CEF. Keep our factory reference
        // for the defer and hand a second one to the call, including its failed-validation path.
        let base = UnsafeMutableRawPointer(parameters).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        base.pointee.add_ref?(base)
        return execute(host, 0, &method, parameters) > 0
    }

    /// Framework-independent copying preserves all UTF-16 units, including surrogate pairs and
    /// combining sequences. The C helper owns and clears the copied buffer.
    static func set(_ text: String, into destination: inout cef_string_t) -> Bool {
        Array(text.utf16).withUnsafeBufferPointer {
            ccef_string_set_utf16($0.baseAddress, $0.count, &destination) == 1
        }
    }

    private static func release<T>(_ reference: UnsafeMutablePointer<T>) {
        let base = UnsafeMutableRawPointer(reference).assumingMemoryBound(to: cef_base_ref_counted_t.self)
        _ = base.pointee.release?(base)
    }
}
