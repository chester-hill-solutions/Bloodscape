import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// Switching spaces must swap the **content**, not only the sidebar.
///
/// The bug this locks down was reported as "spaces are not treated as separate instances, it just
/// opens a tab inline", and it was real in two halves that had to be fixed together. The panes lived
/// on `Window`, so changing the active space changed the sidebar and left the pages showing the
/// previous space's tabs — measured by invoking *Next Space* and watching the sidebar go from
/// "Space 2" to "Personal" while the panes stayed on Facebook and `about:blank`. And the only
/// interactive space control in the app created a space *and* opened a tab in it, which is the "opens
/// a tab inline" half.
///
/// These drive the real controller against `FakeEngine`, so they cover the whole path: the command,
/// `select(space:)`, the model, and the state the view reads back out.
@MainActor
@Suite("Spaces are separate instances")
struct SpaceSwitchingTests {

    private func makeController() -> BrowserController {
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    @Test("switching space swaps the panes, and switching back brings them home")
    func switchingSwapsThePanes() throws {
        let controller = makeController()
        let personal = try #require(controller.activeSpace?.id)
        let personalPanes = controller.panes.map(\.itemID)
        #expect(!personalPanes.isEmpty, "a fresh workspace shows one pane")

        controller.perform(CommandID("cmd.newSpace"))
        let work = try #require(controller.activeSpace?.id)
        #expect(work != personal, "New Space has to land you *in* the new space")
        #expect(controller.panes.isEmpty, "a new space starts empty rather than opening a tab")
        #expect(controller.activeSpace?.allItems.isEmpty == true)

        controller.openTab(url: URL(string: "https://work.example"))
        let workPanes = controller.panes.map(\.itemID)
        #expect(workPanes != personalPanes)

        controller.select(space: personal)
        #expect(controller.activeSpace?.id == personal)
        #expect(
            controller.panes.map(\.itemID) == personalPanes,
            "the first space's panes must come back, not an empty content area"
        )

        controller.select(space: work)
        #expect(controller.activeSpace?.id == work)
        #expect(controller.panes.map(\.itemID) == workPanes)
    }

    @Test("each space keeps its own tabs as well as its own panes")
    func spacesKeepTheirOwnTabs() throws {
        let controller = makeController()
        let personal = try #require(controller.activeSpace?.id)
        let personalItems = try #require(controller.activeSpace?.allItems.map(\.id))

        controller.perform(CommandID("cmd.newSpace"))
        let work = try #require(controller.activeSpace?.id)
        controller.openTab(url: URL(string: "https://work.example"))

        let workItems = try #require(controller.activeSpace?.allItems.map(\.id))
        #expect(Set(personalItems).isDisjoint(with: Set(workItems)),
                "a tab opened in one space must not appear in another")

        controller.select(space: personal)
        #expect(controller.activeSpace?.allItems.map(\.id) == personalItems)
    }

    @Test("a pane remembers its own width mode across a space switch")
    func widthModeIsPerPane() throws {
        let controller = makeController()
        let personal = try #require(controller.activeSpace?.id)

        controller.setPaneWidth(.wide1280, for: try #require(controller.activePane?.id))
        #expect(controller.activePane?.widthMode == .wide1280)

        controller.perform(CommandID("cmd.newSpace"))
        let work = try #require(controller.activeSpace?.id)
        controller.openTab(url: URL(string: "https://work.example"))
        #expect(controller.activePane?.widthMode == .contain, "a new pane starts contained")

        controller.select(space: personal)
        #expect(
            controller.activePane?.widthMode == .wide1280,
            "the mode belongs to the pane, so it survives leaving the space and coming back"
        )

        controller.select(space: work)
        #expect(controller.activePane?.widthMode == .contain, "and the spaces do not share it")
    }

    @Test("the cycle command walks contain → 1024 → 1280 → 1440 → contain")
    func cycleCommandWalksThePresets() throws {
        let controller = makeController()
        var seen: [PaneWidthMode] = []
        for _ in 0..<4 {
            controller.perform(CommandID("cmd.cyclePaneWidth"))
            seen.append(try #require(controller.activePane?.widthMode))
        }
        #expect(seen == [.wide1024, .wide1280, .wide1440, .contain])
        #expect(PaneWidthMode.contain.next == .wide1024, "the cycle must close")
    }

    /// A custom width is the agent's override on the pane's preset, and the person's cycle verb
    /// walks presets — so cycling from an override advances from the preset the pane still carries
    /// and drops the override. The person's four choices are unchanged (DEC-24); the override
    /// never survives an explicit preset choice, or the menu would lie about what is on screen.
    @Test("cycling from a custom width advances to the next preset and drops the override")
    func cycleFromACustomWidthClearsIt() throws {
        let controller = makeController()
        let paneID = try #require(controller.activePane?.id)

        controller.setPaneWidth(.contain, customWidth: 900, for: paneID)
        #expect(controller.activePane?.viewportWidth == 900)

        controller.perform(CommandID("cmd.cyclePaneWidth"))

        #expect(controller.activePane?.widthMode == .wide1024,
                "the walk starts from the preset the pane carries, not from a width the cycle cannot name")
        #expect(controller.activePane?.customWidth == nil,
                "a preset chosen by cycling is an explicit choice of the preset, so the override is gone")
        #expect(controller.activePane?.viewportWidth == 1024)
    }
}
