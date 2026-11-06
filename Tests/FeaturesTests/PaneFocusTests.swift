import AppKit
import BaseKit
import EngineBridge
import SwiftUI
import Testing

@testable import Features
@testable import UI

@MainActor
@Suite("Temporary pane focus", .serialized)
struct PaneFocusTests {
    private struct Harness {
        let controller: BrowserController
        let engine: FakeEngine
        let panes: [ContentPane]
        let otherSpaceID: SpaceID
    }

    private func harness() -> Harness {
        let profile = EngineProfileID.mint()
        let items = (0..<3).map { SidebarItem(content: .tab(TabContent(url: URL(string: "https://page\($0).example")))) }
        let panes = items.map { ContentPane(itemID: $0.id) }
        var space = Space(title: "Panes", profileID: profile, unpinned: items, content: panes, activePaneID: panes[0].id)
        _ = space.setPaneLayout(.split(id: "outer", arrangement: .row, fraction: 0.3, first: .pane(panes[0].id),
            second: .split(id: "inside", arrangement: .column, fraction: 0.6,
                           first: .pane(panes[1].id), second: .pane(panes[2].id))))
        let other = Space(title: "Other", profileID: profile)
        let window = Window(spaces: [space, other], activeSpaceID: space.id)
        let engine = FakeEngine()
        let controller = BrowserController(engine: engine,
            workspace: Workspace(profiles: [Profile(id: profile, name: "Default")], windows: [window]), windowID: window.id)
        return Harness(controller: controller, engine: engine, panes: panes, otherSpaceID: other.id)
    }

    @Test("focusing the active pane preserves the entire workspace and unfinished person fields")
    func currentPaneIsPresentationOnly() throws {
        let h = harness(), c = h.controller
        let tab = try #require(c.makeTab(for: h.panes[0].itemID, in: NSView(), bounds: .zero))
        let selection = EngineSelection(text: "selected", box: .init(x: 10, y: 10, width: 50, height: 15))
        c.engineTab(tab, didChangeSelection: selection)
        let before = c.workspace
        c.omniboxText = "unfinished address α"
        c.personTurns.composer = "unfinished question β"
        #expect(!c.togglePaneFocus(paneID: .mint()) && c.selection != nil)
        #expect(c.togglePaneFocus())
        #expect(c.selection == nil && c.agentCursor == nil)
        #expect(c.expandedPaneID == h.panes[0].id && c.isPaneFocusMode)
        #expect(c.workspace == before && !c.commandContext.canUndo)
        #expect(c.omniboxText == "unfinished address α" && c.personTurns.composer == "unfinished question β")
        c.engineTab(tab, didChangeSelection: selection)
        #expect(c.restorePaneLayout() && c.selection == nil)
        #expect(!c.restorePaneLayout() && !c.isPaneFocusMode && c.workspace == before)
        #expect(h.engine.createdTabs.count == 1)
    }

    @Test("focus follows explicit selection and new tabs, while restore keeps the selected pane active")
    func selectedPaneStaysVisible() throws {
        let h = harness(), c = h.controller
        let tree = c.paneLayout
        c.omniboxText = "dirty"
        #expect(c.togglePaneFocus(paneID: h.panes[2].id))
        #expect(c.activePane?.id == h.panes[2].id && c.expandedPaneID == h.panes[2].id)
        #expect(c.omniboxText == "dirty")
        c.select(item: h.panes[1].itemID)
        #expect(c.expandedPaneID == h.panes[1].id)
        #expect(c.restorePaneLayout() && c.activePane?.id == h.panes[1].id && c.paneLayout == tree)
        #expect(c.togglePaneFocus())
        c.openTab(url: nil)
        #expect(c.expandedPaneID == c.activePane?.id && c.panes.count == 4)
    }

