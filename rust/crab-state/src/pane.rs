//! Nested pane layout: the split tree that places panes inside one space.
//!
//! `Space.content` stays the ordered list of panes and keeps their pages and
//! browser identities; this tree is placement only. It is the same wire shape
//! the older product writes (`kind`, `paneID`, `id`, `arrangement`, `fraction`,
//! `first`, `second`), so a workspace saved there loads here and back.
//!
//! The reducers that rewrite the tree under a person's hands (drag to split,
//! rotate a group, drag a divider) come with the pane UI; this module owns the
//! model, its invariants, the flat→tree migration and the geometry a renderer
//! needs.

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};

use crate::model::{ContentPane, PaneArrangement, PaneID};

/// Deepest legal tree. A spine of splits grows with each added pane, so this is
/// the backstop against a corrupt or hostile file, not a design limit.
pub const MAXIMUM_DEPTH: usize = 64;
/// Most nodes a legal tree may hold.
pub const MAXIMUM_NODES: usize = 4_095;
/// The smallest a pane may be along its split axis, in points.
pub const MINIMUM_PANE_LENGTH: f64 = 160.0;
/// The space a divider occupies between two panes, in points.
pub const DIVIDER_THICKNESS: f64 = 6.0;

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum PaneLayout {
    Pane {
        #[serde(rename = "paneID")]
        pane: PaneID,
    },
    Split {
        id: String,
        arrangement: PaneArrangement,
        fraction: f64,
        first: Box<PaneLayout>,
        second: Box<PaneLayout>,
    },
}

impl PaneLayout {
    pub fn leaf(pane: PaneID) -> Self {
        Self::Pane { pane }
    }

    pub fn split(
        id: impl Into<String>,
        arrangement: PaneArrangement,
        fraction: f64,
        first: PaneLayout,
        second: PaneLayout,
    ) -> Self {
        Self::Split {
            id: id.into(),
            arrangement,
            fraction,
            first: Box::new(first),
            second: Box::new(second),
        }
    }

    /// Every pane in reading order.
    pub fn pane_ids(&self) -> Vec<&PaneID> {
        let mut ids = Vec::new();
        self.collect_panes(&mut ids);
        ids
    }

