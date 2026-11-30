//! Off-screen CEF pages as Rune surfaces.
//!
//! One [`OsrSurface`] wraps the `rune::NativeSurface` a single pane draws: CEF
//! paints BGRA frames for a windowless browser, [`OsrSurface::push`] converts one
//! into a Rune plane, and the pane paints the newest frame it holds. Nothing
//! here touches CEF or the GPU, so the conversion and its geometry are testable
//! without a window.
//!
//! `CRAB_CEF_OSR` is the same switch `crab-cef` reads at initialize: `1` or
//! `true`, case-insensitive, surrounding whitespace ignored. Anything else,
//! including unset, keeps the windowed browser.

use crab_cef::{OsrError, OsrFrame, OsrViewport};
use rune::native_surface::{ByteFrame, Format};
use std::cell::Cell;

/// The off-screen switch, read from the process environment.
///
/// Not cached: this is consulted only when a pane is created and when a pump
/// drains frames, and a single `getenv` there is cheaper than keeping a second
/// copy of a value `crab-cef` already read at initialize.
pub fn requested() -> bool {
    flag(std::env::var("CRAB_CEF_OSR").ok().as_deref())
}

/// The truthy rule `crab-cef` applies: exactly `1` or `true`.
fn flag(value: Option<&str>) -> bool {
    value.is_some_and(|value| {
        let value = value.trim();
        value.eq_ignore_ascii_case("1") || value.eq_ignore_ascii_case("true")
    })
}

/// A windowless viewport for a pane laid out `width` x `height` points.
///
/// Pane rectangles are in Rune points and can be a fraction of a point, so they
/// are rounded; a pane that has not been laid out yet (or reports zero) still
/// needs a non-empty view, so the result is at least one point. Resizing is not
/// part of this slice: the viewport is fixed when the browser is created.
pub fn viewport_for(width: f64, height: f64, device_scale: f64) -> Result<OsrViewport, OsrError> {
    OsrViewport::new(dip(width), dip(height), device_scale)
}

/// Points to a positive whole number of view-DIP points.
fn dip(points: f64) -> i32 {
    if !points.is_finite() {
        return 1;
    }
    points.round().clamp(1.0, i32::MAX as f64) as i32
}

/// The Rune surface for one windowless pane, plus the frame ids it hands out.
pub struct OsrSurface {
    surface: rune::NativeSurface,
    next_frame_id: u64,
    /// Whether a frame is currently held, so a covered pane can be cleared and
    /// a test can see that it was.
    has_frame: Cell<bool>,
    /// Set while a full-window cover hides this pane, so its frame is dropped
    /// once rather than on every frame the cover is drawn.
    parked: Cell<bool>,
    /// Set once the pane has drawn a frame; the first draw is reported once.
    drawn: bool,
}

impl OsrSurface {
    pub fn new() -> Self {
        Self {
            surface: rune::NativeSurface::new(),
            next_frame_id: 1,
            has_frame: Cell::new(false),
            parked: Cell::new(false),
            drawn: false,
        }
    }

    /// Let a pushed frame wake this window, so the pane redraws without a poll.
    pub fn set_waker(&self, waker: rune::Waker) {
        self.surface.set_waker(waker);
    }

    /// The surface to draw inside the pane.
    pub fn surface(&self) -> &rune::NativeSurface {
        &self.surface
    }

    /// The pane's draw counts, the first time the renderer completed a draw.
    ///
    /// A pushed frame is only proof that CEF painted; a completed draw is proof
    /// that the pane, as an element in the Rune scene, consumed it. `None` until
    /// then and once the receipt has been taken, so a caller can log one line
    /// per pane without a per-frame log.
    pub fn first_draw(&mut self) -> Option<(u64, u64)> {
        if self.drawn {
            return None;
        }
        let counts = self.surface.counts();
        if counts.1 == 0 {
            return None;
        }
        self.drawn = true;
        Some(counts)
    }

    /// Hand CEF's newest frame to Rune and return the frame id it was given.
    ///
    /// Ids are monotonic per surface and only advance on a frame Rune accepts,
    /// so a rejected frame cannot make the next one look newer than it is. The
    /// frame is moved into the surface's plane — its BGRA buffer becomes the
    /// plane buffer rather than a copy — and Rune keeps one frame per surface,
    /// so nothing can mutate a frame the renderer is drawing.
    pub fn push(&mut self, frame: OsrFrame) -> Result<u64, String> {
        let id = self.next_frame_id;
        self.surface.push_bytes(byte_frame(frame), id)?;
        self.next_frame_id = id + 1;
        self.has_frame.set(true);
        Ok(id)
    }

    /// Drop the newest frame, leaving the pane blank.
    ///
    /// A parked pane under an overlay must not keep showing the page it last
    /// painted. Called from `page_surface::park`, which runs every frame the
    /// cover is up, so only the first call does anything. The next accepted
    /// frame draws normally and keeps its id order.
    pub fn park(&self) {
        if self.parked.replace(true) {
            return;
        }
        self.surface.clear();
        self.has_frame.set(false);
    }

    /// Leave the parked state, returning true when this call is the transition.
    ///
    /// The caller then asks CEF to invalidate the page: its last frame was
    /// dropped, and an idle page would otherwise leave the pane blank until it
    /// paints for another reason.
    pub fn unpark(&self) -> bool {
        self.parked.replace(false)
    }

