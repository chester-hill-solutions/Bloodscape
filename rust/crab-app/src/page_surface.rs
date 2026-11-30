//! What fills the page slot.
//!
//! A page is either a native CEF child view or, when `CRAB_CEF_OSR` is on, a
//! Rune `NativeSurface` holding the BGRA frames a windowless browser paints.
//! Both report the pane's rectangle: the windowed path tells the engine where
//! its view goes, and the off-screen path gives the pane a node to draw the
//! newest frame in while keeping `viewport`/`pane_rects` truthful for layout,
//! navigation and input routing. Keeping the slot, the resize and the parking
//! here means a surface that covers the page (the component lab today, a drawer
//! or a remote core later) cannot leave a stale native rectangle painting over
//! it, and an off-screen pane that is covered cannot keep drawing a stale frame.
//!
//! Off-screen panes also route input. Rune lays the surface out in points and
//! draws it unscaled at one texel per device pixel, so a pointer in the pane's
//! layout points is already CEF's view DIP: no device scale is applied to
//! coordinates. Key events reach CEF only while this pane owns page focus, which
//! a press gives it and focusing Rune chrome takes away.

use super::*;
use crab_cef::{OsrKeyEvent, OsrKeyPhase, OsrMouseButton};

/// The element key that a pane's Rune focus is addressed by.
pub(super) fn page_key(item: &SidebarItemID) -> String {
    format!("rust-page-{}", item.as_str())
}

/// The slot for one pane's page.
///
/// Every pane reports its own rectangle, so a split shows two live pages
/// instead of one view stretched over both. The active pane also drives
/// `viewport`, which is what navigation and new browsers are sized to. A pane
/// with an off-screen surface additionally draws that surface at one texel per
/// device pixel; its rectangle bookkeeping is identical to the windowed path.
pub(super) fn pane_slot(state: &State, item: SidebarItemID, active: bool) -> El {
    let layout_item = item.clone();
    let mut slot = el()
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
            resize_osr_panes(state);
        });
    let Some(surface) = state.ui.osr_surfaces.get(&item) else {
        return slot;
    };
    // The cover closed and this pane draws again: its parked frame was
    // dropped, so ask CEF to paint even if the page is otherwise idle.
    if surface.unpark() {
        if let Some(browser) = state.ui.browsers.get(&item).copied() {
            if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                let _ = runtime.osr_invalidate(browser);
            }
        }
    }
    let move_item = item.clone();
    let drag_item = item.clone();
    let wheel_item = item.clone();
    let key_item = item.clone();
    let key_up_item = item.clone();
    if state.ui.osr_focus.as_ref() == Some(&item) {
        // The page owns the keyboard: draw the input method's caret where CEF
        // reported the composition, so Rune places the candidate window there.
        slot = slot.child(osr_ime::caret_element(state));
    }
    slot.key(page_key(&item))
        .focusable(true)
        .no_focus_ring()
        .native_surface(surface.surface(), rune::SurfaceFit::Fill)
        .surface_anchor(rune::Align::Start, rune::Align::Start)
        .surface_unscaled(true)
        .on_pointer_move_local(move |state: &mut State, point, _tx| {
            move_mouse(state, &move_item, point.x, point.y);
        })
        .on_drag(move |state: &mut State, drag, tx| {
            pointer_phase(state, &drag_item, drag, tx);
        })
        .on_wheel(move |state: &mut State, wheel, _tx| wheel_input(state, &wheel_item, wheel))
        .on_key(move |state: &mut State, event, _tx| {
            key_input(state, &key_item, event, OsrKeyPhase::Down)
        })
        .on_key_up(move |state: &mut State, event, _tx| {
            key_input(state, &key_up_item, event, OsrKeyPhase::Up)
        })
}

/// Whether this pane's page should take the key, rather than Rune chrome.
///
/// The page must own focus, and the primary shortcut chord (⌘ on macOS) stays
/// the shell's: ⌘L, ⌘T and ⌘W must not be typed into a page.
pub(super) fn routes_key(
    focus: Option<&SidebarItemID>,
    item: &SidebarItemID,
    event: &KeyEvent,
) -> bool {
    focus == Some(item) && !event.mods.cmd
}

/// Size every native browser view to its pane's last rectangle.
fn resize_all(state: &State) {
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    for (item, id) in &state.ui.browsers {
        // A windowless browser has no native view and is resized by
        // `resize_osr_panes` instead.
        if state.ui.osr_surfaces.contains_key(item) {
            continue;
        }
        if let Some(frame) = state.ui.pane_rects.get(item) {
            let _ = runtime.resize(*id, *frame);
        }
    }
}