    fn collect_panes<'a>(&'a self, ids: &mut Vec<&'a PaneID>) {
        match self {
            Self::Pane { pane } => ids.push(pane),
            Self::Split { first, second, .. } => {
                first.collect_panes(ids);
                second.collect_panes(ids);
            }
        }
    }

    /// The axis of the outermost split, if this is a split at all.
    pub fn arrangement(&self) -> Option<PaneArrangement> {
        match self {
            Self::Pane { .. } => None,
            Self::Split { arrangement, .. } => Some(*arrangement),
        }
    }

    /// Well-formed: bounded, unique ids, unique splits and usable fractions.
    pub fn is_valid(&self) -> bool {
        let mut panes = BTreeSet::new();
        let mut splits = BTreeSet::new();
        let mut count = 0usize;
        self.validate(0, &mut count, &mut panes, &mut splits)
    }

    fn validate(
        &self,
        depth: usize,
        count: &mut usize,
        panes: &mut BTreeSet<PaneID>,
        splits: &mut BTreeSet<String>,
    ) -> bool {
        *count += 1;
        if depth > MAXIMUM_DEPTH || *count > MAXIMUM_NODES {
            return false;
        }
        match self {
            Self::Pane { pane } => {
                let raw = pane.as_str();
                !raw.is_empty() && raw.len() <= 256 && panes.insert(pane.clone())
            }
            Self::Split {
                id,
                fraction,
                first,
                second,
                ..
            } => {
                !id.is_empty()
                    && id.len() <= 256
                    && splits.insert(id.clone())
                    && fraction.is_finite()
                    && *fraction > 0.0
                    && *fraction < 1.0
                    && first.validate(depth + 1, count, panes, splits)
                    && second.validate(depth + 1, count, panes, splits)
            }
        }
    }

    /// A deterministic, balanced projection of the flat pane list.
    ///
    /// This is the migration for a workspace written before the tree existed,
    /// and the fallback whenever a stored tree no longer matches the panes.
    /// Shares are weights, so a space nobody has dragged divides evenly.
    pub fn flat(panes: &[ContentPane], arrangement: PaneArrangement) -> Option<Self> {
        if panes.is_empty() {
            return None;
        }
        let unique: BTreeSet<&PaneID> = panes.iter().map(|pane| &pane.id).collect();
        if unique.len() != panes.len() {
            return None;
        }
        fn build(panes: &[ContentPane], arrangement: PaneArrangement) -> PaneLayout {
            if panes.len() == 1 {
                return PaneLayout::leaf(panes[0].id.clone());
            }
            let middle = panes.len() / 2;
            let weights: Vec<f64> = panes
                .iter()
                .map(|pane| {
                    let weight = pane.share.unwrap_or(1.0);
                    if weight.is_finite() {
                        weight.max(0.0)
                    } else {
                        0.0
                    }
                })
                .collect();
            let total: f64 = weights.iter().sum();
            let leading: f64 = weights[..middle].iter().sum();
            let fraction = if total > 0.0 && total.is_finite() {
                leading / total
            } else {
                middle as f64 / panes.len() as f64
            };
            PaneLayout::split(
                format!("legacy_0_{}", panes.len()),
                arrangement,
                fraction.clamp(0.000_001, 0.999_999),
                build(&panes[..middle], arrangement),
                build(&panes[middle..], arrangement),
            )
        }
        Some(build(panes, arrangement))
    }

    /// Drop panes that no longer exist and place the ones that are new.
    ///
    /// Returns `None` when the panes and the tree cannot agree; the caller then
    /// rebuilds from [`Self::flat`].
    pub fn reconciled(&self, panes: &[ContentPane], arrangement: PaneArrangement) -> Option<Self> {
        let wanted: BTreeSet<&PaneID> = panes.iter().map(|pane| &pane.id).collect();
        if wanted.len() != panes.len() {
            return None;
        }
        let mut present = BTreeSet::new();
        let mut result: Option<Self> = self.pruned(&wanted, &mut present);
        for pane in panes {
            if present.contains(&pane.id) {
                continue;
            }
            result = match result {
                None => Some(Self::leaf(pane.id.clone())),
                Some(previous) => {
                    let fraction = present.len() as f64 / (present.len() + 1) as f64;
                    Some(Self::split(
                        format!("split_{}", pane.id.as_str()),
                        arrangement,
                        fraction.clamp(0.000_001, 0.999_999),
                        previous,
                        Self::leaf(pane.id.clone()),
                    ))
                }
            };
            present.insert(pane.id.clone());
        }
        result.filter(PaneLayout::is_valid)
    }

    /// `self` with `pane` split in beside `beside`.
    ///
    /// `leading` places the new pane before the target (left of a row, above a
    /// column). Returns `None` when the target is not in this tree or the result
    /// would be invalid.
    pub fn inserting(
        &self,
        beside: &PaneID,
        pane: PaneID,
        arrangement: PaneArrangement,
        leading: bool,
    ) -> Option<Self> {
        let inserted = self.insert_leaf(beside, pane, arrangement, leading);
        inserted.filter(PaneLayout::is_valid)
    }

    fn insert_leaf(
        &self,
        beside: &PaneID,
        pane: PaneID,
        arrangement: PaneArrangement,
        leading: bool,
    ) -> Option<Self> {
        match self {
            Self::Pane { pane: here } if here == beside => Some(Self::split(
                format!("split_{}", pane.as_str()),
                arrangement,
                0.5,
                if leading {
                    Self::leaf(pane.clone())
                } else {
                    Self::leaf(here.clone())
                },
                if leading {
                    Self::leaf(here.clone())
                } else {
                    Self::leaf(pane.clone())
                },
            )),
            Self::Pane { .. } => None,
            Self::Split {
                id,
                arrangement: axis,
                fraction,
                first,
                second,
            } => {
                if let Some(changed) = first.insert_leaf(beside, pane.clone(), arrangement, leading)
                {
                    return Some(Self::Split {
                        id: id.clone(),
                        arrangement: *axis,
                        fraction: *fraction,
                        first: Box::new(changed),
                        second: second.clone(),
                    });
                }
                let changed = second.insert_leaf(beside, pane, arrangement, leading)?;
                Some(Self::Split {
                    id: id.clone(),
                    arrangement: *axis,
                    fraction: *fraction,
                    first: first.clone(),
                    second: Box::new(changed),
                })
            }
        }
    }

    /// Turn the smallest split that directly contains `pane` on the other axis,
    /// leaving the other groups alone.
    pub fn toggled_group(&self, pane: &PaneID) -> Option<Self> {
        self.toggle_containing(pane).filter(PaneLayout::is_valid)
    }

    fn toggle_containing(&self, pane: &PaneID) -> Option<Self> {
        match self {
            Self::Pane { .. } => None,
            Self::Split {
                id,
                arrangement,
                fraction,
                first,
                second,
            } => {
                if matches!(first.as_ref(), Self::Pane { pane: here } if here == pane)
                    || matches!(second.as_ref(), Self::Pane { pane: here } if here == pane)
                {
                    return Some(Self::Split {
                        id: id.clone(),
                        arrangement: match arrangement {
                            PaneArrangement::Row => PaneArrangement::Column,
                            PaneArrangement::Column => PaneArrangement::Row,
                        },
                        fraction: *fraction,
                        first: first.clone(),
                        second: second.clone(),
                    });
                }
                if let Some(changed) = first.toggle_containing(pane) {
                    return Some(Self::Split {
                        id: id.clone(),
                        arrangement: *arrangement,
                        fraction: *fraction,
                        first: Box::new(changed),
                        second: second.clone(),
                    });
                }
                let changed = second.toggle_containing(pane)?;
                Some(Self::Split {
                    id: id.clone(),
                    arrangement: *arrangement,
                    fraction: *fraction,
                    first: first.clone(),
                    second: Box::new(changed),
                })
            }
        }
    }

    /// Change one split's fraction, leaving every other split alone.
    pub fn resizing(&self, split_id: &str, fraction: f64) -> Option<Self> {
        if !fraction.is_finite() || fraction <= 0.0 || fraction >= 1.0 {
            return None;
        }
        self.resize_containing(split_id, fraction)
            .filter(PaneLayout::is_valid)
    }

    fn resize_containing(&self, split_id: &str, fraction: f64) -> Option<Self> {
        match self {
            Self::Pane { .. } => None,
            Self::Split {
                id,
                arrangement,
                fraction: previous,
                first,
                second,
            } => {
                if id == split_id {
                    if (previous - fraction).abs() <= 0.000_001 {
                        return None;
                    }
                    return Some(Self::Split {
                        id: id.clone(),
                        arrangement: *arrangement,
                        fraction,
                        first: first.clone(),
                        second: second.clone(),
                    });
                }
                if let Some(changed) = first.resize_containing(split_id, fraction) {
                    return Some(Self::Split {
                        id: id.clone(),
                        arrangement: *arrangement,
                        fraction: *previous,
                        first: Box::new(changed),
                        second: second.clone(),
                    });
                }
                let changed = second.resize_containing(split_id, fraction)?;
                Some(Self::Split {
                    id: id.clone(),
                    arrangement: *arrangement,
                    fraction: *previous,
                    first: first.clone(),
                    second: Box::new(changed),
                })
            }
        }
    }

    /// Move `source` beside `target`.
    ///
    /// An edge creates a split; the centre exchanges the two positions. Pages,
    /// browser identities and the pane records are untouched — this is placement
    /// only. Returns `None` for unknown panes, the same pane, or a move that
    /// would leave the layout as it is.
    pub fn moving(
        &self,
        source: &PaneID,
        target: &PaneID,
        position: PaneDropPosition,
    ) -> Option<Self> {
        if source == target {
            return None;
        }
        let panes = self.pane_ids();
        if !panes.iter().any(|pane| *pane == source) || !panes.iter().any(|pane| *pane == target) {
            return None;
        }
        if let Some(arrangement) = position.arrangement() {
            if self.has_direct(source, target, arrangement, position.is_leading()) {
                return None;
            }
        }
        let result = match position.arrangement() {
            None => self.swapped(source, target),
            Some(arrangement) => {
                let without = self.removing(source)?;
                without.replacing_leaf(target, |target_leaf| {
                    let source_leaf = PaneLayout::leaf(source.clone());
                    let (first, second) = if position.is_leading() {
                        (source_leaf, target_leaf)
                    } else {
                        (target_leaf, source_leaf)
                    };
                    PaneLayout::split(
                        format!("split_{}", source.as_str()),
                        arrangement,
                        0.5,
                        first,
                        second,
                    )
                })?
            }
        };
        (result != *self && result.is_valid()).then_some(result)
    }

    /// Whether the two panes are already arranged exactly this way.
    fn has_direct(
        &self,
        source: &PaneID,
        target: &PaneID,
        arrangement: PaneArrangement,
        source_leads: bool,
    ) -> bool {
        let Self::Split {
            arrangement: axis,
            first,
            second,
            ..
        } = self
        else {
            return false;
        };
        let is = |node: &PaneLayout, pane: &PaneID| matches!(node, PaneLayout::Pane { pane: here } if here == pane);
        if *axis == arrangement
            && ((source_leads && is(first, source) && is(second, target))
                || (!source_leads && is(first, target) && is(second, source)))
        {
            return true;
        }
        first.has_direct(source, target, arrangement, source_leads)
            || second.has_direct(source, target, arrangement, source_leads)
    }

    fn swapped(&self, a: &PaneID, b: &PaneID) -> Self {
        match self {
            Self::Pane { pane } if pane == a => Self::leaf(b.clone()),
            Self::Pane { pane } if pane == b => Self::leaf(a.clone()),
            Self::Pane { .. } => self.clone(),
            Self::Split {
                id,
                arrangement,
                fraction,
                first,
                second,
            } => Self::Split {
                id: id.clone(),
                arrangement: *arrangement,
                fraction: *fraction,
                first: Box::new(first.swapped(a, b)),
                second: Box::new(second.swapped(a, b)),
            },
        }
    }

    fn replacing_leaf(
        &self,
        target: &PaneID,
        replacement: impl Fn(PaneLayout) -> PaneLayout + Copy,
    ) -> Option<Self> {
        match self {
            Self::Pane { pane } if pane == target => Some(replacement(self.clone())),
            Self::Pane { .. } => None,
            Self::Split {
                id,
                arrangement,
                fraction,
                first,
                second,
            } => {
                if let Some(changed) = first.replacing_leaf(target, replacement) {
                    return Some(Self::Split {
                        id: id.clone(),
                        arrangement: *arrangement,
                        fraction: *fraction,
                        first: Box::new(changed),
                        second: second.clone(),
                    });
                }
                let changed = second.replacing_leaf(target, replacement)?;
                Some(Self::Split {
                    id: id.clone(),
                    arrangement: *arrangement,
                    fraction: *fraction,
                    first: first.clone(),
                    second: Box::new(changed),
                })
            }
        }
    }

    /// The axis of the smallest split that directly contains `pane`.
    ///
    /// A pointer drop uses it to choose which halves of a pane's header mean
    /// "left/right" and which mean "above/below".
    pub fn group_arrangement(&self, pane: &PaneID) -> Option<PaneArrangement> {
        match self {
            Self::Pane { .. } => None,
            Self::Split {
                arrangement,
                first,
                second,
                ..
            } => {
                let in_first = first.pane_ids().iter().any(|id| *id == pane);
                let in_second = second.pane_ids().iter().any(|id| *id == pane);
                if in_first {
                    first.group_arrangement(pane).or(Some(*arrangement))
                } else if in_second {
                    second.group_arrangement(pane).or(Some(*arrangement))
                } else {
                    None
                }
            }
        }
    }

    /// The pane one position before or after `pane` in reading order.
    pub fn adjacent(&self, pane: &PaneID, delta: isize) -> Option<PaneID> {
        let panes = self.pane_ids();
        let index = panes.iter().position(|candidate| *candidate == pane)?;
        let target = index as isize + delta;
        if target < 0 || target as usize >= panes.len() {
            return None;
        }
        panes.get(target as usize).map(|pane| (*pane).clone())
    }

    /// Give every pane an equal share of its group, keeping the topology.
    ///
    /// Each split's fraction becomes the leaf count on its leading side over the
    /// whole group, so three panes in a row read 1/3 and 1/2 of the remainder.
    pub fn equalized(&self) -> Option<Self> {
        fn walk(node: &PaneLayout) -> (PaneLayout, usize, bool) {
            match node {
                PaneLayout::Pane { .. } => (node.clone(), 1, false),
                PaneLayout::Split {
                    id,
                    arrangement,
                    fraction,
                    first,
                    second,
                } => {
                    let (first, first_count, first_changed) = walk(first);
                    let (second, second_count, second_changed) = walk(second);
                    let count = first_count + second_count;
                    let even = first_count as f64 / count as f64;
                    (
                        PaneLayout::Split {
                            id: id.clone(),
                            arrangement: *arrangement,
                            fraction: even,
                            first: Box::new(first),
                            second: Box::new(second),
                        },
                        count,
                        first_changed || second_changed || (fraction - even).abs() > 0.000_001,
                    )
                }
            }
        }
        let (layout, _, changed) = walk(self);
        if !changed {
            return None;
        }
        layout.is_valid().then_some(layout)
    }

    /// The tree without `pane`, or `None` when nothing would be left.
    pub fn removing(&self, pane: &PaneID) -> Option<Self> {
        let keep: BTreeSet<&PaneID> = self
            .pane_ids()
            .into_iter()
            .filter(|id| *id != pane)
            .collect();
        let mut present = BTreeSet::new();
        self.pruned(&keep, &mut present)
    }

    /// Prune to `keep`, collapsing a split whose sibling disappeared.
    fn pruned<'a>(
        &'a self,
        keep: &BTreeSet<&'a PaneID>,
        present: &mut BTreeSet<PaneID>,
    ) -> Option<Self> {
        match self {
            Self::Pane { pane } => keep.contains(pane).then(|| {
                present.insert(pane.clone());
                self.clone()
            }),
            Self::Split {
                id,
                arrangement,
                fraction,
                first,
                second,
            } => {
                let leading = first.pruned(keep, present);
                let trailing = second.pruned(keep, present);
                match (leading, trailing) {
                    (Some(first), Some(second)) => Some(Self::Split {
                        id: id.clone(),
                        arrangement: *arrangement,
                        fraction: *fraction,
                        first: Box::new(first),
                        second: Box::new(second),
                    }),
                    (Some(only), None) | (None, Some(only)) => Some(only),
                    (None, None) => None,
                }
            }
        }
    }
}

