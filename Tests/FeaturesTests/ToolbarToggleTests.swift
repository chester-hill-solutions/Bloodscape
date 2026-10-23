import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Show/Hide Toolbar — the omnibox bar's own visibility, mirroring the sidebar's.
@MainActor
@Suite("Show/Hide toolbar")
struct ToolbarToggleTests {

    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    @Test("the toolbar starts visible")
    func toolbarStartsVisible() {
        #expect(makeController().isToolbarVisible)
    }

    @Test("the toggle hides the omnibox bar and shows it again")
    func togglingTheToolbar() {
        let controller = makeController()

        controller.perform(CommandID("cmd.toggleToolbar"))
        #expect(controller.isToolbarVisible == false)

        controller.perform(CommandID("cmd.toggleToolbar"))
        #expect(controller.isToolbarVisible)
    }

    /// Why ⌘L touches `isToolbarVisible`: a focus request against a bar that is not in the view
    /// tree is dropped, so revealing an unfocused bar would be indistinguishable from the key
    /// doing nothing.
    @Test("focusing the address bar shows a hidden toolbar and asks the bar to focus")
    func focusingShowsAHiddenToolbar() {
        let controller = makeController()
        controller.isToolbarVisible = false
        let before = controller.omniboxFocusRequest

        controller.perform(CommandID("cmd.focusAddressBar"))

        #expect(controller.isToolbarVisible, "⌘L must never ask focus of an invisible bar")
        #expect(controller.omniboxFocusRequest == before + 1)
    }
}
