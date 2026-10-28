import AppKit
import BaseKit
import EngineBridge
import Foundation
import Testing

@testable import Features

@MainActor
@Suite("Pane workspace placement and geometry")
struct PaneWorkspaceTests {
    private let a = PaneID(rawValue: "pn_a"), b = PaneID(rawValue: "pn_b"), c = PaneID(rawValue: "pn_c")

    private var mixed: PaneLayout {
        .split(id: "outer", arrangement: .row, fraction: 0.5, first: .pane(a),
               second: .split(id: "right", arrangement: .column, fraction: 0.5,
                              first: .pane(b), second: .pane(c)))
    }

    private struct Harness {
        let controller: BrowserController
        let engine: FakeEngine
        let items: [SidebarItemID]
        let panes: [PaneID]
        let foreignItem: SidebarItemID
    }

    private func harness(hidden: Bool = false) -> Harness {
        let profile = EngineProfileID.mint()
        let items = (0..<(hidden ? 4 : 3)).map { index in
            SidebarItem(content: .tab(TabContent(url: URL(string: "https://page\(index).example"))))
        }
        let panes = items.prefix(3).map { ContentPane(itemID: $0.id) }
        let space = Space(title: "Workspace", profileID: profile, unpinned: items,
                          content: panes, activePaneID: panes[0].id)
        let foreign = SidebarItem(content: .tab(TabContent(url: URL(string: "https://elsewhere.example"))))
        let other = Space(title: "Other", profileID: profile, unpinned: [foreign],
                          content: [ContentPane(itemID: foreign.id)])
        let window = Window(spaces: [space, other], activeSpaceID: space.id)
        let workspace = Workspace(profiles: [Profile(id: profile, name: "Default")], windows: [window])
        let engine = FakeEngine()
        let controller = BrowserController(engine: engine, workspace: workspace, windowID: window.id)
        return Harness(controller: controller, engine: engine, items: items.map(\.id), panes: panes.map(\.id),
                       foreignItem: foreign.id)
    }

    @Test("a full-height page beside two stacked pages resolves without overlapping content")
    func mixedFrames() throws {
        let layout = PaneLayoutGeometry(layout: mixed, available: CGSize(width: 1_000, height: 700))
        let left = try #require(layout.frames[a]), top = try #require(layout.frames[b]), bottom = try #require(layout.frames[c])
        #expect(left.minX == 0 && left.minY == 0 && left.height == 700)
        #expect(top.minX == left.maxX + 6 && top.minY == 0)
        #expect(bottom.minX == top.minX && bottom.minY == top.maxY + 6)
        #expect(top.maxX == 1_000 && bottom.maxY == 700)
        #expect(!left.intersects(top) && !left.intersects(bottom) && !top.intersects(bottom))
        #expect(layout.splits.map(\.id) == ["outer", "right"])
    }

    @Test("rotating the right group leaves the left pane's frame unchanged")
    func localRotation() throws {
        let before = PaneLayoutGeometry(layout: mixed, available: CGSize(width: 1_200, height: 800))
        let rotated = try #require(mixed.togglingGroup(containing: b))
        let after = PaneLayoutGeometry(layout: rotated, available: CGSize(width: 1_200, height: 800))
        #expect(before.frames[a] == after.frames[a])
        #expect(after.frames[b]?.minY == after.frames[c]?.minY)
        #expect(after.frames[b]!.maxX + 6 == after.frames[c]!.minX)
    }

    @Test("nested divider resize leaves unrelated geometry alone and clamps both child minimums")
    func localResize() throws {
        let before = PaneLayoutGeometry(layout: mixed, available: CGSize(width: 1_000, height: 700))
        let divider = try #require(before.splits.first(where: { $0.id == "right" }))
        let changed = try #require(mixed.resizing(splitID: "right", fraction: divider.fraction(after: -10_000)))
        let after = PaneLayoutGeometry(layout: changed, available: before.size)
        #expect(after.frames[a] == before.frames[a])
        #expect(after.frames[b]?.height == CGFloat(PaneSizing.minimumLength))
        #expect(after.frames[c]!.height >= PaneSizing.minimumLength)
        #expect(after.frames[c]?.maxY == 700)
    }

