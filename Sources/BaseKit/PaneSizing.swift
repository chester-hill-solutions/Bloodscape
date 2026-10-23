import Foundation

/// Turns the panes' persisted `share` weights into the lengths that divide a space's content area.
///
/// **One rule for the whole split.** A `ContentPane.share` is a *weight*, and `nil` is a weight of
/// `1.0` — so a space where nothing has ever been dragged divides equally, which is exactly what
/// every space did before the field existed, and there is no second "equal split" code path to keep
/// in step with the weighted one. A pane's proportion is `weight / (sum of weights)`.
///
/// **Pure arithmetic on purpose.** No SwiftUI, no `GeometryReader`, no panes — the callers pass in
/// the weights and the length the content area actually has, and get lengths back. That is what lets
/// the awkward cases (a weight of zero, four panes on a window too short to hold them) be *tested*
/// rather than reasoned about by staring at a view.
///
/// **The two axes are never conflated.** These lengths describe how the **window** is divided. How
/// wide a *page* renders is `PaneWidthMode`, a different field with a different name — see
/// ``ContentPane/share`` and ``PaneArrangement`` for why the separation exists.
public enum PaneSizing {

    /// The smallest a pane is allowed to be, along the split axis.
    ///
    /// Named **once**, here, because it is enforced in two places that must agree: the sizing rule
    /// below, and the drag clamp in the divider. A pane much below this shows too little of a page to
    /// be worth having — the sidebar's own 232 pt, the omnibox and the status bar are the scale this
    /// is chosen against — and the number is a *floor*, not a target, in both places.
    public static let minimumLength: Double = 160

    /// A share read as the weight it stands for: `nil` is an equal share, i.e. a weight of `1.0`.
    ///
    /// A **negative** share is a corrupt value — nothing here writes one — and it reads as zero,
    /// "as small as allowed", rather than as a negative weight that could pull a pane *under* the
    /// minimum and quietly falsify the rule's one promise.
    ///
    /// Public because the divider compares a *proposed* weight against the pane's current one, and
    /// the comparison has to read `nil` the same way the layout does — otherwise re-writing an equal
    /// split as `1.0` over a `nil` looks like an edit and churns the workspace file.
    public static func weight(_ share: Double?) -> Double { max(0, share ?? 1.0) }

    /// The length each pane gets, given its weight and the length available to all of them.
    ///
    /// `available` is the whole content area **minus** the space the dividers take, so the lengths
    /// returned sum to it and the layout as a whole sums to the window.
    ///
    /// - When every pane's proportional share already clears ``minimumLength``, the result is exactly
    ///   proportional and sums to `available`.
    /// - When proportionality would put some pane below the minimum, every pane is given the minimum
    ///   and the length left over is shared by weight. This is what makes a weight of **zero** mean
    ///   "as small as allowed" rather than "invisible": the zero-weight pane lands on the minimum and
    ///   the rest divide the remainder.
    /// - When the content area cannot hold `panes × minimum` at all, **the minimum wins and the panes
    ///   together overflow `available`** (the far end clips). That decision is the one `SP8` asks to
    ///   be stated rather than discovered as a zero-width pane; the alternative is refused below.
    public static func lengths(for shares: [Double?], available: Double) -> [Double] {
        guard !shares.isEmpty else { return [] }

        let weights = shares.map(weight)
        let total = weights.reduce(0, +)
        let floor = minimumLength * Double(shares.count)

        // The degenerate case, and the decision: the minimum is a floor we never trade away. If the
        // area is shorter than `panes × minimum`, every pane still gets the minimum and the row (or
        // column) overflows its container, which clips the far end. The alternative — scaling every
        // pane down to fit — keeps the arithmetic tidy and is how a pane ends up a few points wide
        // and quietly unusable, so it is refused. The overflow is visible and self-correcting: the
        // person widens the window or closes a pane.
        if available <= floor {
            return weights.map { _ in minimumLength }
        }

        // Every weight explicitly zero is the one case with no ratio to divide by. An equal split is
        // the honest answer: "no preference" and "all the same preference" should not differ, and
        // `available > floor` here guarantees each share is at least the minimum.
        guard total > 0 else {
            return weights.map { _ in available / Double(shares.count) }
        }

        let proportional = weights.map { $0 / total * available }
        if proportional.allSatisfy({ $0 >= minimumLength }) { return proportional }

        // At least one pane is under the minimum, so hand everyone the minimum and split only the
        // slack by weight. Doing it this way round (rather than clamping the small panes after the
        // fact) is what keeps the total at `available`: a clamp after the fact would leave the
        // panes summing to more than the window for no stated reason.
        let slack = available - floor
        return weights.map { minimumLength + $0 / total * slack }
    }

    /// Where a drag may put the boundary between two adjacent panes, or `nil` when it cannot move.
    ///
    /// `combined` is the two panes' laid-out lengths added together — a drag moves the boundary
    /// *within* that span and must leave the total alone, so the panes beyond the divider do not
    /// budge. `requested` is where the pointer asks the boundary to go. The result is clamped to the
    /// minimum on both sides.
    ///
    /// `nil` means the span itself is smaller than two minimums, so there is no position for the
    /// boundary that leaves both panes legal. The caller does nothing then rather than pick a side:
    /// the degenerate case is the sizing rule's to answer (it overflows), not the drag's.
    public static func boundary(combined: Double, requested: Double) -> Double? {
        guard combined >= 2 * minimumLength else { return nil }
        return min(max(requested, minimumLength), combined - minimumLength)
    }

    /// The two weights that put the boundary between two panes where a drag left it.
    ///
    /// The two weights keep their **combined** weight (`leadingShare + trailingShare`, each read
    /// through ``weight(_:)``) and split it in the ratio of the two new lengths. Preserving the sum
    /// is the whole point: every *other* pane's proportion is `weight / total`, so as long as the
    /// total is unchanged their lengths are too — which is what "a drag adjusts only the two panes
    /// adjacent to the divider" means in a model that stores weights rather than points.
    ///
    /// Exact when the sizing rule is in its proportional branch, which is every case the person can
    /// actually see. When the minimum is already binding for one of the two panes the rule's own
    /// branch changes under the weights, so the boundary can land a point or two from where it was
    /// released — the weights, not the pixels, are what persist.
    public static func weights(
        splittingLeading leading: Double,
        trailing: Double,
        forLeading leadingShare: Double?,
        trailing trailingShare: Double?
    ) -> (leading: Double, trailing: Double) {
        let combined = weight(leadingShare) + weight(trailingShare)
        let span = leading + trailing
        guard span > 0 else { return (weight(leadingShare), weight(trailingShare)) }
        let leadingWeight = combined * leading / span
        return (leadingWeight, combined - leadingWeight)
    }
}
