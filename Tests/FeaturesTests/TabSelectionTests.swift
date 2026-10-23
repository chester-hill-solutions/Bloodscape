import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// ⌘1–⌘9 — the nine keys a tab strip has always had, and the one place a digit is not a digit:
/// ⌘9 means the **last** tab, not the ninth.
///
/// The tier under test is the sidebar's Tabs section, so the number names a row a person can see.
/// These drive a real `BrowserController`, because that is where the ordinal arithmetic lives.
@MainActor
@Suite("Tab selection — ⌘1…⌘9")
struct TabSelectionTests {

    private func makeController() -> BrowserController {
        BrowserController.make(
            engine: FakeEngine(),
            store: nil,
            history: HistoryStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            downloads: DownloadStore(fileURL: URL(fileURLWithPath: "/dev/null")),
            settings: nil
        )
    }

    @Test("⌘1 selects the first unpinned tab")
    func commandOneSelectsTheFirstTab() throws {
        let controller = makeController()
        controller.openTab(url: URL(string: "https://second.example"))
        let spaceID = try #require(controller.activeSpace?.id)
        let tabs = try #require(controller.workspace.space(spaceID)?.unpinned)

        controller.perform(CommandID("cmd.selectTab1"))

        #expect(controller.activePane?.itemID == tabs[0].id)
    }

    /// The convention that gives the ninth key its value: with ten tabs open, ⌘9 selects the
    /// **tenth** — so it is "last", not "select the ninth".
    @Test("⌘9 selects the last tab, not the ninth")
    func commandNineSelectsTheLastTabNotTheNinth() throws {
        let controller = makeController()
        for index in 0..<9 {
            controller.openTab(url: URL(string: "https://tab\(index).example"))
        }
        let spaceID = try #require(controller.activeSpace?.id)
        let tabs = try #require(controller.workspace.space(spaceID)?.unpinned)
        #expect(tabs.count == 10, "one bootstrap tab plus nine opened ones")

        controller.perform(CommandID("cmd.selectTab9"))

        #expect(controller.activePane?.itemID == tabs.last?.id)
        #expect(controller.activePane?.itemID != tabs[8].id,
                "the ninth key is the last tab, not the tab at index 8")
    }

    /// ⌘9 also has to reach *something* in a small space — that is the whole point of "last".
    @Test("⌘9 selects the last tab even when there are fewer than nine")
    func commandNineUsesLastWhenThereAreFewerThanNine() throws {
        let controller = makeController()
        controller.openTab(url: URL(string: "https://second.example"))
        let spaceID = try #require(controller.activeSpace?.id)
        let tabs = try #require(controller.workspace.space(spaceID)?.unpinned)
        #expect(tabs.count == 2)

        controller.perform(CommandID("cmd.selectTab9"))

        #expect(controller.activePane?.itemID == tabs.last?.id)
    }

    /// A digit with no tab behind it does nothing at all, rather than clamping to the nearest tab:
    /// moving somewhere you did not ask for is a worse answer than staying put.
    @Test("a digit past the end does nothing")
    func aDigitPastTheEndDoesNothing() throws {
        let controller = makeController()
        controller.openTab(url: nil) // three unpinned tabs in total
        let before = try #require(controller.activePane?.itemID)

        controller.perform(CommandID("cmd.selectTab5"))

        #expect(controller.activePane?.itemID == before)
    }

    /// Pinned and favourite rows are addressed by clicking them, not by a digit — the digit names
    /// the Tabs section, so those tiers must not be counted in it.
    @Test("the digits count only the unpinned tier")
    func theDigitsCountOnlyUnpinnedTabs() throws {
        let controller = makeController()
        let favouriteID = try #require(controller.activePane?.itemID)
        controller.perform(CommandID("cmd.moveToFavourites"), target: favouriteID)
        controller.openTab(url: URL(string: "https://only-unpinned.example"))

        let spaceID = try #require(controller.activeSpace?.id)
        let unpinned = try #require(controller.workspace.space(spaceID)?.unpinned)
        let unpinnedID = try #require(unpinned.first?.id)
        #expect(unpinned.count == 1, "the favourite must not be in the unpinned tier")
        #expect(unpinnedID != favouriteID)

        // ⌘2 has nothing behind it: only one unpinned tab exists.
        controller.perform(CommandID("cmd.selectTab2"))
        #expect(controller.activePane?.itemID == unpinnedID, "⌘2 must not reach into the favourites")

        controller.perform(CommandID("cmd.selectTab1"))
        #expect(controller.activePane?.itemID == unpinnedID)
    }
}
