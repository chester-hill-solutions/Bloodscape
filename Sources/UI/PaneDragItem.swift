import AppKit
import BaseKit
import Foundation
import SwiftUI

/// One bounded pointer gesture owns cursor feedback in one window. Native cursor rects resume
/// exactly once, including cancellation and foreground changes; no cursor-stack pushes survive it.
@MainActor
final class PaneGestureCursor {
    private static weak var owner: PaneGestureCursor?
    private weak var window: NSWindow?
    private var restoresCursorRects = false
    private var observers: [NSObjectProtocol] = []
    private var escapeMonitor: Any?
    private var active = false
    private let onCancel: @MainActor () -> Void

    init(window: NSWindow, cursor: NSCursor, onCancel: @escaping @MainActor () -> Void) {
        self.window = window; self.onCancel = onCancel
        Self.owner?.cancel()
        restoresCursorRects = window.areCursorRectsEnabled
        if restoresCursorRects { window.disableCursorRects() }
        active = true; Self.owner = self
        set(cursor)
        let events: [(Notification.Name, Any?)] = [(NSWindow.didResignKeyNotification, window),
                                                 (NSWindow.willCloseNotification, window),
                                                 (NSApplication.didResignActiveNotification, nil)]
        for (name, object) in events {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            })
        }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, self?.cancelForEscape(in: event.window) == true else { return event }
            return nil
        }
    }

    func set(_ cursor: NSCursor) {
        guard active, Self.owner === self, let window, window.isKeyWindow, NSApp?.isActive == true else { return }
        cursor.set()
    }

    @discardableResult
    func cancelForEscape(in eventWindow: NSWindow?) -> Bool {
        guard active, let window, eventWindow === window || (eventWindow == nil && window.isKeyWindow) else { return false }
        cancel()
        return true
    }

    private func cancel() {
        guard active else { return }
        onCancel()
        finish()
    }

    func finish() {
        guard active else { return }
        active = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        guard Self.owner === self else { return }
        Self.owner = nil
        if let window {
            if restoresCursorRects { window.enableCursorRects() }
            if window.isKeyWindow, NSApp?.isActive == true {
                NSCursor.arrow.set()
                window.resetCursorRects()
            }
        }
    }
}

/// Only in-process identities travel with a pane gesture; no page text or pasteboard data is exported.
public struct PaneDragItem: Sendable, Equatable {
    public let spaceID: String
    public let itemID: String
    public let token: UUID

    public init(spaceID: String, itemID: String) {
        self.spaceID = spaceID; self.itemID = itemID; token = UUID()
    }
}

/// AppKit sends drag/up events back to the original grip. Route that bounded gesture through
/// native anchor geometry in the same window, without involving a website's OS drop handlers.
@MainActor @Observable
public final class PaneDragSession {
    public static let shared = PaneDragSession()
    public private(set) var item: PaneDragItem?

    private final class WeakTarget {
        weak var view: PaneDropTarget.Destination?
        init(_ view: PaneDropTarget.Destination) { self.view = view }
    }

    @ObservationIgnored private var targets: [ObjectIdentifier: WeakTarget] = [:]
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private weak var hovered: PaneDropTarget.Destination?
    @ObservationIgnored private var cursor: PaneGestureCursor?
    @ObservationIgnored private var onFinish: (@MainActor () -> Void)?

    private init() {}

    func register(_ target: PaneDropTarget.Destination) {
        targets = targets.filter { $0.value.view != nil }
        targets[ObjectIdentifier(target)] = WeakTarget(target)
    }

    func begin(spaceID: String, itemID: String, in window: NSWindow,
               onFinish: @escaping @MainActor () -> Void = {}) -> PaneDragItem {
        finish()
        let payload = PaneDragItem(spaceID: spaceID, itemID: itemID)
        item = payload; self.window = window
        self.onFinish = onFinish
        cursor = PaneGestureCursor(window: window, cursor: .closedHand) { [weak self] in self?.finish() }
        return payload
    }

