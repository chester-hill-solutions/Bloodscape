import AppKit
import BaseKit
import EngineBridge
import Foundation
import SwiftUI
import Testing

@testable import Features
@testable import UI

/// Exercises the same native grip/anchor chain used by mouse callbacks, without synthesizing OS input.
@MainActor
@Suite("Native pane gesture routing", .serialized)
struct PaneNativeDragTests {
    @MainActor
    private final class Fixture {
        let window: NSWindow
        let parent: NSView
        let source: PaneDragHandle.Source
        let target: PaneDropTarget.Destination
        var updates: [CGPoint] = []
        var drops: [CGPoint] = []
        var payloads: [PaneDragItem] = []
        var exits = 0

        init() {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            parent = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
            window.contentView = parent
            source = PaneDragHandle.Source(frame: CGRect(x: 10, y: 350, width: 24, height: 24))
            source.spaceID = "sp_local"; source.itemID = "si_source"
            target = PaneDropTarget.Destination(frame: CGRect(x: 40, y: 60, width: 320, height: 240))
            parent.addSubview(source); parent.addSubview(target)
            target.configuration = PaneDropTarget(accepts: { $0.spaceID == "sp_local" },
                onUpdate: { [weak self] point, _ in self?.updates.append(point) },
                onExit: { [weak self] in self?.exits += 1 },
                onDrop: { [weak self] payload, point, size in
                    guard size == CGSize(width: 320, height: 240) else { return false }
                    self?.payloads.append(payload); self?.drops.append(point)
                    return true
                })
        }

        func close() { source.endPayload(); window.close() }
    }

    @Test("the native grip chain routes exact pane coordinates and clears only after drop")
    func completeGesture() throws {
        let f = Fixture(); defer { f.close() }
        let payload = try #require(f.source.beginPayload())
        #expect(f.source.updateDrag(at: CGPoint(x: 80, y: 220)))
        // Window origin is bottom-left; target origin is (40,60) and its own y axis is flipped.
        #expect(f.updates == [CGPoint(x: 40, y: 80)])
        #expect(PaneDragSession.shared.item == payload)
        #expect(f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        #expect(f.drops == [CGPoint(x: 40, y: 80)] && f.payloads == [payload])
        #expect(PaneDragSession.shared.item == nil && f.exits == 1)
    }

    @Test("a fast final jump drops correctly without any intermediate dragged event")
    func finalJump() throws {
        let f = Fixture(); defer { f.close() }
        _ = try #require(f.source.beginPayload())
        #expect(f.source.endDrag(at: CGPoint(x: 350, y: 180)))
        #expect(f.drops == [CGPoint(x: 310, y: 120)])
        #expect(f.updates == f.drops)
        #expect(PaneDragSession.shared.item == nil)
    }

    @Test("a click, an outside release and an explicit cancel do not drop anything")
    func noOpAndCancellation() throws {
        let f = Fixture(); defer { f.close() }
        _ = try #require(f.source.beginPayload())
        #expect(!f.source.endDrag(at: CGPoint(x: 15, y: 355)))
        _ = try #require(f.source.beginPayload())
        #expect(f.source.updateDrag(at: CGPoint(x: 80, y: 220)))
        #expect(!f.source.endDrag(at: CGPoint(x: 700, y: 500)))
        _ = try #require(f.source.beginPayload())
        #expect(f.source.updateDrag(at: CGPoint(x: 80, y: 220)))
        f.source.endPayload()
        #expect(!f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        #expect(f.drops.isEmpty && PaneDragSession.shared.item == nil)
        #expect(f.exits == 2)
    }

