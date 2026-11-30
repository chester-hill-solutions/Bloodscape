//! What fills the page slot.
//!
//! A page is either a native CEF child view or, when `CRAB_CEF_OSR` is on, a
//! Rune `NativeSurface` holding the BGRA frames a windowless browser paints.
//! Both report the pane's rectangle: the windowed path tells the engine where
//! its view goes, and the off-screen path gives the pane a node to draw the
//! newest frame in while keeping `viewport`/`pane_rects` truthful for layout,
//! navigation and the next slice's input routing. Keeping the slot, the resize
//! and the parking here means a surface that covers the page (the component lab
//! today, a drawer or a remote core later) cannot leave a stale native
//! rectangle painting over it.

use super::*;

/// The slot for one pane's page.
///
/// Every pane reports its own rectangle, so a split shows two live pages
/// instead of one view stretched over both. The active pane also drives
/// `viewport`, which is what navigation and new browsers are sized to. A pane
/// with an off-screen surface additionally draws that surface at one texel per
/// device pixel; its rectangle bookkeeping is identical to the windowed path.
pub(super) fn pane_slot(state: &State, item: SidebarItemID, active: bool) -> El {
    let layout_item = item.clone();
    let slot = el()
        .w_full()
        .h(0.0)
        .grow(1.0)
        .on_layout(move |state: &mut State, rect| {
            let frame = Rect {
                x: rect[0] as f64,
                y: rect[1] as f64,
                width: rect[2] as f64,
                height: rect[3] as f64,
            };
            state.ui.pane_rects.insert(layout_item.clone(), frame);
            if active {
                state.ui.viewport = frame;
            }
            resize_all(state);
        });
    match state.ui.osr_surfaces.get(&item) {
        Some(surface) => slot
            .native_surface(surface.surface(), rune::SurfaceFit::Fill)
            .surface_anchor(rune::Align::Start, rune::Align::Start)
            .surface_unscaled(true),
        None => slot,
    }
}

/// Size every native browser view to its pane's last rectangle.
fn resize_all(state: &State) {
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    for (item, id) in &state.ui.browsers {
        // An off-screen pane is sized by its CEF viewport at creation; this
        // slice does not resize it. A windowless browser has no native view, so
        // the call would only fail.
        if state.ui.osr_surfaces.contains_key(item) {
            continue;
        }
        if let Some(frame) = state.ui.pane_rects.get(item) {
            let _ = runtime.resize(*id, *frame);
        }
    }
}

/// Move the native page off-screen while a full-window Rune surface covers it.
///
/// The view is a real child window, so leaving it in place paints a stale
/// rectangle over whatever the shell draws instead. `pane_slot`'s `on_layout`
/// restores the real rectangle on the next frame after the cover closes.
/// Off-screen panes have no native view; not drawing their surface is enough.
pub(super) fn park(state: &State) {
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    let parked = Rect {
        x: -4_000.0,
        y: -4_000.0,
        width: 1.0,
        height: 1.0,
    };
    for (item, id) in &state.ui.browsers {
        if state.ui.osr_surfaces.contains_key(item) {
            continue;
        }
        let _ = runtime.resize(*id, parked);
    }
}
