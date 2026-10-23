import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Reading a page through the controller: what comes back, and the four ways it can fail.
///
/// The engine here is the fake, so this covers the **seam** — which tab may be read, that the byte
/// budget reaches the engine, that truncation is the engine's word and not the caller's guess, and
/// what each failure means. The CEF half (the JS bridge, the nonce, the byte cap applied to a body a
/// page actually sent) can only be exercised against a real browser, and is verified live instead.
@MainActor
@Suite("Reading a page")
struct PageReadTests {

    private func makeController() -> (BrowserController, FakeEngine) {
        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return (controller, engine)
    }

    /// Gives the active pane's tab a browser, which is the precondition the read requires — a
    /// displayed tab has one, and a tab nothing has displayed does not.
    @discardableResult
    private func giveTheTabABrowser(_ controller: BrowserController) throws -> SidebarItemID {
        let pane = try #require(controller.activePane)
        _ = controller.makeTab(for: pane.itemID, in: NSView(), bounds: .zero)
        return pane.itemID
    }

    @Test("the page's text comes back, and the byte budget reached the engine")
    func readsThePageText() async throws {
        let (controller, engine) = makeController()
        let itemID = try giveTheTabABrowser(controller)
        engine.createdTabs[0].pageText = "hello from the page"

        let page = try await controller.agentPageText(itemID: itemID, maxBytes: 1024, timeout: .seconds(1))

        #expect(page.text == "hello from the page")
        #expect(page.isTruncated == false, "nothing was cut")
        #expect(
            engine.createdTabs[0].requestedPageTextBudgets == [1024],
            "the cap has to reach the engine; applying it further up would hide a mis-sized budget"
        )
    }

    @Test("a page longer than the budget is a prefix, and says so")
    func reportsTruncation() async throws {
        let (controller, engine) = makeController()
        let itemID = try giveTheTabABrowser(controller)
        engine.createdTabs[0].pageText = String(repeating: "a", count: 100)

        let page = try await controller.agentPageText(itemID: itemID, maxBytes: 10, timeout: .seconds(1))

        #expect(page.text.count == 10)
        #expect(page.isTruncated, "10 bytes of a 100-byte page is a prefix, not a short page")
    }

    /// The case the whole capability argument turns on: a read is granted as `read:page`, so it must
    /// not be able to make the browser fetch anything. Creating a browser for an unloaded tab would
    /// issue a network request as a side effect of a read.
    @Test("a tab with no browser is refused, and the read does not give it one")
    func refusesATabWithNoBrowser() async throws {
        let (controller, engine) = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        await #expect(throws: AgentPageReadError.noBrowser(itemID)) {
            try await controller.agentPageText(itemID: itemID, maxBytes: 64, timeout: .milliseconds(10))
        }
        #expect(engine.createdTabs.isEmpty, "a read must not bring a browser into existence")
    }

    @Test("a page that never answers is a timeout, not a hang and not an empty page")
    func reportsATimeout() async throws {
        let (controller, engine) = makeController()
        let itemID = try giveTheTabABrowser(controller)
        engine.createdTabs[0].stallsReads = true

        await #expect(throws: AgentPageReadError.timedOut(itemID)) {
            try await controller.agentPageText(itemID: itemID, maxBytes: 64, timeout: .milliseconds(10))
        }
    }

    @Test("an easel is not a page, and is told apart from a tab with no browser")
    func refusesAnItemThatIsNotAPage() async throws {
        // The easel goes into the workspace *before* the controller is built. A controller's model is
        // read-only from outside, which is the right shape — and it is why this test cannot simply
        // poke one in afterwards.
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let spaceID = try #require(workspace.windows[0].activeSpace?.id)
        let easel = SidebarItem(content: .easel(EaselContent(title: "Scratch")))
        workspace.updateSpace(spaceID) { $0.append(easel, to: .unpinned) }

        let engine = FakeEngine()
        let controller = BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )

        await #expect(throws: AgentPageReadError.notAPage(easel.id)) {
            try await controller.agentPageText(itemID: easel.id, maxBytes: 64, timeout: .milliseconds(10))
        }
        #expect(engine.createdTabs.isEmpty, "an easel has no page, and asking must not invent one")
    }

    @Test("an unknown tab id is refused before anything is asked of the engine")
    func refusesAnUnknownTab() async throws {
        let (controller, engine) = makeController()
        let missing = SidebarItemID(rawValue: "si_nope")

        await #expect(throws: AgentPageReadError.noSuchItem(missing)) {
            try await controller.agentPageText(itemID: missing, maxBytes: 64, timeout: .milliseconds(10))
        }
        #expect(engine.createdTabs.isEmpty)
    }
}