    @Test("space changes and single-pane collapse end focus permanently, including through Undo")
    func modeReconcilesWithWorkspace() throws {
        let h = harness(), c = h.controller
        let originalSpace = try #require(c.activeSpace?.id)
        #expect(c.togglePaneFocus())
        c.select(space: h.otherSpaceID)
        #expect(!c.isPaneFocusMode)
        c.select(space: originalSpace)
        #expect(!c.isPaneFocusMode && c.togglePaneFocus())
        c.perform(CommandID("cmd.archiveTab"), target: h.panes[2].itemID)
        #expect(c.isPaneFocusMode && c.panes.count == 2)
        c.perform(CommandID("cmd.archiveTab"), target: h.panes[1].itemID)
        #expect(!c.isPaneFocusMode && c.panes.count == 1)
        c.perform(CommandID("cmd.undo"))
        #expect(c.panes.count == 2 && !c.isPaneFocusMode)
    }

    @Test("Escape dismisses the top overlay before restoring the exact arranged tree")
    func overlayEscapePrecedence() {
        let h = harness(), c = h.controller
        let tree = c.paneLayout
        #expect(c.togglePaneFocus())
        c.isPalettePresented = true
        #expect(c.dismissTopmostOverlay() && !c.isPalettePresented && c.isPaneFocusMode)
        #expect(c.dismissTopmostOverlay() && !c.isPaneFocusMode && c.paneLayout == tree)
        #expect(!c.dismissTopmostOverlay())
    }

    @Test("Equalize reveals its one undoable layout edit, and an already balanced layout is revealed too")
    func equalizeUndoAndFocus() throws {
        let h = harness(), c = h.controller
        let before = try #require(c.paneLayout)
        #expect(c.togglePaneFocus() && c.equalizePanes())
        let after = try #require(c.paneLayout)
        #expect(after == before.equalized() && !c.equalizePanes())
        #expect(!c.isPaneFocusMode && c.paneLayout == after)
        #expect(c.togglePaneFocus() && c.equalizePanes() && !c.isPaneFocusMode)
        #expect(c.togglePaneFocus())
        c.perform(CommandID("cmd.undo"))
        #expect(c.paneLayout == before && !c.commandContext.canUndo && !c.isPaneFocusMode)
        c.perform(CommandID("cmd.redo"))
        #expect(c.paneLayout == after)
    }

    @Test("focus commands refuse stale targets and one pane, with palette availability matching")
    func focusCommandGuards() throws {
        let h = harness(), c = h.controller
        #expect(!c.togglePaneFocus(paneID: .mint()) && !c.isPaneFocusMode)
        let focus = try #require(c.registry.command(CommandID("cmd.togglePaneFocus")))
        let equalize = try #require(c.registry.command(CommandID("cmd.equalizePanes")))
        #expect(focus.isEnabled(in: c.commandContext) && equalize.isEnabled(in: c.commandContext))
        c.perform(focus.id, target: h.panes[2].itemID)
        #expect(c.expandedPaneID == h.panes[2].id)
        c.perform(focus.id, target: h.panes[2].itemID)
        #expect(!c.isPaneFocusMode)
        c.perform(CommandID("cmd.archiveTab"), target: h.panes[2].itemID)
        c.perform(CommandID("cmd.archiveTab"), target: h.panes[1].itemID)
        #expect(!c.togglePaneFocus() && !c.equalizePanes())
        #expect(!focus.isEnabled(in: c.commandContext) && !equalize.isEnabled(in: c.commandContext))
    }

