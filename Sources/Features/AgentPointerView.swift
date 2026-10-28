import EngineBridge
import Foundation
import SwiftUI

/// Fixed app-authored wording describes a completed action, never a current control grant.
enum AgentPointerPresentation {
    static func label(for tool: String) -> String {
        switch tool {
        case "click": "Agent clicked"
        case "type_text", "fill": "Agent typed"
        case "agent_cursor", "point", "point_at": "Agent pointed"
        default: "Agent acted"
        }
    }
}

/// Places the annotation without moving the actual page point. Invalid/offscreen points stay hidden.
struct AgentPointerPlacement: Equatable {
    let anchor: CGPoint
    let labelFrame: CGRect
    let connectorEnd: CGPoint

    /// The intersection of the page and its clipped viewport, expressed in page coordinates.
    /// A horizontally scrolled fixed-width page therefore has a nonzero visible origin.
    static func visiblePageBounds(pageFrameInViewport page: CGRect, viewportSize: CGSize) -> CGRect? {
        guard page.origin.x.isFinite, page.origin.y.isFinite,
              page.width.isFinite, page.height.isFinite, page.width > 0, page.height > 0,
              viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > 0, viewportSize.height > 0 else { return nil }
        let visible = page.intersection(CGRect(origin: .zero, size: viewportSize))
        guard !visible.isNull, !visible.isEmpty else { return nil }
        return visible.offsetBy(dx: -page.minX, dy: -page.minY)
    }

    static func make(anchor: CGPoint, in bounds: CGRect,
                     labelSize: CGSize = CGSize(width: 106, height: 24)) -> Self? {
        guard anchor.x.isFinite, anchor.y.isFinite,
              bounds.minX.isFinite, bounds.minY.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              anchor.x >= bounds.minX, anchor.x <= bounds.maxX,
              anchor.y >= bounds.minY, anchor.y <= bounds.maxY,
              labelSize.width.isFinite, labelSize.height.isFinite,
              labelSize.width > 0, labelSize.height > 0 else { return nil }

        let inset = min(5, min(bounds.width, bounds.height) / 8)
        let width = min(labelSize.width, bounds.width - inset * 2)
        let height = min(labelSize.height, bounds.height - inset * 2)
        let gap: CGFloat = 12
        let preferredX = anchor.x + gap + width <= bounds.maxX - inset
            ? anchor.x + gap : anchor.x - gap - width
        let preferredY = anchor.y + gap + height <= bounds.maxY - inset
            ? anchor.y + gap : anchor.y - gap - height
        let frame = CGRect(
            x: min(max(preferredX, bounds.minX + inset), bounds.maxX - inset - width),
            y: min(max(preferredY, bounds.minY + inset), bounds.maxY - inset - height),
            width: width, height: height)
        let end = CGPoint(x: min(max(anchor.x, frame.minX), frame.maxX),
                          y: min(max(anchor.y, frame.minY), frame.maxY))
        return Self(anchor: anchor, labelFrame: frame, connectorEnd: end)
    }
}

/// A persistent target and a last-action tag, drawn by CrabScape above the page.
/// No animation is used, including when Reduce Motion is enabled. This is never an OS cursor.
struct AgentPointerView: View {
    let point: EnginePoint
    let tool: String
    var visibleBounds: CGRect? = nil

    private let violet = Color(red: 0.43, green: 0.19, blue: 0.76)
    private let ink = Color(red: 0.12, green: 0.09, blue: 0.19)

    var body: some View {
        GeometryReader { proxy in
            let bounds = visibleBounds ?? CGRect(origin: .zero, size: proxy.size)
            if let placement = AgentPointerPlacement.make(
                anchor: CGPoint(x: point.x, y: point.y), in: bounds) {
                ZStack(alignment: .topLeading) {
                    connector(placement)
                        .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    connector(placement)
                        .stroke(violet, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

                    Text(AgentPointerPresentation.label(for: tool))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 7)
                        .frame(width: placement.labelFrame.width, height: placement.labelFrame.height)
                        .background(ink, in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.9), lineWidth: 1))
                        .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                        .position(x: placement.labelFrame.midX, y: placement.labelFrame.midY)

                    RoundedRectangle(cornerRadius: 2)
                        .fill(violet)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 2))
                        .frame(width: 13, height: 13)
                        .rotationEffect(.degrees(45))
                        .overlay(Circle().fill(.white).frame(width: 3, height: 3))
                        .shadow(color: .black.opacity(0.5), radius: 1, y: 1)
                        .position(placement.anchor)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AgentPointerPresentation.label(for: tool) + ", last action")
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .transaction { $0.animation = nil }
    }

    private func connector(_ placement: AgentPointerPlacement) -> Path {
        Path { path in
            path.move(to: placement.anchor)
            path.addLine(to: placement.connectorEnd)
        }
    }
}