    /// Whether a frame is currently held and drawable.
    #[cfg(test)]
    pub fn has_frame(&self) -> bool {
        self.has_frame.get()
    }
}

impl Default for OsrSurface {
    fn default() -> Self {
        Self::new()
    }
}

/// CEF's tightly packed BGRA frame as Rune's plane layout.
fn byte_frame(frame: OsrFrame) -> ByteFrame {
    let OsrFrame {
        width,
        height,
        bgra,
        ..
    } = frame;
    ByteFrame {
        width: width as u32,
        height: height as u32,
        format: Format::Bgra,
        color: Default::default(),
        planes: [bgra, Vec::new()],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn switch_accepts_only_the_truthy_spellings_cef_accepts() {
        for value in ["1", "true", "TRUE", "True", " true ", "1\n"] {
            assert!(flag(Some(value)), "{value:?} should enable off-screen");
        }
        for value in ["", "0", "false", "yes", "on", "2", "trueish", "  "] {
            assert!(!flag(Some(value)), "{value:?} should keep windowed");
        }
        assert!(!flag(None));
    }

    #[test]
    fn viewport_rounds_pane_points_and_keeps_a_non_empty_view() {
        let viewport = viewport_for(772.4, 786.6, 2.0).unwrap();
        assert_eq!(viewport.width, 772);
        assert_eq!(viewport.height, 787);
        assert_eq!(viewport.device_scale, 2.0);
        assert_eq!(viewport.pixel_width(), Ok(1544));
        assert_eq!(viewport.pixel_height(), Ok(1574));

        // A pane that has not been laid out yet still answers GetViewRect.
        assert_eq!(
            viewport_for(0.0, 0.0, 1.0).unwrap().view_rect(),
            (0, 0, 1, 1)
        );
        assert_eq!(
            viewport_for(f64::NAN, f64::INFINITY, 1.0)
                .unwrap()
                .view_rect(),
            (0, 0, 1, 1)
        );
    }

    #[test]
    fn viewport_rejects_a_scale_cef_cannot_report() {
        assert_eq!(
            viewport_for(800.0, 600.0, 0.0),
            Err(OsrError::InvalidDeviceScale(0.0))
        );
        assert_eq!(
            viewport_for(800.0, 600.0, 8.0),
            Err(OsrError::InvalidDeviceScale(8.0))
        );
    }

    #[test]
    fn a_frame_becomes_one_tightly_packed_bgra_plane() {
        let frame = OsrFrame::from_bgra(2, 3, &[0xAB; 2 * 3 * 4]).unwrap();
        let converted = byte_frame(frame);
        assert_eq!(converted.width, 2);
        assert_eq!(converted.height, 3);
        assert_eq!(converted.format, Format::Bgra);
        assert_eq!(converted.planes[0], vec![0xAB; 24]);
        assert!(converted.planes[1].is_empty());
    }

    #[test]
    fn push_hands_out_monotonic_frame_ids() {
        let mut surface = OsrSurface::new();
        let frame = OsrFrame::from_bgra(1, 1, &[1, 2, 3, 4]).unwrap();
        assert_eq!(surface.push(frame.clone()), Ok(1));
        assert_eq!(surface.push(frame.clone()), Ok(2));
        assert_eq!(surface.push(frame), Ok(3));
    }

    #[test]
    fn park_drops_the_frame_once_and_unpark_reports_the_transition() {
        let mut surface = OsrSurface::new();
        assert!(!surface.has_frame());
        assert!(!surface.parked.get());
        assert_eq!(
            surface.push(OsrFrame::from_bgra(1, 1, &[1, 2, 3, 4]).unwrap()),
            Ok(1)
        );
        assert!(surface.has_frame());
        surface.park();
        assert!(!surface.has_frame());
        assert!(surface.parked.get());
        // Repeated park calls (one per covered frame) do nothing further.
        surface.park();
        assert!(!surface.has_frame());
        assert!(surface.unpark());
        assert!(!surface.parked.get());
        assert!(!surface.unpark());
        // Clearing does not renumber frames: the next accepted frame is newer.
        assert_eq!(
            surface.push(OsrFrame::from_bgra(1, 1, &[5, 6, 7, 8]).unwrap()),
            Ok(2)
        );
        assert!(surface.has_frame());
    }

    #[test]
    fn a_pushed_frame_is_not_yet_a_draw_receipt() {
        let mut surface = OsrSurface::new();
        let frame = OsrFrame::from_bgra(1, 1, &[0; 4]).unwrap();
        assert_eq!(surface.push(frame), Ok(1));
        // Nothing drew the surface: pushing only fills its latest-wins slot.
        assert_eq!(surface.first_draw(), None);
    }

    #[test]
    fn a_rejected_frame_does_not_consume_a_frame_id() {
        let mut surface = OsrSurface::new();
        // Rune caps a surface at 16384 device pixels; CEF's frame is valid but
        // Rune's plane is not.
        let wide = OsrFrame::new(16_385, 1, 16_385 * 4, vec![0; 16_385 * 4]).unwrap();
        assert!(surface.push(wide).is_err());
        let frame = OsrFrame::from_bgra(1, 1, &[1, 2, 3, 4]).unwrap();
        assert_eq!(surface.push(frame), Ok(1));
    }
}