/// Decode a stored tree leniently: a malformed or invalid layout becomes `None`
/// so the space falls back to its flat arrangement instead of failing the file.
pub fn de_lenient<'de, D>(deserializer: D) -> Result<Option<PaneLayout>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let value = Option::<serde_json::Value>::deserialize(deserializer)?;
    Ok(value
        .and_then(|value| serde_json::from_value::<PaneLayout>(value).ok())
        .filter(PaneLayout::is_valid))
}

/// Where a moved pane lands relative to its target.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PaneDropPosition {
    Left,
    Right,
    Top,
    Bottom,
    Center,
}

impl PaneDropPosition {
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "left" => Some(Self::Left),
            "right" => Some(Self::Right),
            "top" => Some(Self::Top),
            "bottom" => Some(Self::Bottom),
            "center" => Some(Self::Center),
            _ => None,
        }
    }

    fn arrangement(self) -> Option<PaneArrangement> {
        match self {
            Self::Left | Self::Right => Some(PaneArrangement::Row),
            Self::Top | Self::Bottom => Some(PaneArrangement::Column),
            Self::Center => None,
        }
    }

    fn is_leading(self) -> bool {
        matches!(self, Self::Left | Self::Top)
    }
}

/// A rectangle in content points, origin at the content area's top-left.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PaneFrame {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
}

