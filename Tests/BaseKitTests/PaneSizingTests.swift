import BaseKit
import Foundation
import Testing

/// The split rule has no view in it precisely so it can be tested like this — every awkward case
/// (a weight of zero, four panes on a window too short for them) is arithmetic rather than something
/// that can only be seen by dragging a divider in a running app.
@Suite("PaneSizing — the split rule, with no view")
struct PaneSizingTests {

    @Test("all-nil divides equally, and the lengths sum to the space")
    func allNilDividesEqually() {
        let lengths = PaneSizing.lengths(for: [nil, nil, nil], available: 900)

        #expect(lengths.count == 3)
        for length in lengths { #expect(abs(length - 300) < 1e-9) }
        #expect(abs(lengths.reduce(0, +) - 900) < 1e-9)
    }

    @Test("nil is a weight of 1.0, so one set share only bends the ratio")
    func oneSetAmongNils() {
        // Weights 3, 1, 1 over 1000 → 600, 200, 200.
        let lengths = PaneSizing.lengths(for: [3.0, nil, nil], available: 1000)

        #expect(abs(lengths[0] - 600) < 1e-9)
        #expect(abs(lengths[1] - 200) < 1e-9)
        #expect(abs(lengths[2] - 200) < 1e-9)
    }

    @Test("two panes split by weight")
    func twoPanes() {
        let lengths = PaneSizing.lengths(for: [3.0, 1.0], available: 800)

        #expect(abs(lengths[0] - 600) < 1e-9)
        #expect(abs(lengths[1] - 200) < 1e-9)
    }

    /// The case that decides what a zero weight *means*: not "invisible", but "as small as the rule
    /// allows". The zero-weight pane lands on the minimum and the others share the rest.
    @Test("a zero weight lands on the minimum, not on zero")
    func zeroWeightIsTheMinimumNotZero() {
        let lengths = PaneSizing.lengths(for: [1.0, 0.0, 1.0], available: 1000)

        #expect(abs(lengths[1] - PaneSizing.minimumLength) < 1e-9, "floored, not flattened")
        #expect(lengths[0] > PaneSizing.minimumLength)
        #expect(abs(lengths[0] - lengths[2]) < 1e-9, "the two weighted panes still agree")
        #expect(abs(lengths.reduce(0, +) - 1000) < 1e-9, "and the space is still fully used")
    }

    @Test("a proportional pane below the minimum is lifted, and the rest give up the slack")
    func clampingLiftsTheSmallestPane() {
        // 9 : 1 over 1000 → 900 : 100, and 100 is under the 160 minimum.
        let lengths = PaneSizing.lengths(for: [9.0, 1.0], available: 1000)

        #expect(lengths.allSatisfy { $0 >= PaneSizing.minimumLength })
        #expect(abs(lengths.reduce(0, +) - 1000) < 1e-9)
    }

    /// **The degenerate case's stated answer.** Four panes on 500 pt need 640 pt of minimums, which
    /// cannot fit. The minimum is the thing that is *not* traded away: every pane still gets it and
    /// the row overflows, because the alternative — scaling every pane down to fit — is how a pane
    /// becomes a few points wide and quietly unusable.
    @Test("narrower than the sum of the minimums, the panes overflow rather than shrink")
    func narrowerThanTheSumOfMinimumsOverflows() {
        let lengths = PaneSizing.lengths(for: [nil, nil, nil, nil], available: 500)

        #expect(lengths.allSatisfy { abs($0 - PaneSizing.minimumLength) < 1e-9 })
        #expect(lengths.reduce(0, +) > 500, "the sum exceeds the space on purpose")
    }

    @Test("exactly the sum of the minimums still fits, and is not yet degenerate")
    func exactlyTheSumOfMinimumsFits() {
        let lengths = PaneSizing.lengths(for: [nil, nil, nil], available: 3 * PaneSizing.minimumLength)

        for length in lengths { #expect(abs(length - PaneSizing.minimumLength) < 1e-9) }
        #expect(abs(lengths.reduce(0, +) - 3 * PaneSizing.minimumLength) < 1e-9)
    }

    @Test("a split with no panes has no lengths")
    func noPanes() {
        #expect(PaneSizing.lengths(for: [], available: 900).isEmpty)
    }

    @Test("weight reads nil as one, a number as itself, and a negative as zero")
    func weightOfNil() {
        #expect(PaneSizing.weight(nil) == 1.0)
        #expect(PaneSizing.weight(2.5) == 2.5)
        #expect(PaneSizing.weight(-3.0) == 0.0, "a corrupt negative cannot pull a pane under the minimum")
    }

    @Test("a corrupt negative share is floored, so no pane drops below the minimum")
    func negativeShareCannotBreakTheMinimum() {
        let lengths = PaneSizing.lengths(for: [-5.0, nil, nil], available: 1000)

        #expect(lengths.allSatisfy { $0 >= PaneSizing.minimumLength })
        #expect(abs(lengths.reduce(0, +) - 1000) < 1e-9, "and the space is still fully used")
    }

    @Test("a drag's boundary is clamped to the minimum on both sides")
    func boundaryClamp() {
        #expect(PaneSizing.boundary(combined: 1000, requested: -50) == PaneSizing.minimumLength)
        #expect(PaneSizing.boundary(combined: 1000, requested: 9999) == 1000 - PaneSizing.minimumLength)
        #expect(PaneSizing.boundary(combined: 1000, requested: 400) == 400)
        #expect(PaneSizing.boundary(combined: 300, requested: 150) == nil,
                "two minimums do not fit in 300, so there is nowhere legal to put the boundary")
    }

    @Test("the weights a drag writes keep their sum, so every other pane keeps its length")
    func weightsPreserveTheCombinedWeight() {
        let weights = PaneSizing.weights(
            splittingLeading: 300, trailing: 100, forLeading: nil, trailing: nil
        )

        #expect(abs(weights.leading - 1.5) < 1e-9, "a combined weight of 2.0 shared 3:1")
        #expect(abs(weights.trailing - 0.5) < 1e-9)
        #expect(abs((weights.leading + weights.trailing) - 2.0) < 1e-9)
    }

    /// The property that makes writing weights rather than lengths honest: the boundary the pointer
    /// leaves is the boundary the rule redraws on the next layout, and the panes beyond it do not move.
    @Test("a drag round-trips: the boundary is redrawn where it was left")
    func dragRoundTripReproducesTheBoundary() throws {
        let shares: [Double?] = [nil, nil, nil]
        let available = 1200.0
        let base = PaneSizing.lengths(for: shares, available: available)
        let combined = base[0] + base[1]

        let boundary = try #require(PaneSizing.boundary(combined: combined, requested: 500))
        let weights = PaneSizing.weights(
            splittingLeading: boundary,
            trailing: combined - boundary,
            forLeading: shares[0],
            trailing: shares[1]
        )

        let redrawn = PaneSizing.lengths(for: [weights.leading, weights.trailing, shares[2]], available: available)
        #expect(abs(redrawn[0] - 500) < 1e-6, "the boundary lands where it was released")
        #expect(abs(redrawn[2] - base[2]) < 1e-6, "and the untouched pane did not move")
    }
}
