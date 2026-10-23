import BaseKit
import EngineBridge
import Features
import XCTest

/// The cheat-sheet's *presentation*: the one registry opens it, and Escape closes it. Both are wiring
/// this app has missed before — an overlay in `perform` but not in `dismissTopmostOverlay`, or in
/// `dismissTopmostOverlay` but not in `BrowserRootView`'s `isOverlayPresented` closure, leaves Escape
/// silently doing nothing.
@MainActor
final class ShortcutsPresentationTests: XCTestCase {

    private func makeController() -> BrowserController {
        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: engine,
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    func testTheCommandOpensTheSheet() {
        let controller = makeController()

        controller.perform(CommandID("cmd.essentialKeyboardShortcuts"))

        XCTAssertTrue(controller.isShortcutsPresented, "the command must show the cheat-sheet")
    }

    /// The command's ledger row is deleted by this slice; leaving it would draw a working overlay
    /// greyed out in the menu and the palette.
    func testTheCommandHasLeftTheUnimplementedLedger() {
        XCTAssertFalse(CommandCatalog.isUnimplemented(CommandID("cmd.essentialKeyboardShortcuts")))
    }

    func testEscapeDismissesTheSheet() {
        let controller = makeController()
        controller.perform(CommandID("cmd.essentialKeyboardShortcuts"))

        XCTAssertTrue(controller.dismissTopmostOverlay())

        XCTAssertFalse(controller.isShortcutsPresented)
    }

    /// Escape closes the sheet rather than the overlay beneath it, which is what "topmost" means.
    func testEscapeClosesTheSheetBeforeAnOlderOverlay() {
        let controller = makeController()
        controller.isHistoryPresented = true
        controller.perform(CommandID("cmd.essentialKeyboardShortcuts"))

        XCTAssertTrue(controller.dismissTopmostOverlay())

        XCTAssertFalse(controller.isShortcutsPresented)
        XCTAssertTrue(controller.isHistoryPresented, "the overlay underneath stays open")
    }
}