/// One divider between two groups, for drawing and dragging.
#[derive(Clone, Debug, PartialEq)]
pub struct PaneSplitGeometry {
    pub id: String,
    pub arrangement: PaneArrangement,
    pub frame: PaneFrame,
    pub span: f64,
    pub leading_length: f64,
    pub minimum_leading: f64,
    pub minimum_trailing: f64,
}

/// The resolved rectangles of a layout at one content size.
#[derive(Clone, Debug, PartialEq)]
pub struct PaneGeometry {
    pub width: f64,
    pub height: f64,
    pub frames: BTreeMap<PaneID, PaneFrame>,
    pub splits: Vec<PaneSplitGeometry>,
}

impl PaneSplitGeometry {
    /// The fraction after dragging the divider by `translation` points along its axis.
    ///
    /// Clamped to both panes' minimums, and `None` when that clamp leaves the
    /// divider within half a point of where it was: a drag that cannot move
    /// anything must not rewrite the stored ratio.
    pub fn fraction_after(&self, translation: f64) -> Option<f64> {
        self.fraction_from_start(self.leading_length / self.span, translation)
    }

    /// The same clamp, but from the fraction the gesture started at, so a live
    /// drag does not compound against the value it just wrote.
    pub fn fraction_from_start(&self, start_fraction: f64, translation: f64) -> Option<f64> {
        if !(self.span > 0.0) || !translation.is_finite() || !start_fraction.is_finite() {
            return None;
        }
        let leading = (start_fraction * self.span + translation)
            .max(self.minimum_leading)
            .min(self.span - self.minimum_trailing);
        let moved = (leading / self.span).clamp(0.000_001, 0.999_999);
        ((moved - start_fraction).abs() * self.span > 0.5).then_some(moved)
    }
}

