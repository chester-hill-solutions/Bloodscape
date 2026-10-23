import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Reveal Current Tab: with enough rows the active one scrolls out of view, and this command asks
/// the sidebar to bring it back. The scroll position is the view's, so the controller only says
/// *when* to scroll — the same ask-don't-own split as `omniboxFocusRequest`.
@MainActor
@Suite("Reveal current tab")
struct SidebarRevealTests {

    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    @Test("the reveal command asks the sidebar to scroll")
    func revealBumpsTheRequestToken() {
        let controller = makeController()
        let before = controller.revealRequestToken

        controller.perform(CommandID("cmd.revealCurrentTab"))

        #expect(controller.revealRequestToken == before + 1)
    }

    /// A counter rather than a flag: the second reveal must be a fresh request, not a no-op. A
    /// `Bool` would leave the value unchanged and the sidebar would do nothing the second time.
    @Test("revealing twice makes two requests")
    func revealIsRepeatable() {
        let controller = makeController()
        let before = controller.revealRequestToken

        controller.perform(CommandID("cmd.revealCurrentTab"))
        controller.perform(CommandID("cmd.revealCurrentTab"))

        #expect(controller.revealRequestToken == before + 2)
    }
}
