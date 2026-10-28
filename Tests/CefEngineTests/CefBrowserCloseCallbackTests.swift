import CCef
import Foundation
import Testing

@testable import CefKit

@MainActor
@Suite("Native popup closure cannot invalidate its opener")
struct CefBrowserCloseCallbackTests {
    private final class CloseObserver: CefBrowserDelegate {
        var closed = 0
        func browserDidClose(_ browser: CefBrowser) { closed += 1 }
    }

    @Test("the actual native close callback ignores another browser sharing the same client")
    func unrelatedPopupCloseIsIgnored() throws {
        // C API structs with only identity implemented exercise callback routing without loading CEF.
        let opener = UnsafeMutablePointer<cef_browser_t>.allocate(capacity: 1)
        let popup = UnsafeMutablePointer<cef_browser_t>.allocate(capacity: 1)
        opener.initialize(to: cef_browser_t())
        popup.initialize(to: cef_browser_t())
        opener.pointee.get_identifier = { _ in 70_001 }
        popup.pointee.get_identifier = { _ in 70_002 }
        defer {
            opener.deinitialize(count: 1); opener.deallocate()
            popup.deinitialize(count: 1); popup.deallocate()
        }
        let client = BrowserClient()
        let observer = CloseObserver()
        let browser = CefBrowser(raw: opener, client: client, delegate: observer)
        client.attach(browser)
        let rawClient = client.makeClient()
        defer { cefRelease(UnsafeMutableRawPointer(rawClient)) }
        let handler = try #require(rawClient.pointee.get_life_span_handler?(rawClient))
        defer { cefRelease(UnsafeMutableRawPointer(handler)) }
        let close = try #require(handler.pointee.on_before_close)

        close(handler, popup)
        #expect(browser.hasRawBrowser)
        #expect(browser.id == 70_001)
        #expect(observer.closed == 0)

        close(handler, opener)
        #expect(!browser.hasRawBrowser)
        #expect(observer.closed == 1)
    }
}
