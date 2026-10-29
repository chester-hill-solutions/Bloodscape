import AppKit
import BaseKit
import EngineBridge
import Features
import Foundation
import Testing

/// W2: `Sources/Features` had no test target and no engine double, so the controller's mutating
/// path — the thing that actually changes a `Workspace` — could only be verified by hand. These
/// tests drive a real `BrowserController` against `FakeEngine`, which means the same code path the
/// app runs is exercised with the engine side recorded rather than rendered.
@MainActor
@Suite("BrowserController — driven against a fake engine")
struct BrowserControllerTests {

    /// A fresh controller on a bootstrapped workspace, with **no store**: nothing is persisted, so
    /// a test cannot leave a `workspace.json` behind or read someone else's.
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

    /// ⌘K orders its resting list by what the person invokes, so the recording must happen at the
    /// one choke point every surface shares — and must survive a relaunch, or the ordering resets
    /// to catalogue order every morning.
    @Test("performing a command teaches ⌘K, and the lesson survives a relaunch")
    func performingACommandRecordsUsage() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("command-usage-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let engine = FakeEngine()
        let workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let controller = BrowserController(
            engine: engine, workspace: workspace, windowID: workspace.windows[0].id,
            commandUsageStore: CommandUsageStore(url: url)
        )

        controller.perform(CommandID("cmd.newTab"))
        #expect(controller.commandUsage.counts[CommandID("cmd.newTab")] == 1)
        #expect(CommandUsageStore(url: url).load().counts[CommandID("cmd.newTab")] == 1,
                "the ordering must be on disk, not only in memory")

