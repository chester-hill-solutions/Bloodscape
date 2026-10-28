import CCef
import Testing

@testable import CefEngine

@MainActor
@Suite("Native text parameters retain Unicode")
struct CefNativeTextInsertionTests {
    @Test("CEF text buffers preserve surrogate pairs, combining marks and long grapheme clusters")
    func utf16SurvivesCopying() {
        for text in ["Crab 🦀 café e\u{301} 中文", "👨‍👩‍👧‍👦", "", "line one\nline two"] {
            var value = cef_string_t()
            defer { ccef_string_clear(&value) }
            #expect(CefNativeTextInsertion.set(text, into: &value))
            #expect(value.length == text.utf16.count)
            if let buffer = value.str {
                #expect(Array(UnsafeBufferPointer(start: buffer, count: value.length)) == Array(text.utf16))
            } else {
                #expect(text.isEmpty)
            }
        }
    }
}