    @discardableResult
    func update(at point: CGPoint, in window: NSWindow, token: UUID) -> Bool {
        guard let payload = item, payload.token == token, self.window === window else { return false }
        targets = targets.filter { $0.value.view != nil }
        let candidates = targets.values.compactMap(\.view).filter { target in
            guard target.window === window, !target.isHiddenOrHasHiddenAncestor,
                  target.configuration?.accepts(payload) == true else { return false }
            let local = target.convert(point, from: nil)
            return target.bounds.contains(local) && target.visibleRect.contains(local)
        }
        let target = candidates.min { $0.visibleRect.width * $0.visibleRect.height < $1.visibleRect.width * $1.visibleRect.height }
        if hovered !== target { hovered?.configuration?.onExit(); hovered = target }
        guard let target else { cursor?.set(.operationNotAllowed); return false }
        // Over a valid target the gesture is not "carrying something", it is "this will split".
        cursor?.set(PaneCursors.split)
        target.configuration?.onUpdate(target.convert(point, from: nil), target.bounds.size)
        return true
    }

    @discardableResult
    func drop(at point: CGPoint, in window: NSWindow, token: UUID) -> Bool {
        guard item?.token == token else { return false }
        defer { finish(token: token) }
        guard update(at: point, in: window, token: token), let payload = item, let target = hovered,
              let configuration = target.configuration, configuration.accepts(payload) else { return false }
        let accepted = configuration.onDrop(payload, target.convert(point, from: nil), target.bounds.size)
        return accepted
    }

    @discardableResult
    func cancelForEscape(in eventWindow: NSWindow?) -> Bool {
        cursor?.cancelForEscape(in: eventWindow) ?? false
    }

    public func finish() {
        hovered?.configuration?.onExit(); hovered = nil
        cursor?.finish(); cursor = nil
        item = nil; window = nil
        let completed = onFinish; onFinish = nil
        completed?()
    }

    func finish(token: UUID) { if item?.token == token { finish() } }
}

/// Header controls are excluded from both hit testing and cursor rectangles, using the same
/// resolved geometry. Unresolved layout never intercepts an underlying control.
struct PaneHeaderHitRegion {
    let bounds: CGRect
    let excludedControls: [CGRect]
    let ready: Bool

    func contains(_ point: CGPoint) -> Bool {
        ready && bounds.contains(point) && !excludedControls.contains { $0.insetBy(dx: -1, dy: -1).contains(point) }
    }

    var cursorRects: [CGRect] {
        guard ready else { return [] }
        return excludedControls.reduce([bounds]) { fragments, control in
            fragments.flatMap { rect -> [CGRect] in
                let cut = rect.intersection(control.insetBy(dx: -1, dy: -1))
                guard !cut.isNull, !cut.isEmpty else { return [rect] }
                return [CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY),
                        CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY),
                        CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height),
                        CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height)]
                    .filter { $0.width > 0 && $0.height > 0 }
            }
        }
    }
}

/// Covers only the non-control portion of a pane identity strip. Cursor and gesture ownership
/// still belong to the existing app-owned pane route, with a small threshold before capture.
public struct PaneHeaderDragArea: NSViewRepresentable {
    public let spaceID: String
    public let itemID: String
    public let excludedControls: [CGRect]
    public let expectedControlCount: Int
    public let enabled: Bool
    public let onDoubleClick: (@MainActor () -> Void)?

    public init(spaceID: String, itemID: String, excludedControls: [CGRect], expectedControlCount: Int, enabled: Bool,
                onDoubleClick: (@MainActor () -> Void)? = nil) {
        self.spaceID = spaceID; self.itemID = itemID; self.excludedControls = excludedControls
        self.expectedControlCount = expectedControlCount; self.enabled = enabled
        self.onDoubleClick = onDoubleClick
    }

