import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// The **model** half of the sidebar drag. The gesture itself is a view concern that only a hand can
/// verify, but what it calls — `move(itemID:to:at:)` — is where the ordering, the tier change and the
/// single undo entry have to be right, and those are testable.
@MainActor
@Suite("Sidebar reorder")
struct SidebarReorderTests {

    private func makeController() -> (BrowserController, [SidebarItemID]) {
        let profile = EngineProfileID.mint()
        let space = Space(
            title: "S",
            profileID: profile,
            unpinned: [
                SidebarItem(content: .tab(TabContent(url: URL(string: "https://a.example")))),
                SidebarItem(content: .tab(TabContent(url: URL(string: "https://b.example")))),
                SidebarItem(content: .tab(TabContent(url: URL(string: "https://c.example")))),
            ]
        )
        let workspace = Workspace(
            profiles: [Profile(id: profile, name: "Default")],
            windows: [Window(spaces: [space])]
        )
        let controller = BrowserController(
            engine: FakeEngine(),
            workspace: workspace,
            windowID: workspace.windows[0].id
        )
        return (controller, space.unpinned.map(\.id))
    }

    private func hosts(_ controller: BrowserController, _ tier: SidebarTier) -> [String] {
        controller.activeSpace?.items(in: tier).map { $0.url?.host() ?? "?" } ?? []
    }

    @Test("a reorder within a tier is one undoable edit")
    func reorderWithinTier() throws {
        let (controller, ids) = makeController()
        #expect(hosts(controller, .unpinned) == ["a.example", "b.example", "c.example"])

        #expect(controller.move(itemID: ids[2], to: .unpinned, at: 0))
        #expect(hosts(controller, .unpinned) == ["c.example", "a.example", "b.example"])
        #expect(controller.commandContext.canUndo, "the reorder must be one entry on the undo stack")

        controller.perform(CommandID("cmd.undo"))
        #expect(hosts(controller, .unpinned) == ["a.example", "b.example", "c.example"])
    }

    /// Dropping an item back where it already is must not record an edit, or ⌘Z would offer to undo
    /// a drag that never moved anything.
    @Test("a drop that changes nothing records no edit")
    func noOpDropIsNotRecorded() throws {
        let (controller, ids) = makeController()
        #expect(controller.move(itemID: ids[1], to: .unpinned, at: 2) == false)
        #expect(controller.commandContext.canUndo == false)
    }

    @Test("a drop into another tier moves the item there")
    func crossTierDrop() throws {
        let (controller, ids) = makeController()
        #expect(controller.move(itemID: ids[0], to: .pinned, at: 0))
        #expect(hosts(controller, .pinned) == ["a.example"])
        #expect(hosts(controller, .unpinned) == ["b.example", "c.example"])
    }

    /// The same-tier index shift is the subtle one: removing an item from above the destination moves
    /// everything after it left, so a downward drag must land where the pointer was, not one past it.
    @Test("a downward drag lands where the pointer was, not one past it")
    func downwardDragAccountsForTheShift() throws {
        let (controller, ids) = makeController()
        // b (index 1) dropped below c: the view asks for index 3, the shift lands it at 2.
        _ = controller.move(itemID: ids[1], to: .unpinned, at: 3)
        #expect(hosts(controller, .unpinned) == ["a.example", "c.example", "b.example"])
    }
}
