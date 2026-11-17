//! What fills the page slot.
//!
//! The page is a native CEF view, not a Rune element: the shell draws an empty
//! box and this module tells the engine where that box is. Keeping the slot, the
//! resize and the parking in one place means a surface that covers the page
//! (the component lab today, a drawer or a remote core later) cannot leave a
//! stale native rectangle painting over it.

use super::*;

/// The element key the native page is laid out in.
pub(super) const KEY: &str = "rust-native-page";

/// The slot for one pane's native CEF view.
///
/// Every pane reports its own rectangle, so a split shows two live pages
/// instead of one view stretched over both. The active pane also drives
/// `viewport`, which is what navigation and new browsers are sized to.
pub(super) fn pane_slot(item: SidebarItemID, active: bool) -> El {
    el().w_full()
        .h(0.0)
        .grow(1.0)
        .on_layout(move |state: &mut State, rect| {
            let frame = Rect {
                x: rect[0] as f64,
                y: rect[1] as f64,
                width: rect[2] as f64,
                height: rect[3] as f64,
            };
            state.pane_rects.insert(item.clone(), frame);
            if active {
                state.viewport = frame;
            }
            resize_all(state);
        })
}

/// Size every browser view to its pane's last rectangle.
fn resize_all(state: &State) {
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    for (item, id) in &state.browsers {
        if let Some(frame) = state.pane_rects.get(item) {
            let _ = runtime.resize(*id, *frame);
        }
    }
}

/// Move the native page off-screen while a full-window Rune surface covers it.
///
/// The view is a real child window, so leaving it in place paints a stale
/// rectangle over whatever the shell draws instead. `native_slot`'s `on_layout`
/// restores the real rectangle on the next frame after the cover closes.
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
    for id in state.browsers.values() {
        let _ = runtime.resize(*id, parked);
    }
}