impl PaneGeometry {
    /// Resolve `layout` inside `available`, never smaller than the panes' minima.
    pub fn new(layout: &PaneLayout, available: (f64, f64)) -> Self {
        let minimum = Self::minimum_size(layout);
        let width = if available.0.is_finite() {
            available.0.max(minimum.0)
        } else {
            minimum.0
        };
        let height = if available.1.is_finite() {
            available.1.max(minimum.1)
        } else {
            minimum.1
        };
        let mut geometry = Self {
            width,
            height,
            frames: BTreeMap::new(),
            splits: Vec::new(),
        };
        geometry.resolve(
            layout,
            PaneFrame {
                x: 0.0,
                y: 0.0,
                width,
                height,
            },
        );
        geometry
    }

    /// The smallest size that still gives every pane its minimum.
    pub fn minimum_size(layout: &PaneLayout) -> (f64, f64) {
        match layout {
            PaneLayout::Pane { .. } => (MINIMUM_PANE_LENGTH, MINIMUM_PANE_LENGTH),
            PaneLayout::Split {
                arrangement,
                first,
                second,
                ..
            } => {
                let (aw, ah) = Self::minimum_size(first);
                let (bw, bh) = Self::minimum_size(second);
                match arrangement {
                    PaneArrangement::Row => (aw + bw + DIVIDER_THICKNESS, ah.max(bh)),
                    PaneArrangement::Column => (aw.max(bw), ah + bh + DIVIDER_THICKNESS),
                }
            }
        }
    }