/// The next viewport to send, or `None` when the pane still has that size.
///
/// Layout can run repeatedly while a window is dragged; the newest rectangle
/// wins and an unchanged one sends nothing, so CEF is not asked to repaint for
/// a size it already has. An invalid rectangle (a pane that has not been laid
/// out yet) is also `None`.
pub(super) fn resize_target(
    previous: Option<crab_cef::OsrViewport>,
    width: f64,
    height: f64,
    device_scale: f64,
) -> Option<crab_cef::OsrViewport> {
    let viewport = osr_surface::viewport_for(width, height, device_scale).ok()?;
    (previous != Some(viewport)).then_some(viewport)
}

/// Size every windowless browser to its pane's newest points, in view DIP.
fn resize_osr_panes(state: &mut State) {
    let device_scale = window_device_scale(state);
    let pending = state
        .ui
        .osr_surfaces
        .keys()
        .filter_map(|item| {
            let frame = state.ui.pane_rects.get(item)?;
            let browser = *state.ui.browsers.get(item)?;
            let viewport = resize_target(
                state.ui.osr_viewports.get(item).copied(),
                frame.width,
                frame.height,
                device_scale,
            )?;
            Some((item.clone(), browser, viewport))
        })
        .collect::<Vec<_>>();
    if pending.is_empty() {
        return;
    }
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    for (item, browser, viewport) in pending {
        if runtime.resize_osr(browser, viewport).is_ok() {
            state.ui.osr_viewports.insert(item, viewport);
        }
    }
}

/// A press, release or drag on the pane as CEF mouse input.
fn pointer_phase(state: &mut State, item: &SidebarItemID, drag: &rune::Drag, tx: &mut Tx) {
    let Some(browser) = state.ui.browsers.get(item).copied() else {
        return;
    };
    match drag.phase {
        rune::Phase::Down => {
            // A press on the page is the person asking to use this pane: it
            // becomes active and takes keyboard focus from the omnibox.
            focus_page(state, item, browser, tx);
            // Before CEF reports a composition range, the input method's caret
            // sits where the person pressed and started typing.
            state.ui.osr_ime.anchor(drag.x, drag.y);
            click(state, browser, drag, false);
        }
        rune::Phase::Up => click(state, browser, drag, true),
        // Movement arrives through `on_pointer_move_local`, including while a
        // button is held, so a drag move is not a second event.
        rune::Phase::Move => {}
    }
}

fn click(state: &mut State, browser: BrowserId, drag: &rune::Drag, mouse_up: bool) {
    // CEF describes the held button in the modifier bits on a press.
    let modifiers = if mouse_up {
        crab_cef::osr::modifiers::NONE
    } else {
        crab_cef::osr::modifiers::LEFT_BUTTON
    };
    let event = osr_input::mouse_event(drag.x, drag.y, modifiers);
    let click_count = i32::try_from(drag.clicks).unwrap_or(1);
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        let _ =
            runtime.osr_mouse_click(browser, event, OsrMouseButton::Left, mouse_up, click_count);
    }
}

fn move_mouse(state: &mut State, item: &SidebarItemID, x: f32, y: f32) {
    let Some(browser) = state.ui.browsers.get(item).copied() else {
        return;
    };
    let event = osr_input::mouse_event(x, y, 0);
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        let _ = runtime.osr_mouse_move(browser, event, false);
    }
}

fn wheel_input(state: &mut State, item: &SidebarItemID, wheel: rune::WheelEvent) -> bool {
    let delta_x = osr_input::dip(wheel.dx);
    let delta_y = osr_input::dip(wheel.dy);
    if delta_x == 0 && delta_y == 0 {
        return false;
    }
    let Some(browser) = state.ui.browsers.get(item).copied() else {
        return false;
    };
    let event = osr_input::mouse_event(wheel.x, wheel.y, osr_input::key_modifiers(wheel.mods));
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return false;
    };
    runtime
        .osr_mouse_wheel(browser, event, delta_x, delta_y)
        .is_ok()
}

/// One key down or up for the page, with the character event a press needs.
fn key_input(
    state: &mut State,
    item: &SidebarItemID,
    event: &KeyEvent,
    phase: OsrKeyPhase,
) -> bool {
    if !routes_key(state.ui.osr_focus.as_ref(), item, event) {
        return false;
    }
    let Some(browser) = state.ui.browsers.get(item).copied() else {
        return false;
    };
    let Some(key) = osr_input::key_event(event, phase) else {
        return false;
    };
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return false;
    };
    if runtime.osr_key(browser, phase, key).is_err() {
        return false;
    }
    if phase == OsrKeyPhase::Down {
        if let Some(character) = osr_input::text_character(event) {
            // CEF inserts text through KEYEVENT_CHAR; the raw key down only
            // carries key identity. One BMP character is OSR-3's scope.
            let typed = OsrKeyEvent { character, ..key };
            let _ = runtime.osr_key(browser, OsrKeyPhase::Char, typed);
        }
    }
    true
}