    @Test("self or foreign-space policy and stale source tokens cannot mutate a target")
    func invalidAndStaleSources() throws {
        let f = Fixture(); defer { f.close() }
        f.target.configuration?.accepts = { $0.itemID != "si_source" && $0.spaceID == "sp_local" }
        _ = try #require(f.source.beginPayload())
        #expect(!f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        f.source.spaceID = "sp_foreign"
        f.target.configuration?.accepts = { $0.spaceID == "sp_local" }
        _ = try #require(f.source.beginPayload())
        #expect(!f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        f.source.spaceID = "sp_local"
        _ = try #require(f.source.beginPayload())
        let second = PaneDragHandle.Source(frame: CGRect(x: 10, y: 310, width: 24, height: 24))
        second.spaceID = "sp_local"; second.itemID = "si_second"
        f.parent.addSubview(second)
        let newer = try #require(second.beginPayload())
        defer { second.endPayload() }
        #expect(!f.source.updateDrag(at: CGPoint(x: 80, y: 220)))
        #expect(!f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        #expect(PaneDragSession.shared.item == newer && f.drops.isEmpty)
        #expect(second.endDrag(at: CGPoint(x: 80, y: 220)))
        #expect(f.payloads == [newer])
    }

    @Test("the captured window fences updates, Escape and source removal")
    func windowAndRemovalBoundary() throws {
        let f = Fixture(); defer { f.close() }
        let other = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.borderless], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let payload = try #require(f.source.beginPayload())
        #expect(!PaneDragSession.shared.update(at: CGPoint(x: 80, y: 220), in: other, token: payload.token))
        #expect(!PaneDragSession.shared.cancelForEscape(in: other))
        #expect(PaneDragSession.shared.item == payload)
        #expect(PaneDragSession.shared.cancelForEscape(in: f.window))
        #expect(!f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        _ = try #require(f.source.beginPayload())
        f.source.removeFromSuperview()
        #expect(PaneDragSession.shared.item == nil)
        #expect(!f.source.endDrag(at: CGPoint(x: 80, y: 220)) && f.drops.isEmpty)
    }

    @Test("the transparent anchor never intercepts ordinary page input or registers OS drop types")
    func inputPassThrough() throws {
        let f = Fixture(); defer { f.close() }
        let point = CGPoint(x: 80, y: 100)
        #expect(f.target.hitTest(point) == nil)
        #expect(f.target.registeredDraggedTypes.isEmpty)
        _ = try #require(f.source.beginPayload())
        #expect(f.target.hitTest(point) == nil)
        #expect(f.source.updateDrag(at: CGPoint(x: 80, y: 220)))
        #expect(f.target.hitTest(point) == nil)
        f.source.endPayload()
        #expect(f.target.hitTest(point) == nil)
    }

    @Test("the actual pane canvas keeps native anchors mounted while idle")
    func idleCanvasAlreadyHasAnchors() async throws {
        PaneDragSession.shared.finish()
        let profile = EngineProfileID.mint()
        let items = (0..<2).map { _ in SidebarItem(content: .tab(TabContent(url: nil))) }
        let panes = items.map { ContentPane(itemID: $0.id) }
        let space = Space(title: "Drag test", profileID: profile, unpinned: items, content: panes)
        let windowModel = Window(spaces: [space])
        let controller = BrowserController(engine: FakeEngine(),
            workspace: Workspace(profiles: [Profile(id: profile, name: "Default")], windows: [windowModel]),
            windowID: windowModel.id)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosted = NSHostingView(rootView: PaneWorkspaceView(controller: controller) { _ in Color.clear })
        hosted.frame = CGRect(x: 0, y: 0, width: 640, height: 400)
        window.contentView = hosted
        func destinations(in view: NSView) -> [PaneDropTarget.Destination] {
            (view as? PaneDropTarget.Destination).map { [$0] } ?? view.subviews.flatMap { destinations(in: $0) }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while destinations(in: hosted).count < 2 && ContinuousClock.now < deadline {
            hosted.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let targets = destinations(in: hosted)
        #expect(targets.count == 2)
        #expect(PaneDragSession.shared.item == nil)
        #expect(targets.allSatisfy { $0.hitTest(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) == nil })
        #expect(targets.allSatisfy { $0.registeredDraggedTypes.isEmpty })
    }

    @Test("pane cursor ownership restores cursor rects after drop, Escape, removal and foreground loss")
    func paneCursorCleanup() throws {
        let f = Fixture(); defer { f.close() }
        f.window.enableCursorRects()
        _ = try #require(f.source.beginPayload())
        #expect(!f.window.areCursorRectsEnabled)
        #expect(f.source.endDrag(at: CGPoint(x: 80, y: 220)))
        #expect(f.window.areCursorRectsEnabled)
        _ = try #require(f.source.beginPayload())
        #expect(PaneDragSession.shared.cancelForEscape(in: f.window))
        #expect(f.window.areCursorRectsEnabled && PaneDragSession.shared.item == nil)
        // Escape has ended the old grip immediately; a subsequent gesture can start normally.
        _ = try #require(f.source.beginPayload())
        f.source.removeFromSuperview()
        #expect(f.window.areCursorRectsEnabled && PaneDragSession.shared.item == nil)
        f.parent.addSubview(f.source)
        _ = try #require(f.source.beginPayload())
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: f.window)
        #expect(f.window.areCursorRectsEnabled && PaneDragSession.shared.item == nil)
        _ = try #require(f.source.beginPayload())
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(f.window.areCursorRectsEnabled && PaneDragSession.shared.item == nil)
        #expect(f.drops.count == 1)
    }

    @Test("an old grip cannot release a newer cursor owner or enable cursor rects it did not disable")
    func cursorOwnershipIsBalanced() throws {
        let f = Fixture(); defer { f.close() }
        f.window.enableCursorRects()
        _ = try #require(f.source.beginPayload())
        let second = PaneDragHandle.Source(frame: CGRect(x: 10, y: 310, width: 24, height: 24))
        second.spaceID = "sp_local"; second.itemID = "si_second"
        f.parent.addSubview(second)
        let newer = try #require(second.beginPayload())
        f.source.endPayload()
        #expect(!f.window.areCursorRectsEnabled && PaneDragSession.shared.item == newer)
        second.endPayload()
        #expect(f.window.areCursorRectsEnabled)
        f.window.disableCursorRects()
        _ = try #require(f.source.beginPayload())
        f.source.endPayload()
        #expect(!f.window.areCursorRectsEnabled)
        f.window.enableCursorRects()
    }

    @Test("a native divider keeps its starting coordinates while moving and commits one resize")
    func nativeResizeTranslationAndCleanup() {
        let f = Fixture(); defer { f.close() }
        let resize = PaneResizeHandle.Source(frame: CGRect(x: 100, y: 0, width: 6, height: 300))
        f.parent.addSubview(resize)
        f.window.enableCursorRects()
        var changes: [Double] = [], ends: [Double] = []
        resize.onChanged = { changes.append($0) }; resize.onEnded = { ends.append($0) }
        resize.beginResize(at: CGPoint(x: 100, y: 200))
        #expect(resize.isResizing && !f.window.areCursorRectsEnabled)
        resize.setFrameOrigin(CGPoint(x: 140, y: 0))
        resize.updateResize(at: CGPoint(x: 180, y: 240))
        resize.endResize(at: CGPoint(x: 200, y: 240))
        #expect(changes == [0, 80] && ends == [100])
        #expect(!resize.isResizing && f.window.areCursorRectsEnabled)
        resize.arrangement = .column
        changes = []; ends = []
        resize.beginResize(at: CGPoint(x: 100, y: 200))
        // Native window y decreases when the pointer moves down, increasing the top pane.
        resize.updateResize(at: CGPoint(x: 500, y: 150))
        resize.endResize(at: CGPoint(x: 800, y: 120))
        #expect(changes == [0, 50] && ends == [80])
        #expect(!resize.isResizing && f.window.areCursorRectsEnabled)
    }

    @Test("native divider cancellation clears its grabbed state and never commits transient geometry")
    func nativeResizeCancellation() {
        let f = Fixture(); defer { f.close() }
        let resize = PaneResizeHandle.Source(frame: CGRect(x: 100, y: 0, width: 6, height: 300))
        f.parent.addSubview(resize)
        f.window.enableCursorRects()
        var ends = 0, cancellations = 0
        resize.onEnded = { _ in ends += 1 }; resize.onCancelled = { cancellations += 1 }
        resize.beginResize(at: CGPoint(x: 100, y: 200))
        resize.updateResize(at: CGPoint(x: 150, y: 200))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: f.window)
        #expect(!resize.isResizing && f.window.areCursorRectsEnabled)
        resize.endResize(at: CGPoint(x: 150, y: 200))
        resize.beginResize(at: CGPoint(x: 100, y: 200))
        resize.removeFromSuperview()
        #expect(!resize.isResizing && f.window.areCursorRectsEnabled)
        #expect(ends == 0 && cancellations == 2)
    }

    private func configureHeader(_ f: Fixture) {
        f.source.frame = CGRect(x: 10, y: 350, width: 400, height: 28)
        f.source.minimumDragDistance = 4
        f.source.excludedControls = [CGRect(x: 320, y: 2, width: 24, height: 24),
                                     CGRect(x: 360, y: 2, width: 24, height: 24)]
    }

    @Test("native header background and title drag while excluded controls receive their own hit")
    func headerHitTestingExcludesControls() {
        let f = Fixture(); defer { f.close() }
        configureHeader(f)
        let menu = NSButton(frame: CGRect(x: 330, y: 352, width: 24, height: 24))
        f.parent.addSubview(menu, positioned: .below, relativeTo: f.source)
        for point in [CGPoint(x: 15, y: 360), CGPoint(x: 80, y: 360), CGPoint(x: 200, y: 360)] {
            #expect(f.parent.hitTest(point) === f.source)
        }
        let menuPoint = CGPoint(x: 340, y: 360)
        #expect(f.source.hitTest(menuPoint) == nil)
        #expect(f.parent.hitTest(menuPoint) === menu)
        f.source.beginInteraction(at: menuPoint)
        #expect(!f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        #expect(PaneDragSession.shared.item == nil && f.drops.isEmpty)
        let region = PaneHeaderHitRegion(bounds: f.source.bounds, excludedControls: f.source.excludedControls, ready: true)
        #expect(!region.cursorRects.contains { $0.contains(CGPoint(x: 330, y: 14)) })
    }

    @Test("header clicks and small jitter do not capture a drag or cursor; movement past threshold does")
    func headerMovementThreshold() {
        let f = Fixture(); defer { f.close() }
        configureHeader(f)
        f.window.enableCursorRects()
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        #expect(!f.source.updateInteraction(at: CGPoint(x: 82, y: 359)))
        #expect(!f.source.endInteraction(at: CGPoint(x: 82, y: 359)))
        #expect(PaneDragSession.shared.item == nil && f.window.areCursorRectsEnabled)
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        _ = f.source.updateInteraction(at: CGPoint(x: 85, y: 360))
        #expect(PaneDragSession.shared.item != nil && !f.window.areCursorRectsEnabled)
        #expect(f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        #expect(f.drops == [CGPoint(x: 40, y: 80)] && f.window.areCursorRectsEnabled)
    }

    @Test("fast header final jumps work and missing control geometry leaves ordinary input untouched")
    func headerFinalJumpAndMissingGeometry() {
        let f = Fixture(); defer { f.close() }
        configureHeader(f)
        f.source.dragInputReady = false
        #expect(f.source.hitTest(CGPoint(x: 80, y: 360)) == nil)
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        #expect(!f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        #expect(PaneDragSession.shared.item == nil)
        f.source.dragInputReady = true
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        #expect(f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        #expect(f.drops.count == 1)
    }

    @Test("pending and active header gestures clear on cancellation before any later release")
    func headerCancellationAndStaleRelease() {
        let f = Fixture(); defer { f.close() }
        configureHeader(f)
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: f.window)
        #expect(!f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        _ = f.source.updateInteraction(at: CGPoint(x: 85, y: 360))
        #expect(PaneDragSession.shared.cancelForEscape(in: f.window))
        #expect(!f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        f.source.removeFromSuperview()
        #expect(!f.source.endInteraction(at: CGPoint(x: 80, y: 220)))
        #expect(PaneDragSession.shared.item == nil && f.drops.isEmpty && f.window.areCursorRectsEnabled)
    }

    @Test("the compact pane's actual menu excludes only its control, leaving blank header draggable")
    func compactHeaderMenuDoesNotExpand() async throws { try await checkActualHeaderMenu(windowWidth: 900, controlCount: 2) }

    @Test("the wide pane's actual menu excludes only its control, leaving blank header draggable")
    func wideHeaderMenuDoesNotExpand() async throws { try await checkActualHeaderMenu(windowWidth: 1280, controlCount: 2) }

    @Test("header double-click toggles only without meaningful movement and outside controls")
    func headerDoubleClickAndDragAreDistinct() {
        let f = Fixture(); defer { f.close() }
        configureHeader(f)
        var toggles = 0
        f.source.onDoubleClick = { toggles += 1 }
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        #expect(f.source.endInteraction(at: CGPoint(x: 81, y: 359), clickCount: 2))
        #expect(toggles == 1 && PaneDragSession.shared.item == nil && f.window.areCursorRectsEnabled)
        f.source.beginInteraction(at: CGPoint(x: 340, y: 360))
        #expect(!f.source.endInteraction(at: CGPoint(x: 340, y: 360), clickCount: 2))
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        _ = f.source.updateInteraction(at: CGPoint(x: 85, y: 360))
        #expect(f.source.endInteraction(at: CGPoint(x: 80, y: 220), clickCount: 2))
        #expect(toggles == 1 && f.drops.count == 1)
        f.source.beginInteraction(at: CGPoint(x: 80, y: 360))
        f.source.endPayload()
        #expect(!f.source.endInteraction(at: CGPoint(x: 80, y: 360), clickCount: 2) && toggles == 1)
    }

    private func checkActualHeaderMenu(windowWidth: Double, controlCount: Int) async throws {
        let profile = EngineProfileID.mint()
        var workspace = Workspace.bootstrap(defaultProfileID: profile)
        let spaceID = try #require(workspace.windows.first?.activeSpaceID)
        _ = workspace.openTab(url: nil, in: spaceID)
        let controller = BrowserController(engine: FakeEngine(), workspace: workspace, windowID: workspace.windows[0].id)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: windowWidth, height: 650),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let hosted = NSHostingView(rootView: BrowserRootView(controller: controller))
        hosted.frame = CGRect(x: 0, y: 0, width: windowWidth, height: 650)
        window.contentView = hosted
        func headers(in view: NSView) -> [PaneDragHandle.Source] {
            if let source = view as? PaneDragHandle.Source, source.identifier?.rawValue == "pane-header-drag" { return [source] }
            return view.subviews.flatMap { headers(in: $0) }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < deadline {
            hosted.layoutSubtreeIfNeeded()
            let current = headers(in: hosted)
            if current.count == 2 && current.allSatisfy({ $0.dragInputReady && $0.excludedControls.count == controlCount }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let actual = headers(in: hosted)
        #expect(actual.count == 2)
        for header in actual {
            #expect(header.dragInputReady && header.excludedControls.count == controlCount)
            let controls = header.excludedControls.sorted { $0.minX < $1.minX }
            guard controls.count >= 2 else { continue }
            // These are the live anchors resolved from BrowserRootView's actual Menu and close
            // control. The previous flexible Menu claimed hundreds of points of blank space.
            let menu = controls[controls.count - 2], close = controls[controls.count - 1]
            #expect(menu.width <= 28 && menu.width >= 20)
            #expect(close.minX - menu.maxX >= 0 && close.minX - menu.maxX <= 12)
            let firstControl = try #require(controls.first)
            let blank = CGPoint(x: firstControl.minX / 2, y: header.bounds.midY)
            #expect(header.hitTest(header.convert(blank, to: header.superview)) === header)
            let menuCenter = CGPoint(x: menu.midX, y: menu.midY)
            #expect(header.hitTest(header.convert(menuCenter, to: header.superview)) == nil)
        }
    }
}