    @Test("minimum canvas size keeps every pane reachable when the viewport is compact")
    func compactCanvas() {
        let geometry = PaneLayoutGeometry(layout: mixed, available: CGSize(width: 200, height: 200))
        #expect(geometry.size == CGSize(width: 326, height: 326))
        #expect(geometry.frames.values.allSatisfy { $0.width >= 160 && $0.height >= 160 })
        #expect(geometry.frames.values.allSatisfy { CGRect(origin: .zero, size: geometry.size).contains($0) })
    }

    @Test("a minimum-clamped divider gesture with no visible movement creates no resize")
    func clampedResizeIsNotAnEdit() throws {
        let tree = PaneLayout.split(id: "small", arrangement: .row, fraction: 0.1,
                                    first: .pane(a), second: .pane(b))
        let geometry = PaneLayoutGeometry(layout: tree, available: CGSize(width: 400, height: 300))
        let divider = try #require(geometry.splits.first)
        #expect(divider.leadingLength == 160)
        #expect(divider.changedFraction(after: -100) == nil)
        #expect(divider.changedFraction(after: 0) == nil)
        #expect(divider.changedFraction(after: 20) != nil)
        let transient = try #require(tree.resizing(splitID: divider.id, fraction: divider.fraction(after: -100)))
        #expect(PaneLayoutGeometry(layout: transient, available: geometry.size).frames == geometry.frames)
    }

    @Test("legacy proportions retain their weighted relationship through binary layout conversion")
    func legacyProportions() throws {
        let panes = [ContentPane(id: a, itemID: .mint(), share: 1),
                     ContentPane(id: b, itemID: .mint(), share: 2),
                     ContentPane(id: c, itemID: .mint(), share: 1)]
        let tree = try #require(PaneLayout.flat(panes: panes, arrangement: .row))
        let geometry = PaneLayoutGeometry(layout: tree, available: CGSize(width: 1_600, height: 700))
        let original = PaneSizing.lengths(for: panes.map(\.share), available: 1_600 - 12)
        for (index, pane) in panes.enumerated() {
            #expect(abs(geometry.frames[pane.id]!.width - original[index]) <= 6)
        }
    }

    @Test("pane drop zones select the nearest edge and a stable center swap region")
    func dropPositions() {
        let size = CGSize(width: 800, height: 400)
        #expect(PaneWorkspaceDropPosition.at(CGPoint(x: 10, y: 200), in: size) == .left)
        #expect(PaneWorkspaceDropPosition.at(CGPoint(x: 790, y: 200), in: size) == .right)
        #expect(PaneWorkspaceDropPosition.at(CGPoint(x: 400, y: 10), in: size) == .top)
        #expect(PaneWorkspaceDropPosition.at(CGPoint(x: 400, y: 390), in: size) == .bottom)
        #expect(PaneWorkspaceDropPosition.at(CGPoint(x: 400, y: 200), in: size) == .center)
    }

    @Test("moving an existing pane preserves browsers, active page, focus intent and unfinished address text")
    func liveIdentityAndIntent() throws {
        let h = harness(), controller = h.controller
        for item in h.items { _ = controller.makeTab(for: item, in: NSView(), bounds: .zero) }
        let browsers = h.items.compactMap { controller.tab(for: $0)?.id }
        let active = controller.activePane?.id
        let focus = controller.omniboxFocusRequest
        controller.omniboxText = "unfinished address 🦀"
        #expect(controller.placePaneItem(h.items[2], relativeTo: h.panes[1], position: .bottom))
        #expect(controller.activePane?.id == active)
        #expect(controller.omniboxText == "unfinished address 🦀" && controller.omniboxFocusRequest == focus)
        #expect(h.items.compactMap { controller.tab(for: $0)?.id } == browsers)
        #expect(h.engine.createdTabs.count == 3 && h.engine.createdTabs.allSatisfy { !$0.calls.contains(.close) })
        #expect(controller.cooperation.sharedTabs.isEmpty)
    }

