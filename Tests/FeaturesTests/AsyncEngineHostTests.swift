import AppKit
import EngineBridge
import Testing
import UI

@MainActor @Suite("Asynchronous native browser hosting")
struct AsyncEngineHostTests {
    @Test("an engine awaiting creation can return its container without adopting itself")
    func pendingBrowserDoesNotCreateViewCycle() {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 500, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = EngineTabHostView { container, _ in
            FakeEngineTab(profileID: .mint(), view: container)
        }
        window.contentView = host
        #expect(host.tab != nil)
        #expect(host.tab?.view === host)
        #expect(host.subviews.isEmpty)
    }
}