    fn resolve(&mut self, layout: &PaneLayout, frame: PaneFrame) {
        match layout {
            PaneLayout::Pane { pane } => {
                self.frames.insert(pane.clone(), frame);
            }
            PaneLayout::Split {
                id,
                arrangement,
                fraction,
                first,
                second,
            } => {
                let row = *arrangement == PaneArrangement::Row;
                let span = (if row { frame.width } else { frame.height }) - DIVIDER_THICKNESS;
                let (first_w, first_h) = Self::minimum_size(first);
                let (second_w, second_h) = Self::minimum_size(second);
                let a = if row { first_w } else { first_h };
                let b = if row { second_w } else { second_h };
                let leading = (span * fraction).min(span - b).max(a);
                let first_frame = PaneFrame {
                    x: frame.x,
                    y: frame.y,
                    width: if row { leading } else { frame.width },
                    height: if row { frame.height } else { leading },
                };
                let divider = PaneFrame {
                    x: frame.x + if row { leading } else { 0.0 },
                    y: frame.y + if row { 0.0 } else { leading },
                    width: if row { DIVIDER_THICKNESS } else { frame.width },
                    height: if row { frame.height } else { DIVIDER_THICKNESS },
                };
                let second_frame = PaneFrame {
                    x: if row {
                        divider.x + divider.width
                    } else {
                        frame.x
                    },
                    y: if row {
                        frame.y
                    } else {
                        divider.y + divider.height
                    },
                    width: if row { span - leading } else { frame.width },
                    height: if row { frame.height } else { span - leading },
                };
                self.splits.push(PaneSplitGeometry {
                    id: id.clone(),
                    arrangement: *arrangement,
                    frame: divider,
                    span,
                    leading_length: leading,
                    minimum_leading: a,
                    minimum_trailing: b,
                });
                self.resolve(first, first_frame);
                self.resolve(second, second_frame);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn pane(id: &str) -> ContentPane {
        ContentPane {
            id: PaneID::new(id),
            item_id: crate::model::SidebarItemID::new(format!("{id}_item")),
            width_mode: Default::default(),
            custom_width: None,
            share: None,
            extra: Default::default(),
        }
    }

    fn shared(id: &str, share: f64) -> ContentPane {
        ContentPane {
            share: Some(share),
            ..pane(id)
        }
    }

    #[test]
    fn the_wire_shape_matches_the_stored_tree() {
        let layout: PaneLayout = serde_json::from_value(json!({
            "kind": "split",
            "id": "split_a",
            "arrangement": "row",
            "fraction": 0.4,
            "first": {"kind": "pane", "paneID": {"rawValue": "p1"}},
            "second": {"kind": "split",
                "id": "split_b",
                "arrangement": "column",
                "fraction": 0.5,
                "first": {"kind": "pane", "paneID": {"rawValue": "p2"}},
                "second": {"kind": "pane", "paneID": {"rawValue": "p3"}}},
        }))
        .expect("valid tree");
        assert!(layout.is_valid());
        let ids: Vec<&str> = layout.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["p1", "p2", "p3"]);
        assert_eq!(layout.arrangement(), Some(PaneArrangement::Row));
        let round_trip = serde_json::to_value(&layout).expect("encodes");
        assert_eq!(round_trip["kind"], "split");
        assert_eq!(round_trip["first"]["paneID"]["rawValue"], "p1");
    }

    #[test]
    fn invalid_trees_are_refused() {
        let duplicate = PaneLayout::split(
            "s",
            PaneArrangement::Row,
            0.5,
            PaneLayout::leaf(PaneID::new("same")),
            PaneLayout::leaf(PaneID::new("same")),
        );
        assert!(!duplicate.is_valid());
        for fraction in [0.0, 1.0, f64::NAN, f64::INFINITY, -0.5] {
            let bad = PaneLayout::split(
                "s",
                PaneArrangement::Row,
                fraction,
                PaneLayout::leaf(PaneID::new("a")),
                PaneLayout::leaf(PaneID::new("b")),
            );
            assert!(!bad.is_valid(), "fraction {fraction} must be refused");
        }
        let mut deep = PaneLayout::leaf(PaneID::new("p0"));
        for index in 1..=(MAXIMUM_DEPTH + 1) {
            deep = PaneLayout::split(
                format!("s{index}"),
                PaneArrangement::Row,
                0.5,
                PaneLayout::leaf(PaneID::new(format!("p{index}"))),
                deep,
            );
        }
        assert!(!deep.is_valid());
    }

    #[test]
    fn a_flat_space_migrates_to_a_balanced_tree() {
        let panes = [pane("a"), pane("b"), pane("c")];
        let layout = PaneLayout::flat(&panes, PaneArrangement::Row).expect("flat layout");
        assert!(layout.is_valid());
        let ids: Vec<&str> = layout.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["a", "b", "c"]);
        // Three panes split once: the leading group is the first pane only.
        let PaneLayout::Split { id, fraction, .. } = &layout else {
            panic!("expected a split");
        };
        assert_eq!(id, "legacy_0_3");
        assert!((fraction - 1.0 / 3.0).abs() < 1e-9, "got {fraction}");
        assert_eq!(
            PaneLayout::flat(&[], PaneArrangement::Row),
            None,
            "no panes means no tree"
        );
    }

    #[test]
    fn shares_weight_the_flat_split() {
        let panes = [shared("a", 3.0), shared("b", 1.0)];
        let layout = PaneLayout::flat(&panes, PaneArrangement::Row).expect("flat layout");
        let PaneLayout::Split { fraction, .. } = layout else {
            panic!("expected a split");
        };
        assert!((fraction - 0.75).abs() < 1e-9, "3:1 reads as 0.75");
    }

    #[test]
    fn reconciliation_drops_gone_panes_and_places_new_ones() {
        let layout = PaneLayout::flat(&[pane("a"), pane("b")], PaneArrangement::Row).expect("flat");
        let kept = layout
            .reconciled(&[pane("a"), pane("c")], PaneArrangement::Row)
            .expect("reconciled");
        let ids: Vec<&str> = kept.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["a", "c"]);
        assert!(kept.is_valid());

        let shrunk = layout
            .reconciled(&[pane("b")], PaneArrangement::Row)
            .expect("reconciled");
        assert_eq!(shrunk, PaneLayout::leaf(PaneID::new("b")));

        assert_eq!(
            layout.removing(&PaneID::new("a")),
            Some(PaneLayout::leaf(PaneID::new("b")))
        );
        assert_eq!(
            layout.removing(&PaneID::new("b")),
            Some(PaneLayout::leaf(PaneID::new("a")))
        );
    }

    #[test]
    fn rotating_a_group_turns_only_that_split() {
        let layout = PaneLayout::split(
            "outer",
            PaneArrangement::Row,
            0.5,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::split(
                "inner",
                PaneArrangement::Column,
                0.5,
                PaneLayout::leaf(PaneID::new("b")),
                PaneLayout::leaf(PaneID::new("c")),
            ),
        );
        let rotated = layout.toggled_group(&PaneID::new("b")).expect("rotated");
        let PaneLayout::Split {
            arrangement: outer,
            second,
            ..
        } = &rotated
        else {
            panic!("expected a split");
        };
        assert_eq!(*outer, PaneArrangement::Row, "the outer group is untouched");
        let PaneLayout::Split {
            arrangement: inner, ..
        } = second.as_ref()
        else {
            panic!("expected the inner split");
        };
        assert_eq!(*inner, PaneArrangement::Row, "the inner split turned");
        assert!(rotated.is_valid());
        // A single pane has no group to rotate.
        assert_eq!(
            PaneLayout::leaf(PaneID::new("a")).toggled_group(&PaneID::new("a")),
            None
        );
    }