    @Test("placement is one undoable edit and redo restores the same split identities")
    func undoRedo() throws {
        let h = harness(), controller = h.controller
        let original = controller.paneLayout
        #expect(controller.placePaneItem(h.items[2], relativeTo: h.panes[1], position: .bottom))
        let changed = controller.paneLayout
        #expect(changed != original)
        controller.perform(CommandID("cmd.undo"))
        #expect(controller.paneLayout == original)
        #expect(!controller.commandContext.canUndo)
        controller.perform(CommandID("cmd.redo"))
        #expect(controller.paneLayout == changed)
    }

    @Test("dropping a hidden same-space tab adds only a display pane and retains its browser on undo")
    func hiddenTabPlacement() throws {
        let h = harness(hidden: true), controller = h.controller
        let hidden = h.items[3]
        let browser = try #require(controller.makeTab(for: hidden, in: NSView(), bounds: .zero))
        #expect(controller.placePaneItem(hidden, relativeTo: h.panes[1], position: .bottom))
        #expect(controller.panes.count == 4 && controller.activeSpace?.allItems.count == 4)
        #expect(controller.tab(for: hidden)?.id == browser.id && h.engine.createdTabs.count == 1)
        controller.perform(CommandID("cmd.undo"))
        #expect(controller.panes.count == 3 && controller.item(hidden) != nil)
        #expect(controller.tab(for: hidden)?.id == browser.id)
        #expect(!h.engine.createdTabs[0].calls.contains(.close))
    }

    @Test("self, foreign-space, missing and invalid-size requests cannot mutate the pane workspace")
    func invalidTargets() {
        let h = harness(), controller = h.controller
        let original = controller.workspace
        #expect(!controller.placePaneItem(h.items[0], relativeTo: h.panes[0], position: .left))
        #expect(!controller.placePaneItem(h.foreignItem, relativeTo: h.panes[0], position: .left))
        #expect(!controller.placePaneItem(h.items[0], relativeTo: .mint(), position: .top))
        #expect(!controller.resizePaneSplit(id: "missing", fraction: 0.4))
        #expect(!controller.resizePaneSplit(id: "missing", fraction: .nan))
        #expect(!controller.togglePaneGroup(paneID: .mint()))
        controller.toggleSplitOrientation(inSpaceOf: h.foreignItem)
        controller.toggleSplitOrientation(inSpaceOf: .mint())
        #expect(controller.workspace == original && !controller.commandContext.canUndo)
    }

    @Test("local rotate and resize have reversible controller paths without page operations")
    func localControllerEdits() throws {
        let h = harness(), controller = h.controller
        #expect(controller.placePaneItem(h.items[2], relativeTo: h.panes[1], position: .bottom))
        let layout = try #require(controller.paneLayout)
        let geometry = PaneLayoutGeometry(layout: layout, available: CGSize(width: 1_200, height: 800))
        let split = try #require(geometry.splits.first(where: { $0.arrangement == .column }))
        #expect(controller.resizePaneSplit(id: split.id, fraction: 0.65))
        controller.perform(CommandID("cmd.undo"))
        #expect(controller.paneLayout == layout)
        #expect(controller.togglePaneGroup(paneID: h.panes[1]))
        let rotated = try #require(controller.paneLayout)
        let after = PaneLayoutGeometry(layout: rotated, available: CGSize(width: 1_200, height: 800))
        #expect(after.frames[h.panes[0]] == geometry.frames[h.panes[0]])
        #expect(h.engine.createdTabs.isEmpty)
    }

}