    public func makeNSView(context: Context) -> PaneDragHandle.Source {
        let view = PaneDragHandle.Source(frame: .zero)
        view.setAccessibilityElement(false)
        view.identifier = NSUserInterfaceItemIdentifier("pane-header-drag")
        configure(view)
        return view
    }
    public func updateNSView(_ nsView: PaneDragHandle.Source, context: Context) { configure(nsView) }
    public static func dismantleNSView(_ nsView: PaneDragHandle.Source, coordinator: ()) { nsView.endPayload() }
    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: PaneDragHandle.Source, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 28)
    }
    private func configure(_ view: PaneDragHandle.Source) {
        let ready = enabled && expectedControlCount > 0 && excludedControls.count == expectedControlCount
            && excludedControls.allSatisfy {
                $0.origin.x.isFinite && $0.origin.y.isFinite && $0.width.isFinite && $0.height.isFinite
                    && $0.width > 0 && $0.height > 0 && !$0.isNull
            }
        if !ready { view.endPayload() }
        view.spaceID = spaceID; view.itemID = itemID
        view.excludedControls = excludedControls; view.dragInputReady = ready
        view.minimumDragDistance = 4
        view.onDoubleClick = onDoubleClick
        view.toolTip = "Drag to move this pane; double-click to focus or restore its layout"
        view.window?.invalidateCursorRects(for: view)
    }
}

/// A dedicated drag-only grip. Keeping the original native view as mouse recipient makes even a
/// fast press/drag/release deterministic while preserving the page's existing keyboard focus.
public struct PaneDragHandle: NSViewRepresentable {
    public let spaceID: String
    public let itemID: String
    public let title: String
    public let enabled: Bool
    public let onDoubleClick: (@MainActor () -> Void)?

    public init(spaceID: String, itemID: String, title: String, enabled: Bool = true,
                onDoubleClick: (@MainActor () -> Void)? = nil) {
        self.spaceID = spaceID; self.itemID = itemID; self.title = title
        self.enabled = enabled; self.onDoubleClick = onDoubleClick
    }

    public func makeNSView(context: Context) -> Source {
        let view = Source(frame: .zero)
        view.image = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil)
        view.contentTintColor = .secondaryLabelColor
        view.imageScaling = .scaleNone
        configure(view)
        return view
    }

    public func updateNSView(_ nsView: Source, context: Context) { configure(nsView) }
    public static func dismantleNSView(_ nsView: Source, coordinator: ()) { nsView.endPayload() }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: Source, context: Context) -> CGSize? {
        CGSize(width: max(24, proposal.width ?? 24), height: max(24, proposal.height ?? 24))
    }

    private func configure(_ view: Source) {
        view.spaceID = spaceID; view.itemID = itemID
        view.dragInputReady = enabled
        view.onDoubleClick = onDoubleClick
        view.minimumDragDistance = onDoubleClick == nil ? 0 : 4
        if !enabled { view.endPayload() }
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel("Move \(title) pane")
        view.setAccessibilityHelp("Drag to an edge to split or to the center to swap. Pane actions also offer keyboard movement.")
        view.toolTip = "Drag to move this pane; drop at an edge to split, or in the center to swap"
    }

    @MainActor public final class Source: NSImageView {
        var spaceID = ""
        var itemID = ""
        private var token: UUID?
        private var pressedPoint: CGPoint?
        private var pendingObservers: [NSObjectProtocol] = []
        var excludedControls: [CGRect] = []
        var dragInputReady = true
        var minimumDragDistance: Double = 0
        var onDoubleClick: (@MainActor () -> Void)?

        public override var isFlipped: Bool { true }
        public override var acceptsFirstResponder: Bool { false }
        private var hitRegion: PaneHeaderHitRegion { .init(bounds: bounds, excludedControls: excludedControls, ready: dragInputReady) }
        public override func hitTest(_ point: NSPoint) -> NSView? {
            guard hitRegion.contains(convert(point, from: superview)) else { return nil }
            return super.hitTest(point)
        }
        public override func resetCursorRects() {
            for rect in hitRegion.cursorRects { addCursorRect(rect, cursor: .openHand) }
        }
        public override func mouseDown(with event: NSEvent) { beginInteraction(at: event.locationInWindow) }
        public override func mouseDragged(with event: NSEvent) { _ = updateInteraction(at: event.locationInWindow) }
        public override func mouseUp(with event: NSEvent) { _ = endInteraction(at: event.locationInWindow, clickCount: event.clickCount) }

        func beginInteraction(at point: CGPoint) {
            guard hitRegion.contains(convert(point, from: nil)) else { return }
            pressedPoint = point
            if minimumDragDistance <= 0 { _ = beginPayload() }
            else if let window {
                clearPendingObservers()
                let events: [(Notification.Name, Any?)] = [(NSWindow.didResignKeyNotification, window),
                                                         (NSApplication.didResignActiveNotification, nil)]
                for (name, object) in events {
                    pendingObservers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.endPayload() }
                    })
                }
            }
        }
        private func startIfThresholdReached(at point: CGPoint) -> Bool {
            guard let pressedPoint else { return false }
            if token == nil {
                guard hypot(point.x - pressedPoint.x, point.y - pressedPoint.y) >= minimumDragDistance,
                      beginPayload() != nil else { return false }
            }
            return true
        }
        @discardableResult
        func updateInteraction(at point: CGPoint) -> Bool {
            guard startIfThresholdReached(at: point) else { return false }
            return updateDrag(at: point)
        }
        @discardableResult
        func endInteraction(at point: CGPoint, clickCount: Int = 1) -> Bool {
            if clickCount == 2, token == nil, let pressedPoint, minimumDragDistance > 0,
               hypot(point.x - pressedPoint.x, point.y - pressedPoint.y) < minimumDragDistance,
               hitRegion.contains(convert(point, from: nil)), let onDoubleClick {
                endPayload()
                onDoubleClick()
                return true
            }
            defer { endPayload() }
            guard startIfThresholdReached(at: point) else { return false }
            return endDrag(at: point)
        }
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { endPayload() }
        }

        func beginPayload() -> PaneDragItem? {
            guard token == nil, !spaceID.isEmpty, !itemID.isEmpty, let window else { return nil }
            clearPendingObservers()
            let payload = PaneDragSession.shared.begin(spaceID: spaceID, itemID: itemID, in: window) { [weak self] in
                self?.clearInteraction()
            }
            token = payload.token
            contentTintColor = .controlAccentColor
            return payload
        }

        @discardableResult
        func updateDrag(at point: CGPoint) -> Bool {
            guard let token, let window else { return false }
            return PaneDragSession.shared.update(at: point, in: window, token: token)
        }

        @discardableResult
        func endDrag(at point: CGPoint) -> Bool {
            defer { endPayload() }
            guard let token, let window else { return false }
            return PaneDragSession.shared.drop(at: point, in: window, token: token)
        }

        func endPayload() {
            if let token { PaneDragSession.shared.finish(token: token) }
            clearInteraction()
        }
        private func clearPendingObservers() {
            for observer in pendingObservers { NotificationCenter.default.removeObserver(observer) }
            pendingObservers.removeAll()
        }
        private func clearInteraction() {
            token = nil; pressedPoint = nil
            contentTintColor = .secondaryLabelColor
            clearPendingObservers()
        }
    }
}

