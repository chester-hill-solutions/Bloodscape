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
}