    @Test("a hidden native host releases only its own responder and preserves its browser")
    func nativeHostVisibility() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = root
        let editor = NSTextView(frame: root.bounds)
        var creations = 0
        let host = EngineTabHostView { _, _ in
            creations += 1
            return FakeEngineTab(profileID: .mint(), view: editor)
        }
        host.frame = root.bounds
        root.addSubview(host)
        let tabCandidate = host.tab
        let tab = try #require(tabCandidate)
        let editorAccepted = window.makeFirstResponder(editor)
        #expect(editorAccepted)
        host.setPaneVisible(false)
        let hiddenAndNotHittable = host.isHidden && host.hitTest(CGPoint(x: 20, y: 20)) == nil
        let editorReleased = window.firstResponder !== editor
        #expect(hiddenAndNotHittable)
        #expect(editorReleased)
        host.setPaneVisible(true)
        let sameBrowserRestored = host.tab?.id == tab.id && creations == 1 && !host.isHidden
        #expect(sameBrowserRestored)
        let outside = NSTextView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        root.addSubview(outside)
        let outsideAccepted = window.makeFirstResponder(outside)
        #expect(outsideAccepted)
        host.setPaneVisible(false)
        let outsideRetained = window.firstResponder === outside
        #expect(outsideRetained)
    }

    @Test("the actual focused canvas fills a compact viewport without remounting any native hosts")
    func stableCanvasHosts() async throws {
        let h = harness(), c = h.controller
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 260, height: 240),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosted = NSHostingView(rootView: PaneWorkspaceView(controller: c) { pane in
            EngineWebView(isVisible: c.expandedPaneID == nil || c.expandedPaneID == pane.id) { parent, bounds in
                c.makeTab(for: pane.itemID, in: parent, bounds: bounds)
            }
        })
        hosted.frame = CGRect(x: 0, y: 0, width: 260, height: 240)
        window.contentView = hosted
        func hosts(in view: NSView) -> [EngineTabHostView] {
            (view as? EngineTabHostView).map { [$0] } ?? view.subviews.flatMap { hosts(in: $0) }
        }
        func settle(_ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !predicate() && ContinuousClock.now < deadline {
                hosted.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await settle { hosts(in: hosted).count == 3 && h.engine.createdTabs.count == 3 }
        let before = hosts(in: hosted)
        let identities = Set(before.map(ObjectIdentifier.init))
        let browsersByHost = Dictionary(uniqueKeysWithValues: before.compactMap { host in
            host.tab.map { (ObjectIdentifier(host), $0.id) }
        })
        let initialHostCount = before.count
        #expect(initialHostCount == 3)
        #expect(c.togglePaneFocus())
        try await settle { hosts(in: hosted).filter { !$0.isHidden }.count == 1 }
        hosted.layoutSubtreeIfNeeded()
        let during = hosts(in: hosted)
        let duringIDs = Set(during.map(ObjectIdentifier.init))
        let duringCreationCount = h.engine.createdTabs.count
        #expect(duringIDs == identities && duringCreationCount == 3)
        let visibleCandidate = during.first { !$0.isHidden }
        let visible = try #require(visibleCandidate)
        let visibleBounds = visible.bounds
        #expect(abs(visibleBounds.width - 260) < 1 && abs(visibleBounds.height - 240) < 1)
        for hidden in during where hidden.isHidden {
            let hiddenRejectsInput = hidden.hitTest(CGPoint(x: 10, y: 10)) == nil
            #expect(hiddenRejectsInput)
        }
        func targets(in view: NSView) -> [PaneDropTarget.Destination] {
            (view as? PaneDropTarget.Destination).map { [$0] } ?? view.subviews.flatMap { targets(in: $0) }
        }
        let destinations = targets(in: hosted)
        let payload = PaneDragItem(spaceID: try #require(c.activeSpace?.id.rawValue), itemID: h.panes[1].itemID.rawValue)
        let destinationCount = destinations.count
        let acceptingDestinationCount = destinations.filter { $0.configuration?.accepts(payload) == true }.count
        #expect(destinationCount == 3)
        #expect(acceptingDestinationCount == 1)
        c.activatePane(at: CGPoint(x: 20, y: 20), in: window)
        #expect(c.activePane?.id == h.panes[0].id)
        #expect(c.restorePaneLayout())
        try await settle { hosts(in: hosted).allSatisfy { !$0.isHidden } }
        let restored = hosts(in: hosted)
        let restoredIDs = Set(restored.map(ObjectIdentifier.init))
        let restoredBrowsersByHost = Dictionary(uniqueKeysWithValues: restored.compactMap { host in
            host.tab.map { (ObjectIdentifier(host), $0.id) }
        })
        let finalCreationCount = h.engine.createdTabs.count
        #expect(restoredIDs == identities && restoredBrowsersByHost == browsersByHost)
        #expect(finalCreationCount == 3)
    }

    @Test("a successful layout move reveals its result instead of leaving other panes hidden")
    func layoutMoveRestoresPresentation() {
        let h = harness(), c = h.controller
        #expect(c.togglePaneFocus())
        #expect(c.placePaneItem(h.panes[2].itemID, relativeTo: h.panes[0].id, position: .center))
        #expect(!c.isPaneFocusMode && c.activePane?.id == h.panes[0].id)
        #expect(c.commandContext.canUndo)
    }

    @Test("the real focused header enables only its native menu while hidden sources reject input")
    func focusedHeaderOwnsOverlappingControls() async throws {
        let h = harness(), c = h.controller
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1280, height: 650),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosted = NSHostingView(rootView: BrowserRootView(controller: c))
        hosted.frame = CGRect(x: 0, y: 0, width: 1280, height: 650)
        window.contentView = hosted
        func headers(in view: NSView) -> [PaneDragHandle.Source] {
            if let source = view as? PaneDragHandle.Source, source.identifier?.rawValue == "pane-header-drag" { return [source] }
            return view.subviews.flatMap { headers(in: $0) }
        }
        func settle(_ predicate: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while !predicate() && ContinuousClock.now < deadline {
                hosted.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            hosted.layoutSubtreeIfNeeded()
        }
        try await settle { headers(in: hosted).count == 3 && headers(in: hosted).allSatisfy(\.dragInputReady) }
        #expect(c.togglePaneFocus(paneID: h.panes[0].id))
        try await settle {
            let all = headers(in: hosted)
            return all.count == 3 && all.filter(\.dragInputReady).count == 1
                && (all.first(where: { $0.itemID == h.panes[0].itemID.rawValue })?.bounds.width ?? 0) > 1000
        }
        let all = headers(in: hosted)
        let focusedCandidate = all.first { $0.itemID == h.panes[0].itemID.rawValue }
        let focused = try #require(focusedCandidate)
        let focusedReady = focused.dragInputReady
        #expect(focusedReady)
        for hidden in all where hidden !== focused {
            let hiddenRejectsInput = !hidden.dragInputReady && hidden.hitTest(hidden.convert(CGPoint(x: 12, y: 12), to: hidden.superview)) == nil
            #expect(hiddenRejectsInput)
        }
        let controls = focused.excludedControls.sorted { $0.minX < $1.minX }
        #expect(controls.count == 2)
        let menu = try #require(controls.dropLast().last)
        let local = CGPoint(x: menu.midX, y: menu.midY)
        let nativeHit = hosted.hitTest(hosted.convert(focused.convert(local, to: nil), from: nil))
        let headerHitExists = nativeHit != nil
        #expect(headerHitExists)
        func nativeControls(in view: NSView) -> [NSControl] {
            (view as? NSControl).map { [$0] } ?? view.subviews.flatMap { nativeControls(in: $0) }
        }
        let menuFrames = all.compactMap { header -> CGRect? in
            let controls = header.excludedControls.sorted { $0.minX < $1.minX }
            guard controls.count >= 2 else { return nil }
            return header.convert(controls[controls.count - 2], to: nil)
        }
        // SwiftUI's Menu exposes a real NSPopUpButton even in this never-shown test window.
        // Inspect those actual controls; accessibility hit testing of a hidden window only
        // returns its root AXGroup and cannot establish executed menu-command routing.
        let nativeMenus = nativeControls(in: hosted).compactMap { $0 as? NSPopUpButton }.filter { control in
            let frame = control.convert(control.bounds, to: nil)
            return menuFrames.contains { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }
        }
        let menuCount = nativeMenus.count
        let enabledMenuCount = nativeMenus.filter(\.isEnabled).count
        let disabledMenuCount = nativeMenus.filter { !$0.isEnabled }.count
        #expect(menuCount == 3 && enabledMenuCount == 1 && disabledMenuCount == 2)
        let enabledCandidate = nativeMenus.first(where: \.isEnabled)
        let enabledMenu = try #require(enabledCandidate)
        let enabledFrame = enabledMenu.convert(enabledMenu.bounds, to: nil)
        let focusedFrame = focused.convert(menu, to: nil)
        #expect(focusedFrame.contains(CGPoint(x: enabledFrame.midX, y: enabledFrame.midY)))
    }
}