/// A persistent, transparent geometry anchor. It never intercepts page/button hit testing.
public struct PaneDropTarget: NSViewRepresentable {
    public var accepts: @MainActor (PaneDragItem) -> Bool
    public var onUpdate: @MainActor (CGPoint, CGSize) -> Void
    public var onExit: @MainActor () -> Void
    public var onDrop: @MainActor (PaneDragItem, CGPoint, CGSize) -> Bool

    public init(accepts: @escaping @MainActor (PaneDragItem) -> Bool,
                onUpdate: @escaping @MainActor (CGPoint, CGSize) -> Void,
                onExit: @escaping @MainActor () -> Void,
                onDrop: @escaping @MainActor (PaneDragItem, CGPoint, CGSize) -> Bool) {
        self.accepts = accepts; self.onUpdate = onUpdate; self.onExit = onExit; self.onDrop = onDrop
    }

    public func makeNSView(context: Context) -> Destination {
        let view = Destination(frame: .zero)
        view.configuration = self
        return view
    }

    public func updateNSView(_ nsView: Destination, context: Context) { nsView.configuration = self }

    @MainActor public final class Destination: NSView {
        var configuration: PaneDropTarget?
        public override var isFlipped: Bool { true }
        public override var acceptsFirstResponder: Bool { false }

        public override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            PaneDragSession.shared.register(self)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A native divider owns both its resize cursor and pointer capture. Window coordinates remain
/// stable while the divider itself moves, so a gesture cannot halve its own translation.
public struct PaneResizeHandle: NSViewRepresentable {
    public var arrangement: PaneArrangement
    public var onChanged: @MainActor (Double) -> Void
    public var onEnded: @MainActor (Double) -> Void
    public var onCancelled: @MainActor () -> Void

