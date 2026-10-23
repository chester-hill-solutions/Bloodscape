import AppKit
import EngineBridge
import Foundation

/// A fake engine, so `BrowserController`'s mutating path can be driven from a test.
///
/// There was no engine double anywhere in the repo, and `Features` had no test target at all, so
/// every controller operation — open, close, navigate, zoom — was checked by hand with
/// AppleScript. This is deliberately a *recorder*, not a simulator: it never renders, never loads,
/// and never reports that a navigation succeeded, because the thing under test is what the
/// controller *asks the engine to do*, not what the engine does back.
@MainActor
final class FakeEngine: EngineApplication {

    /// One profile request, kept in arrival order so a test can assert on what was asked for.
    struct ProfileRequest: Equatable {
        var name: String
        var incognito: Bool
    }

    private(set) var profileRequests: [ProfileRequest] = []

    /// Every tab the controller asked the engine to create, in creation order. The controller
    /// hands the tab back to its caller, but keeping them here lets a test reach the tab without
    /// having to catch the return value of every `makeTab` call site.
    private(set) var createdTabs: [FakeEngineTab] = []

    private(set) var didShutdown = false

    /// Constructible in one line, under `@MainActor` — which is the whole reason this exists.
    init() {}

    func makeProfile(name: String, incognito: Bool) -> EngineProfileID {
        profileRequests.append(ProfileRequest(name: name, incognito: incognito))
        return .mint()
    }

    func makeTab(
        in container: NSView,
        bounds: CGRect,
        profile: EngineProfileID,
        initialURL: URL?
    ) -> any EngineTab {
        let tab = FakeEngineTab(profileID: profile, initialURL: initialURL)
        createdTabs.append(tab)
        return tab
    }

    func shutdown() { didShutdown = true }
}

/// A fake tab: records every call the controller makes, and lets a test set the state the engine
/// would otherwise report back.
@MainActor
final class FakeEngineTab: EngineTab {

    /// A recorded call.
    ///
    /// An enum with associated values rather than a string log, so a test can compare it with `==`
    /// and, when it fails, see the call that was *made* next to the one that was expected.
    enum Call: Equatable {
        case load(URL)
        case reload(ignoringCache: Bool)
        case stopLoading
        case goBack
        case goForward
        case setZoom(Double)
        case toggleDevTools
        case evaluateJavaScript(String)
        case close
    }

    let id = EngineTabID.mint()
    let profileID: EngineProfileID

    /// A `var`, and that is the point: a test stands in for the engine reporting a navigation by
    /// assigning here, so `BrowserController`'s delegate handling can be exercised without CEF.
    var state: EngineNavigationState

    var delegate: (any EngineTabDelegate)?

    /// A real `NSView`, because the protocol asks for one and the controller may add it to a
    /// hierarchy. Plain, because the fake renders nothing.
    let view: NSView

    private(set) var calls: [Call] = []

    init(profileID: EngineProfileID, initialURL: URL? = nil) {
        self.profileID = profileID
        self.state = EngineNavigationState(url: initialURL)
        self.view = NSView()
    }

    func load(_ url: URL) { calls.append(.load(url)) }
    func reload(ignoringCache: Bool) { calls.append(.reload(ignoringCache: ignoringCache)) }
    func stopLoading() { calls.append(.stopLoading) }
    func goBack() { calls.append(.goBack) }
    func goForward() { calls.append(.goForward) }
    func setZoom(_ level: Double) { calls.append(.setZoom(level)) }
    func toggleDevTools() { calls.append(.toggleDevTools) }
    func evaluateJavaScript(_ script: String) { calls.append(.evaluateJavaScript(script)) }
    func close() { calls.append(.close) }
}
