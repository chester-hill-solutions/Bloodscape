import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import XCTest

/// W8: find in page, across the engine seam.
///
/// The kit exposes **no match count** and **no stop**, so these tests pin what the controller can
/// honestly do rather than what a find bar usually promises: open and focus the bar, search in a
/// direction, say so when there is nothing to search, and end the session *best effort*.
@MainActor
final class FindTests: XCTestCase {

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

    /// Gives the active pane a live engine tab, the way its host view would, and returns the fake.
    private func makeActiveTab(_ controller: BrowserController, _ engine: FakeEngine) throws -> FakeEngineTab {
        let itemID = try XCTUnwrap(controller.activePane?.itemID)
        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)
        return try XCTUnwrap(engine.createdTabs.first)
    }

    func testFindOpensTheBarAndFocusesTheField() {
        let (controller, _) = makeController()
        let requestsBefore = controller.findFocusRequest

        controller.perform(CommandID("cmd.find"))

        XCTAssertTrue(controller.isFindPresented, "⌘F opens the bar")
        XCTAssertEqual(controller.findFocusRequest, requestsBefore + 1, "and asks the field to focus")
    }

    /// The two directions are one verb in the engine, distinguished only by `forward`.
    func testFindAsksTheEngineToSearchInTheDirectionGiven() throws {
        let (controller, engine) = makeController()
        let tab = try makeActiveTab(controller, engine)
        controller.findQuery = "crab"

        controller.perform(CommandID("cmd.findNext"))
        controller.perform(CommandID("cmd.findPrevious"))

        XCTAssertTrue(tab.calls.contains(.find("crab", forward: true, matchCase: false)))
        XCTAssertTrue(tab.calls.contains(.find("crab", forward: false, matchCase: false)))
    }

    /// Case sensitivity is not offered, so it is off rather than guessed at.
    func testFindIsCaseInsensitiveByDefault() throws {
        let (controller, engine) = makeController()
        let tab = try makeActiveTab(controller, engine)
        controller.findQuery = "Crab"

        controller.perform(CommandID("cmd.findNext"))

        XCTAssertTrue(tab.calls.contains(.find("Crab", forward: true, matchCase: false)))
    }

    /// ⌘G with the bar closed and no query has nothing to search: it must say so rather than look
    /// unresponsive, and it must not open the bar as a side effect.
    func testFindingWithoutAQuerySaysSo() {
        let (controller, _) = makeController()
        controller.statusMessage = nil

        controller.perform(CommandID("cmd.findNext"))

        XCTAssertEqual(controller.statusMessage, "Press ⌘F to find in the page")
        XCTAssertFalse(controller.isFindPresented, "a bare ⌘G must not open the bar")
    }

    /// While the bar is open the query may simply be empty because nothing has been typed yet; a note
    /// on every keystroke would be noise, so that case stays quiet.
    func testFindingWithAnOpenBarButNoQueryStaysQuiet() {
        let (controller, _) = makeController()
        controller.perform(CommandID("cmd.find"))
        controller.statusMessage = nil

        controller.perform(CommandID("cmd.findNext"))

        XCTAssertNil(controller.statusMessage)
    }

    /// Find is drawn above every other overlay, so it closes first — the ordering `dismissTopmostOverlay`
    /// is written to honour.
    func testEscapeClosesTheFindBarBeforeAnythingElse() {
        let (controller, _) = makeController()
        controller.perform(CommandID("cmd.find"))
        controller.isHistoryPresented = true

        XCTAssertTrue(controller.dismissTopmostOverlay())

        XCTAssertFalse(controller.isFindPresented, "find is the topmost overlay, so it closes first")
        XCTAssertTrue(controller.isHistoryPresented, "the overlay underneath it stays open")
    }

    /// The kit has no `StopFinding`, so dismissal is written as an empty search — the closest verb
    /// available. This pins that it is issued, not that the highlight clears (which is unverifiable here).
    func testDismissingFindEndsTheSessionAsBestItCan() throws {
        let (controller, engine) = makeController()
        let tab = try makeActiveTab(controller, engine)
        controller.perform(CommandID("cmd.find"))
        controller.findQuery = "crab"

        controller.dismissFind()

        XCTAssertFalse(controller.isFindPresented)
        XCTAssertTrue(tab.calls.contains(.find("", forward: true, matchCase: false)))
    }

    /// With nothing open there is no session to end, so dismissal must not issue a stray search.
    func testDismissingAClosedFindBarChangesNothing() throws {
        let (controller, engine) = makeController()
        let tab = try makeActiveTab(controller, engine)
        let callsBefore = tab.calls.count

        controller.dismissFind()

        XCTAssertEqual(tab.calls.count, callsBefore)
    }
}
