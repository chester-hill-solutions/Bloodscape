import AppKit
import EngineBridge
import XCTest

/// W9: the seam's **own defaults**, which a real backend and the test double both inherit.
///
/// The point of a default here is honesty: a backend with no way to mute must say so rather than lie, so
/// this pins what "cannot mute" actually reports. The same shape covers `find`, which is why `DefaultTab`
/// below deliberately writes neither — that it compiles at all is the guarantee that a backend need not
/// author a method it cannot honour.
@MainActor
final class EngineTabDefaultsTests: XCTestCase {

    /// The smallest thing that is a valid `EngineTab`. Every member that has a default is omitted, so
    /// what these tests exercise is exactly those defaults rather than a stub's own answers.
    @MainActor
    private final class DefaultTab: EngineTab {
        let id = EngineTabID.mint()
        let profileID = EngineProfileID.mint()
        var state = EngineNavigationState()
        var delegate: (any EngineTabDelegate)?
        let view = NSView()

        func load(_ url: URL) {}
        func reload(ignoringCache: Bool) {}
        func stopLoading() {}
        func goBack() {}
        func goForward() {}
        func setZoom(_ level: Double) {}
        func toggleDevTools() {}
        func evaluateJavaScript(_ script: String) {}
        func close() {}
    }

    func testABackendThatCannotMuteReportsUnmutedAndIgnoresTheSetter() {
        let tab = DefaultTab()
        XCTAssertFalse(tab.isMuted, "nothing is muted, because this backend has no mute")
        tab.setMuted(true)
        XCTAssertFalse(tab.isMuted, "the default setter must not pretend to have muted")
    }

    /// The default `find` exists and is callable — the guarantee is that a backend which cannot search
    /// need not write one. There is deliberately nothing to observe: a no-op that returned something
    /// would be the lie this default exists to avoid.
    func testFindHasADefaultSoABackendNeedNotWriteOne() {
        DefaultTab().find("crab", forward: true, matchCase: false)
    }

    /// W4: the input defaults are honest. A backend with no way to send input must not have to write a
    /// method that lies, so ``EngineTab/sendKey(_:)`` and ``EngineTab/sendClick(at:clickCount:)`` are no-ops
    /// — the page simply does not see the event, which is the truthful outcome. `DefaultTab` writes neither,
    /// so this exercises exactly the seam's defaults; that it compiles at all is the guarantee.
    func testABackendThatCannotSendInputNeedNotWriteAnInputMethodAndClaimsNothing() {
        let tab = DefaultTab()
        // There is deliberately nothing to observe: a no-op that recorded or returned something would be the
        // claim this default exists to avoid.
        tab.sendKey(EngineKeyEvent(kind: .char, character: "a", keyCode: 0, modifiers: []))
        tab.sendClick(at: EnginePoint(x: 10, y: 20), clickCount: 1)
    }

    /// S27: the seam carries a **platform** key code alongside the DOM one, and its default is `0`. That
    /// default is what keeps every existing call site compiling and lets a backend or caller with no platform
    /// code say so honestly, so this pins both halves: the absence is `0` when nothing is given, and a value
    /// that *is* given crosses the seam unaltered and takes part in the event's identity.
    func testAPlatformKeyCodeIsCarriedAndDefaultsToNone() {
        let unnamed = EngineKeyEvent(kind: .keyDown, character: "h", keyCode: 0x48, modifiers: [])
        XCTAssertEqual(unnamed.nativeKeyCode, 0, "a caller that names no platform key says so with 0")

        let named = EngineKeyEvent(
            kind: .keyDown, character: "h", keyCode: 0x48, nativeKeyCode: 0x04, modifiers: []
        )
        XCTAssertEqual(named.nativeKeyCode, 0x04, "the platform key code crosses the seam unaltered")
        XCTAssertEqual(named.keyCode, 0x48, "and the DOM key code is still carried beside it")
        XCTAssertNotEqual(unnamed, named, "the two codes are part of the event, so the event compares on them")
    }

    /// W5: the box re-derivation default is honest too. A backend that cannot measure an element reports
    /// `nil` — "not obtainable" — and **not** a fabricated `found: false`, which would be a *claim* that the
    /// handle no longer addresses anything. The two are different facts, and collapsing them is the error
    /// this default is written to avoid.
    func testABackendThatCannotReDeriveABoxReportsNotObtainable() async {
        let box = await DefaultTab().requestElementBox(handle: "eh_1", timeout: .milliseconds(1))
        XCTAssertNil(box, "a backend that cannot measure must say so, not invent an absence")
    }
}
