import CefKit
import EngineBridge
import Foundation
import Testing

@testable import CefEngine

@Suite("Page popups: real popups for gestures, managed tabs otherwise")
@MainActor
struct CefWindowOpenRoutingTests {
    /// The regression this suite exists for. Google Identity Services calls `window.open` to start
    /// the OAuth flow; when the popup is turned into a managed tab, CEF is told to suppress its own
    /// popup and the renderer's `window.open` returns **null**:
    ///
    ///     [GSI_LOGGER]: Failed to open popup window on url: https://accounts.google.com/o/oauth2/…
    ///
    /// A managed tab has no `window.opener`, so the postMessage handshake that completes sign-in can
    /// never happen. Only a real child browsing context — which CEF creates when we return
    /// `.allowNativePopup` — preserves it.
    @Test("a user-initiated popup is a real popup, so window.open() has an opener")
    func userInitiatedPopupAllowsNativePopup() {
        let url = URL(string: "https://accounts.google.com/o/oauth2/v2/auth?client_id=x")!
        let request = CefWindowOpenRequest(targetURL: url, disposition: .newPopup, userGesture: true)
        var managed: [EngineNewTabRequest] = []

        let action = CefEngineTab.routeWindowOpen(request) { managed.append($0); return true }

        #expect(action == .allowNativePopup)
        // No managed tab: a tab is precisely what does *not* carry the opener link.
        #expect(managed.isEmpty)
        #expect(CefWindowOpenPolicy.resolve(action, for: request) == .allowNativePopup)
    }

    /// A popup a page opens without a gesture is how ad and tracker pages try to escape the tab
    /// model, so provenance still decides: no gesture, no native window.
    @Test("a script-initiated popup stays a managed tab")
    func scriptPopupStaysManaged() {
        let url = URL(string: "https://example.invalid/child")!
        let request = CefWindowOpenRequest(targetURL: url, disposition: .newPopup, userGesture: false)
        var managed: [EngineNewTabRequest] = []

        let action = CefEngineTab.routeWindowOpen(request) { managed.append($0); return true }

        #expect(action == .handled)
        #expect(CefWindowOpenPolicy.resolve(action, for: request) == .handled)
        #expect(managed == [.init(url: url, disposition: .newWindow, isUserInitiated: false)])
    }

    /// An offscreen browser has no render handler to give a native popup, so the gesture rule must
    /// not reach it even when the page asks for a popup.
    @Test("an offscreen browser never gets a native popup")
    func offscreenSourceNeverGetsNativePopup() {
        let url = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        let request = CefWindowOpenRequest(targetURL: url, disposition: .newPopup,
                                           userGesture: true, isSourceOffscreen: true)
        var managed: [EngineNewTabRequest] = []

        let action = CefEngineTab.routeWindowOpen(request) { managed.append($0); return true }

        #expect(action == .handled)
        #expect(CefWindowOpenPolicy.resolve(action, for: request) == .handled)
        #expect(managed == [.init(url: url, disposition: .newWindow, isUserInitiated: true)])
    }

    @Test("a refused page popup cannot fall back to a native window or current-tab navigation")
    func refusedPopupIsDenied() {
        for offscreen in [false, true] {
            let request = CefWindowOpenRequest(targetURL: nil, disposition: .newPopup,
                                               isSourceOffscreen: offscreen)
            let action = CefEngineTab.routeWindowOpen(request) { _ in false }
            #expect(action == .deny)
            #expect(CefWindowOpenPolicy.resolve(action, for: request) == .deny)
        }
    }

    @Test("managed requests retain background intent and script provenance")
    func backgroundIntentAndUserGestureSurvive() {
        let request = CefWindowOpenRequest(targetURL: nil, disposition: .newBackgroundTab,
                                           userGesture: false)
        var captured: EngineNewTabRequest?
        let action = CefEngineTab.routeWindowOpen(request) { captured = $0; return true }
        #expect(action == .handled)
        #expect(captured == .init(url: nil, disposition: .backgroundTab, isUserInitiated: false))
    }
}