    #[test]
    fn splitting_beside_a_pane_keeps_the_rest_of_the_tree() {
        let layout = PaneLayout::flat(&[pane("a"), pane("b")], PaneArrangement::Row).expect("flat");
        let split = layout
            .inserting(
                &PaneID::new("b"),
                PaneID::new("c"),
                PaneArrangement::Column,
                false,
            )
            .expect("inserted");
        assert!(split.is_valid());
        let ids: Vec<&str> = split.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["a", "b", "c"]);
        assert_eq!(split.arrangement(), Some(PaneArrangement::Row));
        let leading = layout
            .inserting(
                &PaneID::new("a"),
                PaneID::new("c"),
                PaneArrangement::Row,
                true,
            )
            .expect("inserted leading");
        let ids: Vec<&str> = leading.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["c", "a", "b"]);
        assert_eq!(
            layout.inserting(
                &PaneID::new("missing"),
                PaneID::new("c"),
                PaneArrangement::Row,
                true
            ),
            None
        );
    }

    #[test]
    fn moving_a_pane_places_it_beside_its_target() {
        let layout = PaneLayout::flat(&[pane("a"), pane("b"), pane("c")], PaneArrangement::Row)
            .expect("flat");
        let moved = layout
            .moving(&PaneID::new("c"), &PaneID::new("a"), PaneDropPosition::Left)
            .expect("moved");
        let ids: Vec<&str> = moved.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["c", "a", "b"], "c lands left of a");
        assert!(moved.is_valid());
        assert_eq!(
            moved.pane_ids().len(),
            layout.pane_ids().len(),
            "moving never loses a pane"
        );

        let middle = layout
            .moving(
                &PaneID::new("a"),
                &PaneID::new("b"),
                PaneDropPosition::Center,
            )
            .expect("swapped");
        let ids: Vec<&str> = middle.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["b", "a", "c"], "the centre exchanges positions");

        assert_eq!(
            layout.moving(&PaneID::new("a"), &PaneID::new("a"), PaneDropPosition::Left),
            None
        );
        assert_eq!(
            layout.moving(
                &PaneID::new("a"),
                &PaneID::new("zz"),
                PaneDropPosition::Left
            ),
            None
        );
        let already = PaneLayout::split(
            "s",
            PaneArrangement::Row,
            0.5,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::leaf(PaneID::new("b")),
        );
        assert_eq!(
            already.moving(
                &PaneID::new("b"),
                &PaneID::new("a"),
                PaneDropPosition::Right
            ),
            None,
            "a move that changes nothing is not an edit"
        );
    }

    #[test]
    fn a_pane_reports_the_axis_of_its_group() {
        let layout = PaneLayout::split(
            "outer",
            PaneArrangement::Row,
            0.5,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::split(
                "inner",
                PaneArrangement::Column,
                0.5,
                PaneLayout::leaf(PaneID::new("b")),
                PaneLayout::leaf(PaneID::new("c")),
            ),
        );
        assert_eq!(
            layout.group_arrangement(&PaneID::new("a")),
            Some(PaneArrangement::Row)
        );
        assert_eq!(
            layout.group_arrangement(&PaneID::new("b")),
            Some(PaneArrangement::Column)
        );
        assert_eq!(layout.group_arrangement(&PaneID::new("zz")), None);
        assert_eq!(
            PaneLayout::leaf(PaneID::new("a")).group_arrangement(&PaneID::new("a")),
            None
        );
    }

    #[test]
    fn a_pane_knows_its_neighbours() {
        let layout = PaneLayout::flat(&[pane("a"), pane("b"), pane("c")], PaneArrangement::Row)
            .expect("flat");
        let order: Vec<&str> = layout.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(order, ["a", "b", "c"]);
        assert_eq!(
            layout.adjacent(&PaneID::new("b"), -1),
            Some(PaneID::new("a"))
        );
        assert_eq!(
            layout.adjacent(&PaneID::new("b"), 1),
            Some(PaneID::new("c"))
        );
        assert_eq!(layout.adjacent(&PaneID::new("a"), -1), None);
        assert_eq!(layout.adjacent(&PaneID::new("c"), 1), None);
        assert_eq!(layout.adjacent(&PaneID::new("zz"), 1), None);
    }

    #[test]
    fn equalizing_follows_leaf_counts_and_keeps_the_topology() {
        let layout = PaneLayout::split(
            "outer",
            PaneArrangement::Row,
            0.9,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::split(
                "inner",
                PaneArrangement::Column,
                0.2,
                PaneLayout::leaf(PaneID::new("b")),
                PaneLayout::leaf(PaneID::new("c")),
            ),
        );
        let even = layout.equalized().expect("equalized");
        let PaneLayout::Split {
            fraction: outer,
            second,
            ..
        } = &even
        else {
            panic!("expected a split");
        };
        assert!((outer - 1.0 / 3.0).abs() < 1e-9, "one of three panes leads");
        let PaneLayout::Split {
            fraction: inner, ..
        } = second.as_ref()
        else {
            panic!("expected the inner split");
        };
        assert!((inner - 0.5).abs() < 1e-9, "two of two in the group");
        assert!(even.is_valid());
        assert_eq!(
            even.equalized(),
            None,
            "an already even layout is not an edit"
        );
    }

    #[test]
    fn dragging_a_divider_moves_the_fraction_and_respects_minimums() {
        let layout = PaneLayout::split(
            "s",
            PaneArrangement::Row,
            0.5,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::leaf(PaneID::new("b")),
        );
        let geometry = PaneGeometry::new(&layout, (1_000.0, 600.0));
        let divider = &geometry.splits[0];
        let moved = divider.fraction_after(100.0).expect("moved");
        assert!(
            (moved - (497.0 + 100.0) / 994.0).abs() < 1e-9,
            "got {moved}"
        );
        // A sub-half-point drag changes nothing, so the stored ratio stays.
        assert_eq!(divider.fraction_after(0.2), None);
        // Dragging past the trailing minimum clamps instead of collapsing it.
        let clamped = divider.fraction_after(10_000.0).expect("clamped");
        assert!((clamped * 994.0 - (994.0 - MINIMUM_PANE_LENGTH)).abs() < 0.01);
        let resized = layout.resizing("s", moved).expect("resized");
        assert!(resized.is_valid());
        assert_eq!(layout.resizing("missing", 0.4), None);
        assert_eq!(
            layout.resizing("s", 0.5),
            None,
            "an unchanged ratio is not an edit"
        );
        assert_eq!(layout.resizing("s", 1.0), None);
    }

    #[test]
    fn geometry_splits_the_content_and_reserves_the_divider() {
        let layout = PaneLayout::split(
            "s",
            PaneArrangement::Row,
            0.5,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::leaf(PaneID::new("b")),
        );
        let geometry = PaneGeometry::new(&layout, (1_000.0, 600.0));
        let a = geometry.frames[&PaneID::new("a")];
        let b = geometry.frames[&PaneID::new("b")];
        assert_eq!(a.width, 497.0);
        assert_eq!(b.x, 503.0);
        assert_eq!(b.width, 497.0);
        assert_eq!(geometry.splits.len(), 1);
        assert_eq!(geometry.splits[0].frame.width, DIVIDER_THICKNESS);
    }

    #[test]
    fn geometry_never_shrinks_a_pane_below_its_minimum() {
        let layout = PaneLayout::split(
            "s",
            PaneArrangement::Column,
            0.9,
            PaneLayout::leaf(PaneID::new("a")),
            PaneLayout::leaf(PaneID::new("b")),
        );
        let geometry = PaneGeometry::new(&layout, (400.0, 200.0));
        assert_eq!(
            geometry.height,
            MINIMUM_PANE_LENGTH * 2.0 + DIVIDER_THICKNESS
        );
        let a = geometry.frames[&PaneID::new("a")];
        let b = geometry.frames[&PaneID::new("b")];
        assert!(a.height >= MINIMUM_PANE_LENGTH);
        assert!(b.height >= MINIMUM_PANE_LENGTH);
        assert!(a.height + b.height + DIVIDER_THICKNESS <= geometry.height + 0.001);
    }
}