/// Make `item`'s page the focus owner, taking it from the omnibox or another pane.
pub(super) fn focus_page(state: &mut State, item: &SidebarItemID, browser: BrowserId, tx: &mut Tx) {
    if state.ui.osr_focus.as_ref() != Some(item) {
        if let Some(previous) = state.ui.osr_focus.replace(item.clone()) {
            if let Some(previous_browser) = state.ui.browsers.get(&previous).copied() {
                if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                    let _ = runtime.osr_focus(previous_browser, false);
                    osr_ime::release(runtime, &mut state.ui.osr_ime, previous_browser);
                }
            }
        }
    }
    tab_menu::settle(state, tx);
    omnibox::dismiss(state, tx);
    // A press in a split's other pane makes it the active tab, as a press in
    // the native page did through AppKit's first responder.
    if state.active_id().as_ref() != Some(item)
        && state
            .app
            .borrow_mut()
            .document
            .select_item(&state.ui.window, &state.ui.space, item)
            .is_ok()
    {
        clear_address_validation_error(state);
        let current = state
            .app
            .borrow()
            .document
            .current_url(&state.ui.window)
            .unwrap_or("about:blank")
            .to_owned();
        state.ui.address.replace_text(current);
    }
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = false;
    state.ui.find.query.focused = false;
    find_ui::page_focused(state);
    state.ui.chrome_focused = false;
    state.ui.last_chrome_edit = dialogs::ReturnFocus::Page;
    // `on_layout` only re-reports the active pane when a layout changes; a
    // click on another split pane may not, so make the viewport follow now.
    if let Some(frame) = state.ui.pane_rects.get(item).copied() {
        state.ui.viewport = frame;
    }
    // Keep Rune focus on the page element itself so keys reach `on_key`; a
    // `blur` would send them to the window handler instead.
    tx.focus(page_key(item), false);
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        let _ = runtime.osr_focus(browser, true);
    }
}

/// Move the native page off-screen while a full-window Rune surface covers it.
///
/// The view is a real child window, so leaving it in place paints a stale
/// rectangle over whatever the shell draws instead. `pane_slot`'s `on_layout`
/// restores the real rectangle on the next frame after the cover closes.
/// Off-screen panes have no native view; clearing their surface stops the last
/// painted frame from showing through an overlay.
pub(super) fn park(state: &State) {
    for surface in state.ui.osr_surfaces.values() {
        surface.park();
    }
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

#[cfg(test)]
mod tests {
    use super::*;
    use rune::Mods;

    fn item(id: &str) -> SidebarItemID {
        SidebarItemID::new(id)
    }

    #[test]
    fn a_pane_takes_keys_only_while_it_owns_page_focus() {
        let page = item("tab-page");
        let other = item("tab-other");
        let plain = KeyEvent {
            key: Key::Text("a".into()),
            mods: Mods::default(),
        };
        assert!(routes_key(Some(&page), &page, &plain));
        assert!(!routes_key(None, &page, &plain));
        assert!(!routes_key(Some(&other), &page, &plain));
    }

    #[test]
    fn shell_command_chords_stay_with_the_shell() {
        let page = item("tab-page");
        for key in [Key::Command('l'), Key::Command('t'), Key::Command('w')] {
            let event = KeyEvent {
                key,
                mods: Mods {
                    cmd: true,
                    ..Mods::default()
                },
            };
            assert!(!routes_key(Some(&page), &page, &event));
        }
    }

    #[test]
    fn a_pane_has_a_stable_focus_key() {
        assert_eq!(page_key(&item("tab-a")), "rust-page-tab-a");
    }

    #[test]
    fn resize_keeps_the_newest_viewport_and_skips_an_unchanged_one() {
        let first = crab_cef::OsrViewport::new(400, 300, 2.0).unwrap();
        assert_eq!(resize_target(Some(first), 400.0, 300.0, 2.0), None);

        let wider = crab_cef::OsrViewport::new(500, 300, 2.0).unwrap();
        assert_eq!(
            resize_target(Some(first), 500.4, 300.2, 2.0),
            Some(wider),
            "the newest rectangle wins and points round to DIP"
        );
        assert_eq!(
            resize_target(Some(first), 400.0, 300.0, 1.0),
            Some(crab_cef::OsrViewport::new(400, 300, 1.0).unwrap()),
            "a device-scale change is a new viewport"
        );
    }

    #[test]
    fn an_unlaid_pane_still_gets_a_non_empty_viewport() {
        assert_eq!(
            resize_target(None, 0.0, 0.0, 2.0),
            Some(crab_cef::OsrViewport::new(1, 1, 2.0).unwrap())
        );
        // A scale CEF cannot report leaves the current viewport alone.
        assert_eq!(resize_target(None, 400.0, 300.0, 0.0), None);
    }
}
