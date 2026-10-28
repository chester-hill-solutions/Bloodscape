import AppKit
import BaseKit
import Foundation
import SwiftUI
import UI

/// Stable pane hosts in a flat canvas. The tree changes geometry, never native browser ancestry.
struct PaneWorkspaceView<PaneContent: View>: View {
    let controller: BrowserController
    @ViewBuilder let content: (ContentPane) -> PaneContent
    @State private var dividerDrag: DividerDrag?

    private struct DividerDrag {
        let split: PaneLayoutGeometry.Split
        var translation: Double
    }

    var body: some View {
        GeometryReader { proxy in
            if let original = controller.paneLayout {
                let layout = transientLayout(original)
                let geometry = PaneLayoutGeometry(layout: layout, available: proxy.size)
                let expanded = controller.expandedPaneID
                let canvasSize = expanded == nil ? geometry.size : proxy.size
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        // A single ForEach, unchanged when a branch rotates or a pane moves groups.
                        ForEach(controller.panes) { pane in
                            let visible = expanded == nil || expanded == pane.id
                            let frame = expanded == pane.id ? CGRect(origin: .zero, size: proxy.size)
                                : (geometry.frames[pane.id] ?? .zero)
                            content(pane)
                                .modifier(PaneWorkspaceDrop(controller: controller, pane: pane))
                                .frame(width: frame.width, height: frame.height)
                                .opacity(visible ? 1 : 0)
                                .allowsHitTesting(visible)
                                .disabled(!visible)
                                .accessibilityHidden(!visible)
                                .zIndex(expanded == pane.id ? 1 : 0)
                                .offset(x: frame.minX, y: frame.minY)
                        }
                        ForEach(expanded == nil ? geometry.splits : []) { split in
                            SplitDivider(arrangement: split.arrangement,
                                onChanged: { translation in
                                    if dividerDrag?.split.id != split.id {
                                        dividerDrag = DividerDrag(split: split, translation: translation)
                                    } else { dividerDrag?.translation = translation }
                                }, onEnded: { translation in
                                    let starting = dividerDrag?.split ?? split
                                    dividerDrag = nil
                                    guard let fraction = starting.changedFraction(after: translation) else { return }
                                    _ = controller.resizePaneSplit(id: starting.id, fraction: fraction)
                                }, onCancelled: { dividerDrag = nil })
                                .frame(width: split.frame.width, height: split.frame.height)
                                .offset(x: split.frame.minX, y: split.frame.minY)
                        }
                    }
                    .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
                }
                .onChange(of: original) { _, _ in dividerDrag = nil }
                .onChange(of: expanded) { _, _ in dividerDrag = nil }
            }
        }
    }

    private func transientLayout(_ original: PaneLayout) -> PaneLayout {
        guard let drag = dividerDrag else { return original }
        return original.resizing(splitID: drag.split.id, fraction: drag.split.fraction(after: drag.translation)) ?? original
    }

    private struct SplitDivider: View {
        let arrangement: PaneArrangement
        let onChanged: @MainActor (Double) -> Void
        let onEnded: @MainActor (Double) -> Void
        let onCancelled: @MainActor () -> Void

        var body: some View {
            PaneResizeHandle(arrangement: arrangement, onChanged: onChanged,
                             onEnded: onEnded, onCancelled: onCancelled)
                .help("Drag to resize this split; Escape cancels")
        }
    }

}

/// Edge selection is expressed in normalized pane coordinates, including in narrow/stacked panes.
enum PaneWorkspaceDropPosition {
    static func at(_ point: CGPoint, in size: CGSize) -> PaneDropPosition {
        guard size.width > 0, size.height > 0, point.x.isFinite, point.y.isFinite else { return .center }
        let x = min(max(point.x / size.width, 0), 1), y = min(max(point.y / size.height, 0), 1)
        let distances: [(PaneDropPosition, Double)] = [(.left, x), (.right, 1 - x), (.top, y), (.bottom, 1 - y)]
        guard let nearest = distances.min(by: { $0.1 < $1.1 }), nearest.1 < 0.25 else { return .center }
        return nearest.0
    }

    static func label(_ position: PaneDropPosition) -> String {
        switch position {
        case .left: "Place to the left"
        case .right: "Place to the right"
        case .top: "Place above"
        case .bottom: "Place below"
        case .center: "Swap positions"
        }
    }

    static func preview(_ position: PaneDropPosition, in size: CGSize) -> CGRect {
        switch position {
        case .left: CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
        case .right: CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
        case .top: CGRect(x: 0, y: 0, width: size.width, height: size.height / 2)
        case .bottom: CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
        case .center: CGRect(origin: .zero, size: size)
        }
    }
}

private struct PaneWorkspaceDrop: ViewModifier {
    let controller: BrowserController
    let pane: ContentPane
    @State private var position: PaneDropPosition?

    func body(content: Content) -> some View {
        content.overlay {
            // Keep native anchors mounted so even a fast gesture can resolve target geometry.
            // The anchors always pass ordinary page and button input through.
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    PaneDropTarget(accepts: { payload in
                        payload.spaceID == controller.activeSpace?.id.rawValue
                            && (controller.expandedPaneID == nil || controller.expandedPaneID == pane.id)
                            && controller.canPlacePaneItem(SidebarItemID(rawValue: payload.itemID), relativeTo: pane.id)
                    }, onUpdate: { point, size in position = PaneWorkspaceDropPosition.at(point, in: size) },
                    onExit: { position = nil }, onDrop: { payload, point, size in
                        guard payload.spaceID == controller.activeSpace?.id.rawValue else { return false }
                        return controller.placePaneItem(SidebarItemID(rawValue: payload.itemID), relativeTo: pane.id,
                            position: PaneWorkspaceDropPosition.at(point, in: size))
                    })
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    if PaneDragSession.shared.item != nil, let position {
                        let frame = PaneWorkspaceDropPosition.preview(position, in: proxy.size).insetBy(dx: 4, dy: 4)
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color.accentColor.opacity(0.16))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3))
                            .overlay {
                                Text(PaneWorkspaceDropPosition.label(position)).font(.callout.weight(.semibold))
                                    .padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .frame(width: max(0, frame.width), height: max(0, frame.height))
                            .offset(x: frame.minX, y: frame.minY)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .onChange(of: PaneDragSession.shared.item) { _, item in if item == nil { position = nil } }
    }
}
