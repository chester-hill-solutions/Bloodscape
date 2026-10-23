import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import XCTest

/// W9: tab mute, across the engine seam.
///
/// The kit exposes mute (`isAudioMuted`) but **no "is playing" signal**, so there is no audible
/// indicator to build and none is attempted. These tests pin the toggle, the status it reports, the
/// tab it acts on, and the fact that it deliberately never becomes model state.
@MainActor
final class MuteTests: XCTestCase {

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

    func testMuteTabTogglesTheActiveTabsMute() throws {
        let (controller, engine) = makeController()
        let itemID = try XCTUnwrap(controller.activePane?.itemID)
        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)
        let tab = try XCTUnwrap(engine.createdTabs.first)
        controller.navigate(itemID: itemID, to: URL(string: "https://example.com")!)
        XCTAssertFalse(tab.isMuted)

        controller.perform(CommandID("cmd.muteTab"))
        XCTAssertTrue(tab.isMuted)
        XCTAssertEqual(controller.statusMessage, "Muted example.com")

        controller.perform(CommandID("cmd.muteTab"))
        XCTAssertFalse(tab.isMuted)
        XCTAssertEqual(controller.statusMessage, "Unmuted example.com")
    }

    /// The verb is addressed by **target**, like every other context-menu row: right-clicking a tab and
    /// choosing Mute must mute *that* tab, not whichever pane happens to be active.
    func testMuteActsOnTheTargetTabRatherThanTheActiveOne() throws {
        let (controller, engine) = makeController()
        let firstID = try XCTUnwrap(controller.activePane?.itemID)
        _ = controller.makeTab(for: firstID, in: NSView(), bounds: .zero)
        let firstTab = try XCTUnwrap(engine.createdTabs.first)

        // A second tab, which becomes the active pane, so the target genuinely differs from it.
        controller.openTab(url: URL(string: "https://other.example"))
        let secondID = try XCTUnwrap(controller.activePane?.itemID)
        _ = controller.ensureTab(for: secondID)
        let secondTab = try XCTUnwrap(engine.createdTabs.last)
        XCTAssertNotEqual(firstTab.id, secondTab.id)
        XCTAssertEqual(controller.activePane?.itemID, secondID)

        controller.perform(CommandID("cmd.muteTab"), target: firstID)

        XCTAssertTrue(firstTab.isMuted, "the named tab is the one muted")
        XCTAssertFalse(secondTab.isMuted, "the active pane's tab is left alone")
    }

    /// Mute is engine state, not model state: it must not become an undoable workspace edit, because the
    /// model has no field it could honestly persist.
    func testMutingIsNotAWorkspaceChange() throws {
        let (controller, engine) = makeController()
        let itemID = try XCTUnwrap(controller.activePane?.itemID)
        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)

        XCTAssertFalse(controller.commandContext.canUndo)
        controller.perform(CommandID("cmd.muteTab"))
        XCTAssertFalse(controller.commandContext.canUndo,
                       "mute cannot be an undo entry — there is nothing in the model to undo")
    }

    /// A tab with no browser has no audio to silence, so it says so rather than creating one to mute it.
    func testMutingATabWithNoBrowserSaysSo() {
        let (controller, _) = makeController()
        controller.statusMessage = nil

        controller.perform(CommandID("cmd.muteTab"))

        XCTAssertEqual(controller.statusMessage, "Nothing to mute")
    }
}