#[cfg(test)]
mod space_tests {
    use super::*;
    use serde_json::json;

    fn space(value: serde_json::Value) -> crate::model::Space {
        serde_json::from_value(value).expect("space decodes")
    }

    fn pane_value(id: &str) -> serde_json::Value {
        json!({"id": {"rawValue": id}, "itemID": {"rawValue": format!("{id}_item")}})
    }

    fn space_value(
        content: Vec<serde_json::Value>,
        layout: Option<serde_json::Value>,
    ) -> serde_json::Value {
        let mut value = json!({
            "id": {"rawValue": "sp_1"},
            "title": "Space",
            "profileID": {"rawValue": "pf_1"},
            "content": content,
        });
        if let Some(layout) = layout {
            value["paneLayout"] = layout;
        }
        value
    }

    #[test]
    fn a_space_without_a_tree_reads_as_its_flat_arrangement() {
        let space = space(space_value(vec![pane_value("p1"), pane_value("p2")], None));
        let layout = space.effective_pane_layout().expect("flat layout");
        let ids: Vec<&str> = layout.pane_ids().iter().map(|id| id.as_str()).collect();
        assert_eq!(ids, ["p1", "p2"]);
        assert_eq!(layout.arrangement(), Some(PaneArrangement::Row));
    }

    #[test]
    fn a_tree_that_lost_a_pane_is_repaired_on_read() {
        let stale = json!({
            "kind": "split",
            "id": "s1",
            "arrangement": "row",
            "fraction": 0.5,
            "first": {"kind": "pane", "paneID": {"rawValue": "gone"}},
            "second": {"kind": "pane", "paneID": {"rawValue": "p2"}},
        });
        let space = space(space_value(vec![pane_value("p2")], Some(stale)));
        let layout = space.effective_pane_layout().expect("repaired layout");
        assert_eq!(layout, PaneLayout::leaf(PaneID::new("p2")));
    }

    #[test]
    fn a_malformed_tree_is_dropped_rather_than_failing_the_space() {
        let space = space(space_value(
            vec![pane_value("p1")],
            Some(json!({"kind": "nonsense"})),
        ));
        assert!(space.pane_layout.is_none());
        assert_eq!(
            space.effective_pane_layout(),
            Some(PaneLayout::leaf(PaneID::new("p1")))
        );
    }
}
