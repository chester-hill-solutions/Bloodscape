import AppKit
import CCef
import Foundation
import Testing

@testable import CefKit

@MainActor
private final class EmbeddedCloseProbe {
    let nativeView: NSView
    nonisolated let viewAddress: UInt
    nonisolated(unsafe) var host: UnsafeMutablePointer<cef_browser_host_t>?
    var requestedForce: [Bool] = []

    init(nativeView: NSView) {
        self.nativeView = nativeView
        viewAddress = UInt(bitPattern: Unmanaged.passUnretained(nativeView).toOpaque())
    }
}

@MainActor
private final class EmbeddedCloseFixture {
    let parent = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
    let probe: EmbeddedCloseProbe
    let browser: CefBrowser
    let raw: UnsafeMutablePointer<cef_browser_t>
    let client: UnsafeMutablePointer<cef_client_t>
    let handler: UnsafeMutablePointer<cef_life_span_handler_t>

    init(embedded: Bool = true) throws {
        let native = NSView(frame: parent.bounds)
        parent.addSubview(native)
        let probe = EmbeddedCloseProbe(nativeView: native)
        self.probe = probe
        let host = cefAllocate(cef_browser_host_t.self, owner: probe)
        probe.host = host
        host.pointee.get_window_handle = { host in
            guard let probe = cefOwner(EmbeddedCloseProbe.self, host.map(UnsafeMutableRawPointer.init)) else { return nil }
            return UnsafeMutableRawPointer(bitPattern: probe.viewAddress)
        }
        host.pointee.close_browser = { host, force in
            guard let probe = cefOwner(EmbeddedCloseProbe.self, host.map(UnsafeMutableRawPointer.init)) else { return }
            MainActor.assumeIsolated { probe.requestedForce.append(force != 0) }
        }
        let raw = cefAllocate(cef_browser_t.self, owner: probe)
        self.raw = raw
        raw.pointee.get_identifier = { _ in 71_001 }
        raw.pointee.get_host = { raw in
            guard let probe = cefOwner(EmbeddedCloseProbe.self, raw.map(UnsafeMutableRawPointer.init)),
                  let host = probe.host else { return nil }
            cefAddRef(UnsafeMutableRawPointer(host))
            return host
        }
        let clientOwner = BrowserClient()
        browser = CefBrowser(raw: raw, client: clientOwner, delegate: nil, isEmbeddedWindowed: embedded)
        clientOwner.attach(browser)
        let rawClient = clientOwner.makeClient()
        let lifeSpan = try #require(rawClient.pointee.get_life_span_handler?(rawClient))
        client = rawClient
        handler = lifeSpan
    }

    func acceptedClose() -> Int32 {
        // CEF gives every browser argument a reference consumed by the native callback.
        cefAddRef(UnsafeMutableRawPointer(raw))
        return handler.pointee.do_close?(handler, raw) ?? -1
    }

    func cleanup() {
        if browser.hasRawBrowser { browser.handleBeforeClose(browserID: browser.id) }
        cefRelease(UnsafeMutableRawPointer(handler))
        cefRelease(UnsafeMutableRawPointer(client))
        cefRelease(probe.host.map(UnsafeMutableRawPointer.init))
        probe.host = nil
    }
}

@MainActor
@Suite("Graceful embedded browser termination")
struct CefGracefulTerminationTests {
    @Test("requesting quit preserves a page until before-unload has accepted its close")
    func beforeUnloadCanStillCancel() async throws {
        let fixture = try EmbeddedCloseFixture()
        defer { fixture.cleanup() }
        fixture.browser.close(force: false)
        await nextMainTurn()
        #expect(fixture.probe.requestedForce == [false])
        #expect(fixture.probe.nativeView.superview === fixture.parent)
        #expect(fixture.browser.hasRawBrowser)

        let handled = fixture.acceptedClose()
        #expect(handled == 1)
        #expect(fixture.probe.nativeView.superview === fixture.parent)
        await nextMainTurn()
        #expect(fixture.probe.nativeView.superview == nil)
        #expect(fixture.probe.requestedForce == [false])
    }

    @Test("an accepted background browser close destroys its child without a parent window")
    func retainedBackgroundViewCloses() async throws {
        let fixture = try EmbeddedCloseFixture()
        defer { fixture.cleanup() }
        #expect(fixture.probe.nativeView.window == nil)
        let handled = fixture.acceptedClose()
        #expect(handled == 1)
        await nextMainTurn()
        #expect(fixture.parent.subviews.isEmpty)
        #expect(fixture.probe.requestedForce.isEmpty)
    }

    @Test("an unrelated popup close does not detach its embedded opener")
    func popupCannotDetachOpener() async throws {
        let fixture = try EmbeddedCloseFixture()
        defer { fixture.cleanup() }
        let popup = UnsafeMutablePointer<cef_browser_t>.allocate(capacity: 1)
        popup.initialize(to: cef_browser_t())
        popup.pointee.get_identifier = { _ in 71_002 }
        defer { popup.deinitialize(count: 1); popup.deallocate() }
        let handled = fixture.handler.pointee.do_close?(fixture.handler, popup)
        #expect(handled == 0)
        await nextMainTurn()
        #expect(fixture.probe.nativeView.superview === fixture.parent)
    }

    @Test("views-hosted and windowless browsers retain the standard native close policy")
    func nonEmbeddedCloseIsNotIntercepted() async throws {
        let fixture = try EmbeddedCloseFixture(embedded: false)
        defer { fixture.cleanup() }
        let handled = fixture.acceptedClose()
        #expect(handled == 0)
        await nextMainTurn()
        #expect(fixture.probe.nativeView.superview === fixture.parent)
    }

    @Test("final termination runs after its CEF callback has returned")
    func terminationIsDeferredAndCoalesced() async {
        let deferred = CefDeferredTermination()
        var exits = 0
        deferred.schedule(isReady: { true }, terminate: { exits += 1 })
        deferred.schedule(isReady: { true }, terminate: { exits += 1 })
        #expect(exits == 0)
        await nextMainTurn()
        #expect(exits == 1)
    }

    @Test("a newly registered browser prevents a previously scheduled final termination")
    func readinessIsRecheckedAfterCallback() async {
        let deferred = CefDeferredTermination()
        var browsers = 0
        var exits = 0
        deferred.schedule(isReady: { browsers == 0 }, terminate: { exits += 1 })
        browsers += 1
        await nextMainTurn()
        #expect(exits == 0)
        browsers = 0
        deferred.schedule(isReady: { browsers == 0 }, terminate: { exits += 1 })
        await nextMainTurn()
        #expect(exits == 1)
    }

    @Test("final termination allows a native shutdown loop to drain main-queue cleanup")
    func shutdownCanDrainMainQueue() async {
        let deferred = CefDeferredTermination()
        let drained = await withCheckedContinuation { continuation in
            deferred.schedule(isReady: { true }, terminate: {
                // Chromium shutdown runs a nested native loop while awaiting cleanup. If
                // termination itself occupies the main dispatch queue, this work cannot run.
                var cleanupRan = false
                DispatchQueue.main.async { cleanupRan = true }
                let deadline = Date(timeIntervalSinceNow: 0.2)
                while !cleanupRan && Date() < deadline {
                    _ = RunLoop.main.run(mode: .default, before: deadline)
                }
                continuation.resume(returning: cleanupRan)
            })
        }
        #expect(drained)
    }

    private func nextMainTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
