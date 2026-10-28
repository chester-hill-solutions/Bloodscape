import Foundation

/// Resolves the split tree into a flat set of frames so moving a pane never reparents its host.
public struct PaneLayoutGeometry: Sendable {
    public struct Split: Identifiable, Equatable, Sendable {
        public let id: String
        public let arrangement: PaneArrangement
        public let frame: CGRect
        public let span: Double
        public let leadingLength: Double
        public let minimumLeading: Double
        public let minimumTrailing: Double

        public func fraction(after translation: Double) -> Double {
            guard span > 0, translation.isFinite else { return leadingLength / max(span, 1) }
            return min(max(leadingLength + translation, minimumLeading), span - minimumTrailing) / span
        }

        /// A minimum-clamped drag with no visible movement must not rewrite the stored ratio.
        public func changedFraction(after translation: Double) -> Double? {
            let fraction = fraction(after: translation)
            guard abs(fraction * span - leadingLength) > 0.5 else { return nil }
            return fraction
        }
    }

    public static let dividerThickness: Double = 6
    public let size: CGSize
    public private(set) var frames: [PaneID: CGRect] = [:]
    public private(set) var splits: [Split] = []

    public init(layout: PaneLayout, available: CGSize) {
        let minimum = Self.minimumSize(of: layout)
        size = CGSize(width: max(available.width.isFinite ? available.width : 0, minimum.width),
                      height: max(available.height.isFinite ? available.height : 0, minimum.height))
        resolve(layout, in: CGRect(origin: .zero, size: size))
    }

    public static func minimumSize(of layout: PaneLayout) -> CGSize {
        switch layout {
        case .pane:
            return CGSize(width: PaneSizing.minimumLength, height: PaneSizing.minimumLength)
        case .split(_, let arrangement, _, let first, let second):
            let a = minimumSize(of: first), b = minimumSize(of: second)
            if arrangement == .row {
                return CGSize(width: a.width + b.width + dividerThickness, height: max(a.height, b.height))
            }
            return CGSize(width: max(a.width, b.width), height: a.height + b.height + dividerThickness)
        }
    }

    private mutating func resolve(_ layout: PaneLayout, in frame: CGRect) {
        switch layout {
        case .pane(let id):
            frames[id] = frame
        case .split(let id, let arrangement, let fraction, let first, let second):
            let row = arrangement == .row
            let span = (row ? frame.width : frame.height) - Self.dividerThickness
            let firstMinimum = Self.minimumSize(of: first), secondMinimum = Self.minimumSize(of: second)
            let a = row ? firstMinimum.width : firstMinimum.height
            let b = row ? secondMinimum.width : secondMinimum.height
            let leading = min(max(span * fraction, a), span - b)
            let firstFrame = CGRect(x: frame.minX, y: frame.minY,
                                    width: row ? leading : frame.width,
                                    height: row ? frame.height : leading)
            let divider = CGRect(x: frame.minX + (row ? leading : 0),
                                 y: frame.minY + (row ? 0 : leading),
                                 width: row ? Self.dividerThickness : frame.width,
                                 height: row ? frame.height : Self.dividerThickness)
            let secondFrame = CGRect(x: row ? divider.maxX : frame.minX,
                                     y: row ? frame.minY : divider.maxY,
                                     width: row ? span - leading : frame.width,
                                     height: row ? frame.height : span - leading)
            splits.append(Split(id: id, arrangement: arrangement, frame: divider, span: span,
                                leadingLength: leading, minimumLeading: a, minimumTrailing: b))
            resolve(first, in: firstFrame)
            resolve(second, in: secondFrame)
        }
    }
}