        // The ledger of unbuilt commands is now empty, so there is no "cannot run" command left to
        // use as the negative example — which is the point. The invariant is kept as a fact rather
        // than deleted: the moment something is declared unimplemented again, `recordCommandUsage`
        // must start filtering it out again, and the assertion below is what notices.
        #expect(CommandCatalog.unimplemented.isEmpty,
                "every catalogued command is performed; a new ledger entry needs a usage test")
    }

    /// A pane move re-hosts the browser, and CEF reports the interrupted load as `ERR_ABORTED`.
    /// Recording that as a page failure put a "stopped before it loaded" banner over a page that was
    /// on screen and fine — on every split. An abort is our own decision, never a page fault.
    @Test("an aborted load is not a page failure, a real error is")
    func abortIsNotRecordedAsFailure() throws {
        let (controller, engine) = makeController()
        guard let item = controller.activeItem?.id else {
            Issue.record("the bootstrap workspace has no tab")
            return
        }
        _ = controller.makeTab(for: item, in: NSView(), bounds: .zero)
        guard let tab = engine.createdTabs.last else {
            Issue.record("no engine tab was created")
            return
        }

        controller.engineTab(
            tab,
            didFail: EngineLoadFailure(code: -3, message: "ERR_ABORTED", url: "https://example.com")
        )
        #expect(controller.live(item).failure == nil,
                "an abort is self-inflicted; it must not raise a failure banner")

        controller.engineTab(
            tab,
            didFail: EngineLoadFailure(code: -2, message: "ERR_FAILED", url: "https://example.com")
        )
        #expect(controller.live(item).failure?.code == -2,
                "a real load error still reaches the banner")
    }

    @Test("opening a tab mutates the workspace and adds a pane")
    func openingATabChangesTheWorkspace() throws {
        let (controller, _) = makeController()
        let spaceID = try #require(controller.activeSpace?.id)
        let panesBefore = controller.panes.count
        let itemsBefore = try #require(controller.workspace.space(spaceID)?.unpinned.count)

        controller.openTab(url: URL(string: "https://example.com"))

        #expect(controller.panes.count == panesBefore + 1, "a tab must be shown, not merely listed")
        #expect(controller.workspace.space(spaceID)?.unpinned.count == itemsBefore + 1)
        #expect(controller.activePane != nil, "a new tab becomes the active pane")
    }

    /// The proof that the engine is *injected* rather than reached through a global: the commands
    /// the controller executes land on the fake tab, which records them.
    @Test("the controller drives the injected engine tab")
    func theControllerDrivesTheInjectedTab() throws {
        let (controller, engine) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        let url = try #require(URL(string: "https://example.com"))

        // Create the browser the way the pane's host view does, then observe what commands do to it.
        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)
        let tab = try #require(engine.createdTabs.first)

        controller.navigate(itemID: itemID, to: url)
        #expect(tab.calls.contains(.load(url)))

        controller.perform(CommandID("cmd.reload"), target: itemID)
        #expect(tab.calls.contains(.reload(ignoringCache: false)))

        controller.perform(CommandID("cmd.zoomIn"))
        #expect(tab.calls.contains(.setZoom(0.25)))
    }

    @Test("undo restores the workspace a mutation changed")
    func undoRestoresThePreviousState() throws {
        let (controller, _) = makeController()
        let spaceID = try #require(controller.activeSpace?.id)
        let panesBefore = controller.panes.count
        let itemsBefore = try #require(controller.workspace.space(spaceID)?.unpinned.count)

        controller.openTab(url: URL(string: "https://example.com"))
        #expect(controller.commandContext.canUndo, "the edit must be on the stack to be undone")

        controller.perform(CommandID("cmd.undo"))

        #expect(controller.panes.count == panesBefore)
        #expect(controller.workspace.space(spaceID)?.unpinned.count == itemsBefore)
        #expect(controller.workspace.archive.isEmpty,
                "undoing a new tab must leave no archive entry — otherwise every undo fills it")
        #expect(controller.commandContext.canRedo, "an undone edit must be redoable")
    }

    /// Closing is the operation that touches *both* the workspace and the engine, so it is the
    /// one that fails hardest when they drift: a stale `tabsByItem` entry would address a closed
    /// browser. It is also the case undo must reverse in full.
    @Test("archiving a tab closes its engine tab, and undo brings both back")
    func archivingATabClosesTheEngineTabAndUndoRestoresIt() throws {
        let (controller, engine) = makeController()
        let itemID = try #require(controller.activePane?.itemID)

        _ = controller.makeTab(for: itemID, in: NSView(), bounds: .zero)
        let tab = try #require(engine.createdTabs.first)
        controller.openTab(url: URL(string: "https://example.com"))
        let panesBefore = controller.panes.count

        controller.perform(CommandID("cmd.archiveTab"), target: itemID)

        #expect(tab.calls.contains(.close), "the browser goes with the pane")
        #expect(controller.panes.count == panesBefore - 1)
        #expect(controller.workspace.archive.count == 1, "closing must archive, not destroy")

        controller.perform(CommandID("cmd.undo"))

        #expect(controller.panes.count == panesBefore)
        #expect(controller.workspace.archive.isEmpty, "undo must drop the archive entry it created")
    }

    /// ⌃⇥ and ⌃⇧⇥ — two of the eight shortcuts the catalogue advertised and nothing honoured.
    ///
    /// The unit is the space's **unpinned tab**, which is the decision that settled the fork this file
    /// used to carry: ⌘1…⌘9 address that list, so the cycle walks it too. The old reading — panes —
    /// answered "Only one tab" for a space with one pane and several tabs, which is the ordinary shape
    /// and the opposite of what ⌃⇥ means anywhere else.
    @Test("next and previous tab cycle the sidebar's tabs, and wrap at both ends")
    func cyclingTabs() throws {
        let (controller, _) = makeController()
        controller.openTab(url: nil)
        controller.openTab(url: nil)
        let tabs = try #require(controller.activeSpace?.unpinned.map(\.id))
        #expect(tabs.count == 3, "the bootstrapped tab plus two opened ones")
        #expect(controller.activePane?.itemID == tabs[2], "a newly opened tab becomes the active pane")

        controller.perform(CommandID("cmd.nextTab"))
        #expect(controller.activePane?.itemID == tabs[0], "next wraps past the last tab")

        controller.perform(CommandID("cmd.previousTab"))
        #expect(controller.activePane?.itemID == tabs[2], "previous wraps back past the first")
    }

    /// The case that settled the fork: **one pane, three tabs.** Under the old reading this answered
    /// "Only one tab", which is the one thing ⌃⇥ must never say in a browser that has tabs.
    ///
    /// The workspace is built by hand rather than with `openTab`, because `openTab` gives each tab its
    /// own pane — and this test exists precisely to show that the pane count is not what decides the
    /// cycle.
    @Test("next tab moves between tabs even when the space shows a single pane")
    func cyclingTabsWithOnePane() throws {
        var workspace = Workspace.bootstrap(defaultProfileID: .mint())
        let windowID = try #require(workspace.windows.first?.id)
        let spaceID = try #require(workspace.windows.first?.spaces.first?.id)
        workspace.updateSpace(spaceID) { space in
            for host in ["https://two.example", "https://three.example"] {
                space.append(SidebarItem(content: .tab(TabContent(url: URL(string: host)!))), to: .unpinned)
            }
        }
        let controller = BrowserController(engine: FakeEngine(), workspace: workspace, windowID: windowID)
        let tabs = try #require(controller.activeSpace?.unpinned.map(\.id))
        #expect(tabs.count == 3)
        #expect(controller.panes.count == 1, "the premise: one pane, three tabs")
        #expect(controller.activePane?.itemID == tabs[0])

        controller.perform(CommandID("cmd.nextTab"))

        #expect(controller.panes.count == 1, "cycling a tab must not invent a pane")
        #expect(controller.activePane?.itemID == tabs[1], "⌃⇥ moves to the next tab, not to nothing")
    }

    /// The other end of the same rule: with nothing to cycle to, the command says so rather than
    /// appearing to do nothing — the same call `cycleSpace` makes for a single-space window.
    @Test("next tab with one tab changes nothing and says so")
    func cyclingTabsWithOneTab() throws {
        let (controller, _) = makeController()
        let only = try #require(controller.activePane?.itemID)

        controller.perform(CommandID("cmd.nextTab"))

        #expect(controller.activePane?.itemID == only)
    }

    @Test("toggle split orientation flips the space's arrangement, and refuses a lone pane")
    func togglingSplitOrientation() throws {
        let (controller, _) = makeController()

        // One pane is both a row and a column, so the command must say so rather than toggle into a
        // state no one can see. The guard mirrors `supportsSplitView` so a ⌘K invocation that raced
        // the requirement still gets an honest answer.
        #expect(controller.panes.count == 1)
        controller.perform(CommandID("cmd.toggleSplitOrientation"))
        #expect(controller.paneArrangement == .row, "a lone pane must not pretend to have flipped")

        // Two panes: the arrangement is the space's, and toggling walks row ⇄ column.
        controller.openTab(url: URL(string: "https://example.com"))
        #expect(controller.panes.count == 2)

        controller.perform(CommandID("cmd.toggleSplitOrientation"))
        #expect(controller.paneArrangement == .column)
        #expect(controller.activeSpace?.arrangement == .column, "the choice is stored on the space")

        controller.perform(CommandID("cmd.toggleSplitOrientation"))
        #expect(controller.paneArrangement == .row)
    }

    /// Pane focus, the other half of the ⌃⇥ fork. ⌃⇥ moves the **tab** the active pane shows
    /// (`cyclingTabs` above); this moves focus **between the panes**, and the model's active pane is
    /// what changes — which is the accent line, the omnibox and the agent surface all following from
    /// one place. It wraps like the tab cycle and the space switcher, so the key always reaches a pane.
    @Test("next and previous pane move the active pane, and wrap at both ends")
    func cyclingPaneFocus() throws {
        let (controller, _) = makeController()
        controller.openTab(url: nil)
        controller.openTab(url: nil)
        let panes = try #require(controller.activeSpace?.content.map(\.id))
        #expect(panes.count == 3, "the bootstrapped pane plus two opened ones")
        #expect(controller.activePane?.id == panes[2], "a newly opened tab becomes the active pane")

        controller.perform(CommandID("cmd.nextPane"))
        #expect(controller.activePane?.id == panes[0], "next wraps past the last pane")

        controller.perform(CommandID("cmd.previousPane"))
        #expect(controller.activePane?.id == panes[2], "previous wraps back past the first")

        controller.perform(CommandID("cmd.previousPane"))
        #expect(controller.activePane?.id == panes[1], "and steps back one more")
    }

    /// The pane count is what gates this, unlike the tab cycle: with one pane there is no other pane
    /// to move to, so the command says so rather than appearing to do nothing. The requirement
    /// (`.supportsSplitView`) greys it out in the menu; this is the model's answer for a palette call
    /// that raced the requirement — the same two-layer posture `toggleSplitOrientation` takes.
    @Test("pane focus refuses a lone pane rather than pretending to move")
    func paneFocusWithOnePane() throws {
        let (controller, _) = makeController()
        let only = try #require(controller.activePane?.id)
        #expect(controller.panes.count == 1)

        controller.perform(CommandID("cmd.nextPane"))
        #expect(controller.activePane?.id == only, "one pane is nothing to move between")

        controller.perform(CommandID("cmd.previousPane"))
        #expect(controller.activePane?.id == only)
    }

    /// Escape while editing, and a click away from a half-typed address, both mean "never mind". Without
    /// this the bar keeps the abandoned typing, so the next ⌘L reads as though the page changed — the one
    /// thing an address bar must never imply.
    @Test("reverting the omnibox restores the address the tab is actually showing")
    func revertingTheOmnibox() throws {
        let (controller, _) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        controller.navigate(itemID: itemID, to: URL(string: "https://example.com/a")!)
        #expect(controller.omniboxText == "example.com/a", "the bar shows the live address")

        controller.omniboxText = "half-typed nonsense"
        controller.revertOmnibox()

        #expect(controller.omniboxText == "example.com/a", "and reverting puts the real one back")
    }

    /// Escape while editing. Decided on the model rather than in the view because Stop Loading binds
    /// Escape as a **menu key equivalent**, and key equivalents are consumed before the responder chain —
    /// so the view's own `.onExitCommand` would never see it while a page was loading.
    @Test("ending address-bar editing puts the real address back and asks the view to drop focus")
    func endingOmniboxEditing() throws {
        let (controller, _) = makeController()
        let itemID = try #require(controller.activePane?.itemID)
        controller.navigate(itemID: itemID, to: URL(string: "https://example.com/a")!)
        controller.isOmniboxEditing = true
        controller.omniboxText = "half-typed nonsense"
        let blursBefore = controller.omniboxBlurRequest

        controller.endOmniboxEditing()

        #expect(controller.omniboxText == "example.com/a")
        #expect(controller.omniboxBlurRequest == blursBefore + 1, "the view is asked to drop focus")
        #expect(controller.isOmniboxEditing == false)
    }

    /// The other half, and the half that keeps the page working: Escape pressed *outside* the field is
    /// not ours. Every modern site uses Escape to close a menu, a lightbox or a dialog, and a browser
    /// that eats it is a browser you cannot use on the web.
    @Test("ending editing is inert when the field was not being edited, so Escape still reaches the page")
    func endingOmniboxEditingWhenNotEditing() throws {
        let (controller, _) = makeController()
        controller.isOmniboxEditing = false
        let blursBefore = controller.omniboxBlurRequest

        controller.endOmniboxEditing()

        #expect(controller.omniboxBlurRequest == blursBefore, "nothing was editing, so nothing is asked to blur")
    }
}