    public init(arrangement: PaneArrangement, onChanged: @escaping @MainActor (Double) -> Void,
                onEnded: @escaping @MainActor (Double) -> Void,
                onCancelled: @escaping @MainActor () -> Void) {
        self.arrangement = arrangement; self.onChanged = onChanged
        self.onEnded = onEnded; self.onCancelled = onCancelled
    }

    public func makeNSView(context: Context) -> Source {
        let view = Source(frame: .zero)
        configure(view)
        return view
    }

    public func updateNSView(_ nsView: Source, context: Context) { configure(nsView) }
    public static func dismantleNSView(_ nsView: Source, coordinator: ()) { nsView.cancelResize() }

    private func configure(_ view: Source) {
        if view.arrangement != arrangement { view.cancelResize() }
        view.arrangement = arrangement
        view.onChanged = onChanged; view.onEnded = onEnded; view.onCancelled = onCancelled
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.splitter)
        view.setAccessibilityLabel("Resize \(arrangement == .row ? "side by side" : "stacked") split")
        view.setAccessibilityHelp("Drag to resize this split. Escape cancels the resize.")
        view.window?.invalidateCursorRects(for: view)
    }

    @MainActor public final class Source: NSView {
        var arrangement: PaneArrangement = .row
        var onChanged: @MainActor (Double) -> Void = { _ in }
        var onEnded: @MainActor (Double) -> Void = { _ in }
        var onCancelled: @MainActor () -> Void = {}
        private var start: CGPoint?
        private var cursor: PaneGestureCursor?
        private var tracking: NSTrackingArea?
        private var isHovered = false { didSet { needsDisplay = true } }
        private(set) var isResizing = false { didSet { needsDisplay = true } }

        public override var acceptsFirstResponder: Bool { false }
        public override func resetCursorRects() {
            addCursorRect(bounds, cursor: arrangement == .row ? .resizeLeftRight : .resizeUpDown)
        }
        public override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(next); tracking = next
        }
        public override func mouseEntered(with event: NSEvent) { isHovered = true }
        public override func mouseExited(with event: NSEvent) { isHovered = false }
        public override func mouseDown(with event: NSEvent) { beginResize(at: event.locationInWindow) }
        public override func mouseDragged(with event: NSEvent) { updateResize(at: event.locationInWindow) }
        public override func mouseUp(with event: NSEvent) { endResize(at: event.locationInWindow) }
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { cancelResize(); isHovered = false }
        }
        public override func draw(_ dirtyRect: NSRect) {
            let thickness: CGFloat = isResizing || isHovered ? 3 : 1
            let line = arrangement == .row
                ? CGRect(x: (bounds.width - thickness) / 2, y: 0, width: thickness, height: bounds.height)
                : CGRect(x: 0, y: (bounds.height - thickness) / 2, width: bounds.width, height: thickness)
            (isResizing ? NSColor.controlAccentColor : (isHovered ? NSColor.controlAccentColor.withAlphaComponent(0.65) : NSColor.separatorColor)).setFill()
            NSBezierPath(rect: line).fill()
        }

        func beginResize(at point: CGPoint) {
            guard start == nil, let window else { return }
            start = point; isResizing = true
            cursor = PaneGestureCursor(window: window, cursor: arrangement == .row ? .resizeLeftRight : .resizeUpDown) { [weak self] in
                self?.cancelResize()
            }
            onChanged(0)
        }
        func updateResize(at point: CGPoint) {
            guard let start else { return }
            onChanged(arrangement == .row ? point.x - start.x : start.y - point.y)
        }
        func endResize(at point: CGPoint) {
            guard let start else { return }
            let translation = arrangement == .row ? point.x - start.x : start.y - point.y
            self.start = nil; isResizing = false
            cursor?.finish(); cursor = nil
            onEnded(translation)
        }
        func cancelResize() {
            guard start != nil else { return }
            start = nil; isResizing = false
            cursor?.finish(); cursor = nil
            onCancelled()
        }
    }
}
