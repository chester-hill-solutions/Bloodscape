import BaseKit
import EngineBridge
import Features
import Foundation
import Testing
import UI

/// The tab context menu's **pane section**: four verbs that act on the pane showing the row that
/// was right-clicked, and an availability rule taken from the registry rather than re-decided here.
///
/// The rendering is not covered — a live window is required to see the menu, and none is launched
/// (see `HANDOVER.md` §8). What *is* covered is the two things a menu can get wrong silently: which
/// pane a verb acts on, and where its availability answer comes from.
@MainActor
@Suite("The tab context menu's pane verbs")
struct PaneContextMenuTests {

    /// A fresh controller on a bootstrapped workspace, with **no store**: nothing is persisted, so a
    /// test cannot leave a `workspace.json` behind or read someone else's.
    private func makeController() -> BrowserController {
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        return BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
    }

    /// The failure this locks down: right-click a background tab, choose "Duplicate Tab", and get a
    /// copy of some *other* tab. The command is addressed by the clicked item, so the new tab carries
    /// that row's address.
    @Test("Duplicate Tab copies the row that was clicked, not the active pane")
    func duplicateTargetsTheClickedRow() throws {
        let controller = makeController()
        controller.openTab(url: URL(string: "https://clicked.example"))
        let clicked = try #require(controller.activePane?.itemID)
        controller.openTab(url: URL(string: "https://active.example"))
        #expect(controller.panes.count == 3, "the premise: the clicked row is not the active pane")

        controller.perform(CommandID("cmd.addSplitView"), target: clicked)

        #expect(controller.panes.count == 4, "a duplicate is a new tab, and so a new pane")
        #expect(controller.activeItem?.url == URL(string: "https://clicked.example"),
                "the new tab carries the clicked row's address")
    }

    /// Closing the pane that happened to be active when somebody right-clicked a different one is the
    /// worst outcome here — worse than a disabled item — so the close is addressed by item too.
    @Test("Close this Split Pane closes the clicked pane and leaves the active pane alone")
    func closeTargetsTheClickedRow() throws {
        let controller = makeController()
        controller.openTab(url: nil)
        controller.openTab(url: nil)
        let clicked = try #require(controller.panes.first?.itemID)
        let active = try #require(controller.activePane?.itemID)
        #expect(controller.panes.count == 3)
        #expect(clicked != active)

        controller.perform(CommandID("cmd.closeSplitPane"), target: clicked)

        #expect(controller.panes.count == 2)
        #expect(controller.panes.contains { $0.itemID == clicked } == false,
                "the clicked row's pane closed")
        #expect(controller.activePane?.itemID == active,
                "the active pane was not the clicked one, so it must not move")
    }

    /// The width verb, likewise addressed by the item the pane shows.
    @Test("Cycle Pane Width resizes the clicked pane, not the active one")
    func cycleWidthTargetsTheClickedRow() throws {
        let controller = makeController()
        controller.openTab(url: nil)
        let active = try #require(controller.activePane?.id)
        let clicked = try #require(controller.panes.first { $0.id != active }?.itemID)

        controller.perform(CommandID("cmd.cyclePaneWidth"), target: clicked)

        #expect(controller.panes.first { $0.itemID == clicked }?.widthMode == .wide1024,
                "the clicked pane advanced one preset")
        #expect(controller.panes.first { $0.id == active }?.widthMode == .contain,
                "the active pane's width is untouched")
    }

    /// The same verb on a pane carrying the agent's custom override: cycling is a person's preset
    /// choice addressed at the clicked row, and the override must not survive it (DEC-24) — or the
    /// row would report a preset while rendering the agent's width.
    @Test("Cycle Pane Width drops a custom override on the clicked pane")
    func cycleDropsTheCustomOverrideOnTheClickedRow() throws {
        let controller = makeController()
        controller.openTab(url: nil)
        let clicked = try #require(controller.panes.first?.itemID)
        let paneID = try #require(controller.panes.first { $0.itemID == clicked }?.id)

        controller.setPaneWidth(.contain, customWidth: 900, for: paneID)
        controller.perform(CommandID("cmd.cyclePaneWidth"), target: clicked)

        let pane = try #require(controller.panes.first { $0.id == paneID })
        #expect(pane.widthMode == .wide1024, "the clicked pane advanced one preset from the one it carried")
        #expect(pane.customWidth == nil, "cycling is an explicit preset choice, so the agent's override is gone")
        #expect(pane.viewportWidth == 1024)
    }

    /// The clicked row identifies its closest split group. With two panes this is the root;
    /// mixed layouts have additional local-group coverage in PaneWorkspaceTests.
    @Test("Rotate Pane Group rotates the group containing the clicked row")
    func toggleTargetsTheClickedRowsSpace() throws {
        let controller = makeController()
        controller.openTab(url: nil)
        let clicked = try #require(controller.panes.first?.itemID)
        #expect(controller.paneArrangement == .row)

        controller.perform(CommandID("cmd.toggleSplitOrientation"), target: clicked)

        #expect(controller.paneArrangement == .column)
    }

    /// The availability rule, and its wording, are the registry's — the same `Command` and the same
    /// `unavailableReason(in:)` the ⌘K palette asks. A hand-rolled `panes.count > 1` in the menu would
    /// be a second copy of this rule, which is exactly the drift the context menu must not introduce.
    @Test("the pane verbs take their availability, and their wording, from the registry")
    func availabilityComesFromTheRegistry() throws {
        let controller = makeController()
        let registry = controller.registry
        let splitScoped = [CommandID("cmd.toggleSplitOrientation"), CommandID("cmd.closeSplitPane")]

        // One pane: the split-scoped verbs are unavailable, in ⌘K's own words.
        #expect(controller.panes.count == 1)
        let one = controller.commandContext
        for id in splitScoped {
            let command = try #require(registry.command(id))
            #expect(command.isEnabled(in: one) == false)
            #expect(command.unavailableReason(in: one) == "Needs a split view")
        }

        // Two panes: available, and no reason to show.
        controller.openTab(url: nil)
        let two = controller.commandContext
        for id in splitScoped {
            let command = try #require(registry.command(id))
            #expect(command.isEnabled(in: two))
            #expect(command.unavailableReason(in: two) == nil)
        }

        // The width verb is gated on `.activeTab`, and that reason is the palette's too.
        let width = try #require(registry.command(CommandID("cmd.cyclePaneWidth")))
        #expect(width.unavailableReason(in: .empty) == "Needs an open tab")
    }
}
