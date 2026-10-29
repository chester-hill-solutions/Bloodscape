import EngineBridge
import Foundation
import Testing

@testable import CefEngine

/// The pure part of the full-page capture: reading CEF's layout metrics and clamping the height
/// before an override is sent. The override/capture/restore sequence itself needs a real renderer
/// and is verified by `scripts/frame-smoke.sh` and the live app.
@MainActor
@Suite("Full-page capture metrics")
struct CefFullPageMetricsTests {

    @Test("cssContentSize is read as the document size")
    func readsCSSContentSize() throws {
        let json = #"{"cssContentSize":{"x":0,"y":0,"width":1280.5,"height":3000.25}}"#
        let metrics = try #require(CefPageCapture.metrics(fromJSON: Data(json.utf8)))
        #expect(metrics.width == 1281)
        #expect(metrics.height == 3001)
    }

    @Test("contentSize is the fallback when cssContentSize is absent")
    func readsContentSizeFallback() throws {
        let json = #"{"contentSize":{"width":800,"height":600}}"#
        let metrics = try #require(CefPageCapture.metrics(fromJSON: Data(json.utf8)))
        #expect(metrics.width == 800)
        #expect(metrics.height == 600)
    }

    @Test("a malformed or empty result is a refusal, not a zero-height page")
    func refusesMalformedMetrics() {
        #expect(CefPageCapture.metrics(fromJSON: nil) == nil)
        #expect(CefPageCapture.metrics(fromJSON: Data("{}".utf8)) == nil)
        #expect(CefPageCapture.metrics(fromJSON: Data(#"{"cssContentSize":{"width":10,"height":0}}"#.utf8)) == nil)
    }

    @Test("the height is clamped below CEF's 16384 px texture limit")
    func clampsHeight() {
        #expect(CefPageCapture.clampedHeight(0) == 0)
        #expect(CefPageCapture.clampedHeight(1000) == 1000)
        #expect(CefPageCapture.clampedHeight(16_000) == 16_000)
        #expect(CefPageCapture.clampedHeight(30_000) == 16_000)
    }
}
