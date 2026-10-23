import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Where the cursor goes when a tab appears.
///
/// ⌘T has to leave you able to type immediately — that is the whole difference between a browser that
/// is "ready" and one that looks broken. This used to be implemented inside `openTab`, and that one
/// placement had **two** bugs, which is what makes it worth a suite of its own:
///
///   * the focus was tied to the new tab having *no address*, so the moment a new-tab URL was configured,
///     ⌘T stopped focusing — Chrome focuses the address bar either way;
///   * `openTab` is the single path every new tab takes, so an **agent's** `open_tab` and a **page's**
///     `target=_blank` moved the person's cursor too. That is precisely the intrusion
///     `AGENT-SURFACE.md` §8 exists to prevent: an agent must be able to open a tab without the window
///     jumping under someone's hands.
///
/// Focus now belongs to the *command a person invoked*. These tests hold both halves of that.
@MainActor
@Suite("New tab — where the cursor goes")
struct NewTabFocusTests {

    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    @Test("the New Tab command puts the cursor in the address bar")
    func newTabFocusesTheAddressBar() throws {
        let controller = makeController()
        let before = controller.omniboxFocusRequest

        controller.perform(CommandID("cmd.newTab"))

        #expect(controller.omniboxFocusRequest == before + 1, "⌘T must leave you able to type")
    }

    /// The other half of the same rule, and the one that protects a person mid-sentence: an agent
    /// opening a tab is not a reason to move their cursor.
    @Test("a tab opened by an agent does not steal the person's focus")
    func agentTabsDoNotStealFocus() throws {
        let controller = makeController()
        let before = controller.omniboxFocusRequest

        _ = try controller.agentOpenTab(url: nil, spaceID: nil)

        #expect(controller.omniboxFocusRequest == before, "the agent's tab must not move the cursor")
    }

    /// And a *page* — `window.open()` with no URL is the same shape as ⌘T, and used to move the cursor
    /// for the same reason the agent's did.
    @Test("a tab a page opened does not steal the person's focus")
    func pageOpenedTabsDoNotStealFocus() throws {
        let controller = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let tab = try #require(controller.makeTab(for: itemID, in: NSView(), bounds: .zero))
        let before = controller.omniboxFocusRequest

        let handled = controller.engineTab(
            tab,
            didRequestNewTab: EngineNewTabRequest(url: nil, disposition: .foregroundTab)
        )

        #expect(handled, "a popup with no URL is still a tab we open")
        #expect(controller.omniboxFocusRequest == before, "and it still must not move the cursor")
    }

    @Test("opening a tab directly does not move the cursor — focus is the command's job")
    func openTabItselfDoesNotFocus() throws {
        let controller = makeController()
        let before = controller.omniboxFocusRequest

        controller.openTab(url: nil)

        #expect(controller.omniboxFocusRequest == before)
    }

    /// A configured new-tab URL changes *what* the tab shows, not whether you can type in an address
    /// bar — which is what the old placement got backwards.
    @Test("a new tab with a configured address still puts the cursor in the address bar")
    func configuredNewTabURLStillFocuses() throws {
        var browserSettings = BrowserSettings()
        browserSettings.newTabURL = URL(string: "https://example.com/newtab")
        let store = SettingsStore(fileURL: URL(fileURLWithPath: "/dev/null"), settings: browserSettings)

        let controller = BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: store
        )
        let before = controller.omniboxFocusRequest

        controller.perform(CommandID("cmd.newTab"))

        #expect(controller.omniboxFocusRequest == before + 1, "the new-tab page is not a reason to stop focusing")
    }
}
