import Foundation

/// An edge creates a split; the centre exchanges the two existing pane positions.
public enum PaneDropPosition: String, CaseIterable, Sendable, Codable {
    case left, right, top, bottom, center

    public var arrangement: PaneArrangement? {
        switch self {
        case .left, .right: .row
        case .top, .bottom: .column
        case .center: nil
        }
    }

    public var isLeading: Bool { self == .left || self == .top }
}

/// Placement only. The leaves reference stable panes; pages and browser handles stay in Space.content.
public indirect enum PaneLayout: Sendable, Equatable, Codable {
    case pane(PaneID)
    case split(id: String, arrangement: PaneArrangement, fraction: Double, first: PaneLayout, second: PaneLayout)

    public static let maximumDepth = 64
    public static let maximumNodes = 4_095

    public var paneIDs: [PaneID] {
        switch self {
        case .pane(let id): [id]
        case .split(_, _, _, let first, let second): first.paneIDs + second.paneIDs
        }
    }

    public var arrangement: PaneArrangement? {
        guard case .split(_, let arrangement, _, _, _) = self else { return nil }
        return arrangement
    }

    /// A deterministic, balanced projection of the older flat layout. Stable IDs keep dividers stable.
    public static func flat(panes: [ContentPane], arrangement: PaneArrangement) -> PaneLayout? {
        guard !panes.isEmpty, Set(panes.map(\.id)).count == panes.count else { return nil }
        func build(_ panes: ArraySlice<ContentPane>) -> PaneLayout {
            if panes.count == 1 { return .pane(panes.first!.id) }
            let middle = panes.index(panes.startIndex, offsetBy: panes.count / 2)
            let leading = panes[..<middle]
            let trailing = panes[middle...]
            let weights = panes.map { pane -> Double in
                let weight = PaneSizing.weight(pane.share)
                return weight.isFinite ? weight : 1
            }
            let total = weights.reduce(0, +)
            let left = weights.prefix(leading.count).reduce(0, +)
            // Zero-weight panes still need positive tree proportions; the layout's minimum handles them.
            let fraction = total > 0 && total.isFinite ? left / total : Double(leading.count) / Double(panes.count)
            return .split(id: "legacy_\(panes.startIndex)_\(panes.endIndex)",
                arrangement: arrangement, fraction: min(max(fraction, 0.000_001), 0.999_999),
                first: build(leading), second: build(trailing))
        }
        return build(panes[...])
    }

    /// Returns nil for invalid input and for a drop that already has the requested placement.
    public func moving(_ source: PaneID, relativeTo target: PaneID, position: PaneDropPosition) -> PaneLayout? {
        let order = paneIDs
        guard source != target, order.contains(source), order.contains(target) else { return nil }
        if position == .center {
            return replacingPanes { $0 == source ? target : ($0 == target ? source : $0) }
        }
        guard let axis = position.arrangement else { return nil }
        if hasDirectPlacement(source, target: target, arrangement: axis, isLeading: position.isLeading) { return nil }
        guard let remainder = removing(source) else { return nil }
        let result = remainder.replacing(target) { targetLeaf in
            .split(id: "split_" + UUID().uuidString.lowercased(), arrangement: axis, fraction: 0.5,
                first: position.isLeading ? .pane(source) : targetLeaf,
                second: position.isLeading ? targetLeaf : .pane(source))
        }
        return result.isValid ? result : nil
    }

    /// Rotates the smallest split that directly contains this pane, leaving its other groups intact.
    public func togglingGroup(containing paneID: PaneID) -> PaneLayout? {
        switch self {
        case .pane: return nil
        case .split(let id, let axis, let fraction, let first, let second):
            guard paneIDs.contains(paneID) else { return nil }
            if first == .pane(paneID) || second == .pane(paneID) {
                return .split(id: id, arrangement: axis.toggled, fraction: fraction, first: first, second: second)
            }
            if let changed = first.togglingGroup(containing: paneID) {
                return .split(id: id, arrangement: axis, fraction: fraction, first: changed, second: second)
            }
            guard let changed = second.togglingGroup(containing: paneID) else { return nil }
            return .split(id: id, arrangement: axis, fraction: fraction, first: first, second: changed)
        }
    }

    public func resizing(splitID: String, fraction: Double) -> PaneLayout? {
        guard fraction.isFinite, fraction > 0, fraction < 1 else { return nil }
        switch self {
        case .pane: return nil
        case .split(let id, let axis, let previous, let first, let second):
            if id == splitID {
                guard abs(previous - fraction) > 0.000_001 else { return nil }
                return .split(id: id, arrangement: axis, fraction: fraction, first: first, second: second)
            }
            if let changed = first.resizing(splitID: splitID, fraction: fraction) {
                return .split(id: id, arrangement: axis, fraction: previous, first: changed, second: second)
            }
            guard let changed = second.resizing(splitID: splitID, fraction: fraction) else { return nil }
            return .split(id: id, arrangement: axis, fraction: previous, first: first, second: changed)
        }
    }

    /// Gives every descendant pane an equal proportional area while keeping the split topology.
    /// Geometry still enforces page minimums and allocates divider space at the current window size.
    public func equalized() -> PaneLayout? {
        guard isValid else { return nil }
        func equalize(_ node: PaneLayout) -> (layout: PaneLayout, count: Int, changed: Bool) {
            switch node {
            case .pane:
                return (node, 1, false)
            case .split(let id, let axis, let previous, let first, let second):
                let leading = equalize(first)
                let trailing = equalize(second)
                let count = leading.count + trailing.count
                let fraction = Double(leading.count) / Double(count)
                return (.split(id: id, arrangement: axis, fraction: fraction,
                    first: leading.layout, second: trailing.layout), count,
                    leading.changed || trailing.changed || abs(previous - fraction) > 0.000_001)
            }
        }
        let result = equalize(self)
        return result.changed ? result.layout : nil
    }

    public func removing(_ paneID: PaneID) -> PaneLayout? {
        pruning { $0 != paneID }
    }

    /// Repairs placement after ordinary tab creation/closure or a direct content replacement.
    public func reconciled(with panes: [ContentPane], arrangement: PaneArrangement) -> PaneLayout? {
        let wanted = Set(panes.map(\.id))
        guard wanted.count == panes.count else { return nil }
        var result = pruning { wanted.contains($0) }
        var present = Set(result?.paneIDs ?? [])
        for pane in panes where !present.contains(pane.id) {
            if let previous = result {
                result = .split(id: "split_" + UUID().uuidString.lowercased(), arrangement: arrangement,
                    fraction: Double(present.count) / Double(present.count + 1), first: previous, second: .pane(pane.id))
            } else {
                result = .pane(pane.id)
            }
            present.insert(pane.id)
        }
        guard let result else { return nil }
        return result.isValid ? result : result.balancingCoaxialSplits()
    }

    /// Long runs of newly opened tabs must not create an ever-deeper binary spine. Reassociate
    /// only parallel cuts when a bound is reached; mixed-axis groups remain intact.
    private func balancingCoaxialSplits() -> PaneLayout {
        guard case .split(_, let axis, _, _, _) = self else { return self }
        var groups: [(node: PaneLayout, weight: Double)] = []
        func collect(_ node: PaneLayout, weight: Double) {
            if case .split(_, let childAxis, let fraction, let first, let second) = node, childAxis == axis {
                collect(first, weight: weight * fraction)
                collect(second, weight: weight * (1 - fraction))
            } else {
                groups.append((node.balancingCoaxialSplits(), weight))
            }
        }
        collect(self, weight: 1)
        func build(_ groups: ArraySlice<(node: PaneLayout, weight: Double)>) -> PaneLayout {
            if groups.count == 1 { return groups.first!.node }
            let middle = groups.index(groups.startIndex, offsetBy: groups.count / 2)
            let leading = groups[..<middle]
            let trailing = groups[middle...]
            let total = groups.reduce(0) { $0 + $1.weight }
            let fraction = total > 0 ? leading.reduce(0) { $0 + $1.weight } / total : 0.5
            return .split(id: "split_" + UUID().uuidString.lowercased(), arrangement: axis,
                fraction: min(max(fraction, 0.000_001), 0.999_999), first: build(leading), second: build(trailing))
        }
        return build(groups[...])
    }

    public var isValid: Bool {
        var leaves = Set<PaneID>()
        var splits = Set<String>()
        var count = 0
        func visit(_ node: PaneLayout, depth: Int) -> Bool {
            count += 1
            guard depth <= Self.maximumDepth, count <= Self.maximumNodes else { return false }
            switch node {
            case .pane(let id):
                return !id.rawValue.isEmpty && id.rawValue.utf8.count <= 256 && leaves.insert(id).inserted
            case .split(let id, _, let fraction, let first, let second):
                return !id.isEmpty && id.utf8.count <= 256 && splits.insert(id).inserted &&
                    fraction.isFinite && fraction > 0 && fraction < 1 &&
                    visit(first, depth: depth + 1) && visit(second, depth: depth + 1)
            }
        }
        return visit(self, depth: 0)
    }

    private func hasDirectPlacement(_ source: PaneID, target: PaneID, arrangement: PaneArrangement, isLeading: Bool) -> Bool {
        guard case .split(_, let axis, _, let first, let second) = self else { return false }
        if axis == arrangement,
           first == .pane(isLeading ? source : target), second == .pane(isLeading ? target : source) { return true }
        return first.hasDirectPlacement(source, target: target, arrangement: arrangement, isLeading: isLeading) ||
            second.hasDirectPlacement(source, target: target, arrangement: arrangement, isLeading: isLeading)
    }

    private func replacing(_ paneID: PaneID, with replacement: (PaneLayout) -> PaneLayout) -> PaneLayout {
        switch self {
        case .pane(let id): return id == paneID ? replacement(self) : self
        case .split(let id, let axis, let fraction, let first, let second):
            return .split(id: id, arrangement: axis, fraction: fraction,
                first: first.replacing(paneID, with: replacement), second: second.replacing(paneID, with: replacement))
        }
    }

    private func replacingPanes(_ replace: (PaneID) -> PaneID) -> PaneLayout {
        switch self {
        case .pane(let id): return .pane(replace(id))
        case .split(let id, let axis, let fraction, let first, let second):
            return .split(id: id, arrangement: axis, fraction: fraction,
                first: first.replacingPanes(replace), second: second.replacingPanes(replace))
        }
    }

    private func pruning(_ keep: (PaneID) -> Bool) -> PaneLayout? {
        switch self {
        case .pane(let id): return keep(id) ? self : nil
        case .split(let id, let axis, let fraction, let first, let second):
            let leading = first.pruning(keep)
            let trailing = second.pruning(keep)
            switch (leading, trailing) {
            case (.some(let first), .some(let second)):
                return .split(id: id, arrangement: axis, fraction: fraction, first: first, second: second)
            case (.some(let only), nil), (nil, .some(let only)): return only
            case (nil, nil): return nil
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case kind, paneID, id, arrangement, fraction, first, second }

    public init(from decoder: Decoder) throws {
        var count = 0
        self = try Self.decode(from: decoder, depth: 0, count: &count)
        guard isValid else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid pane layout"))
        }
    }

    private static func decode(from decoder: Decoder, depth: Int, count: inout Int) throws -> PaneLayout {
        count += 1
        guard depth <= maximumDepth, count <= maximumNodes else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Pane layout exceeds its bounds"))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .kind) {
        case "pane": return .pane(try container.decode(PaneID.self, forKey: .paneID))
        case "split":
            return .split(id: try container.decode(String.self, forKey: .id),
                arrangement: try container.decode(PaneArrangement.self, forKey: .arrangement),
                fraction: try container.decode(Double.self, forKey: .fraction),
                first: try decode(from: container.superDecoder(forKey: .first), depth: depth + 1, count: &count),
                second: try decode(from: container.superDecoder(forKey: .second), depth: depth + 1, count: &count))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown pane layout kind")
        }
    }

    public func encode(to encoder: Encoder) throws {
        guard isValid else {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Invalid pane layout"))
        }
        try encodeNode(to: encoder)
    }

    private func encodeNode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let id):
            try container.encode("pane", forKey: .kind)
            try container.encode(id, forKey: .paneID)
        case .split(let id, let axis, let fraction, let first, let second):
            try container.encode("split", forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(axis, forKey: .arrangement)
            try container.encode(fraction, forKey: .fraction)
            try first.encodeNode(to: container.superEncoder(forKey: .first))
            try second.encodeNode(to: container.superEncoder(forKey: .second))
        }
    }
}
