//! Trusted IME composition for windowless pages.
//!
//! Rune has no per-element IME handler. What it offers is the path it documents
//! for "an editor the app draws itself": [`App::on_ime`] hears `Ime::Preedit`,
//! `Ime::Commit`, `Ime::Enabled` and `Ime::Disabled` while an
//! [`El::ime_cursor`] element is drawn and no focused `text_input` takes them.
//! A windowless CEF page is exactly that kind of editor, so this module routes
//! those app-level events to the pane's page instead of to a Rune field, and
//! keeps a caret element where CEF reports the composition so Rune places the
//! candidate window there.
//!
//! Nothing here goes through the omnibox, JavaScript, or a value-setting call:
//! the text reaches Blink as `ImeSetComposition`/`ImeCommitText`, which is the
//! same trusted path a platform input method uses. Composition text and every
//! offset are UTF-16, the unit CEF takes; [`crab_cef::osr::utf16_offset`] maps
//! Rune's byte offsets so an astral scalar is never split.
//!
//! The caret element is invisible on purpose. Its rect is the input method's
//! caret, not a pixel the page draws: CEF reports character bounds only while a
//! composition is open, so before the first report the caret sits at the last
//! press in the pane, which is where a person started typing.

use crab_cef::osr::{OsrImeRange, utf16_offset, utf16_units};
use crab_cef::runtime::CefRuntime;
use rune::Ime;

use super::*;

/// What one Rune IME event asks the focused page to do.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) enum Action {
    /// Replace the composition with `text` and put the caret at `selection`.
    Compose { text: String, selection: (u32, u32) },
    /// Insert `text` as committed text and end the composition.
    Commit(String),
    /// Drop the composition (an empty preedit or a cancelled input method).
    Cancel,
    /// Nothing for a page: the input method turning on or off, or empty text.
    Ignore,
}

/// Map one Rune IME event onto the CEF call that performs it.
pub(super) fn action(event: &Ime) -> Action {
    match event {
        Ime::Preedit(text, _) if text.is_empty() => Action::Cancel,
        Ime::Preedit(text, cursor) => Action::Compose {
            text: text.clone(),
            selection: selection(text, *cursor),
        },
        Ime::Commit(text) if text.is_empty() => Action::Ignore,
        Ime::Commit(text) => Action::Commit(text.clone()),
        Ime::Enabled | Ime::Disabled => Action::Ignore,
    }
}

/// A composition selection in UTF-16 code units.
///
/// Rune reports byte offsets into the preedit; CEF counts UTF-16 code units.
/// Without a cursor the composition ends after its last code unit.
fn selection(text: &str, cursor: Option<(usize, usize)>) -> (u32, u32) {
    let units = utf16_units(text);
    match cursor {
        Some((from, to)) => (
            utf16_offset(text, from).min(units),
            utf16_offset(text, to).min(units),
        ),
        None => (units, units),
    }
}

/// The composition range as a pane-local caret rect, in view DIP.
fn caret(range: &OsrImeRange) -> Option<[f32; 4]> {
    let rect = range.caret_rect()?;
    Some([
        rect.x as f32,
        rect.y as f32,
        rect.width as f32,
        rect.height as f32,
    ])
}

/// The input method's caret for the focused page, plus whether a composition
/// is open.
#[derive(Default)]
pub(super) struct ImeState {
    composing: bool,
    caret: Option<[f32; 4]>,
}

impl ImeState {
    /// The candidate-window anchor, in the pane's points.
    pub(super) fn caret(&self) -> Option<[f32; 4]> {
        self.caret
    }

    /// True while the page has an open composition.
    pub(super) fn composing(&self) -> bool {
        self.composing
    }

    /// Anchor the caret at a press before CEF has reported a range.
    pub(super) fn anchor(&mut self, x: f32, y: f32) {
        self.caret = Some([x, y, 1.0, 1.0]);
    }

    /// Follow a newer CEF range, keeping the last anchor when it reports none.
    fn follow(&mut self, caret: Option<[f32; 4]>) {
        if let Some(caret) = caret {
            self.caret = Some(caret);
        }
    }

    /// Forget the composition and the caret.
    pub(super) fn clear(&mut self) {
        self.composing = false;
        self.caret = None;
    }
}

/// `App::on_ime`: hand composition to the windowless page that owns focus.
///
/// Returns whether the page took the event, so Rune only treats the confirming
/// key as consumed when a page actually received the text. A windowed page
/// never takes this path: it has a native view and its own input method.
pub(super) fn app_ime(state: &mut State, event: &Ime, _tx: &mut Tx) -> bool {
    let Some(item) = state.ui.osr_focus.clone() else {
        return false;
    };
    if !state.ui.osr_surfaces.contains_key(&item) {
        return false;
    }
    let Some(browser) = state.ui.browsers.get(&item).copied() else {
        return false;
    };
    let action = action(event);
    let sent = {
        let mut slot = state.engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        match &action {
            Action::Compose { text, selection } => {
                runtime.osr_ime_set_composition(browser, text, selection.0, selection.1)
            }
            Action::Commit(text) => runtime.osr_ime_commit_text(browser, text),
            Action::Cancel => runtime.osr_ime_cancel_composition(browser),
            Action::Ignore => return false,
        }
    };
    if let Err(error) = sent {
        state.ui.notice = error.to_string();
        return false;
    }
    match action {
        Action::Compose { .. } => state.ui.osr_ime.composing = true,
        Action::Commit(_) | Action::Cancel => state.ui.osr_ime.composing = false,
        Action::Ignore => {}
    }
    true
}

/// Follow the newest composition range CEF reported for the focused page.
///
/// `OnImeCompositionRangeChanged` arrives during the CEF pump, so this runs
/// after it and the next frame's caret element is already in the reported
/// place. A pane without an off-screen surface is skipped: its native view has
/// its own input method.
pub(super) fn poll(state: &mut State, runtime: &CefRuntime) {
    let Some(item) = state.ui.osr_focus.clone() else {
        return;
    };
    if !state.ui.osr_surfaces.contains_key(&item) {
        return;
    }
    let Some(browser) = state.ui.browsers.get(&item).copied() else {
        return;
    };
    state
        .ui
        .osr_ime
        .follow(runtime.osr_ime_range(browser).as_ref().and_then(caret));
}

/// Drop the composition when a page loses focus.
///
/// Blink would otherwise keep marked text in the renderer after the shell moved
/// focus away, and a later keystroke could commit it into a page the person is
/// no longer looking at.
pub(super) fn release(runtime: &mut CefRuntime, ime: &mut ImeState, browser: BrowserId) {
    if ime.composing() {
        let _ = runtime.osr_ime_cancel_composition(browser);
    }
    ime.clear();
}

/// The invisible element that tells Rune where the input method's caret is.
///
/// `El::ime_cursor` is what turns the window's input method on while no
/// `text_input` has focus, and the element's drawn rect is the candidate-window
/// placement Rune hands to the platform. Fully transparent, and one point at
/// minimum so it always has a usable rect.
pub(super) fn caret_element(state: &State) -> El {
    let [x, y, width, height] = state.ui.osr_ime.caret().unwrap_or([0.0, 0.0, 1.0, 1.0]);
    el().absolute(x, y)
        .w(width.max(1.0))
        .h(height.max(1.0))
        .opacity(0.0)
        .ime_cursor()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_plain_preedit_composes_its_whole_text_with_the_caret_at_its_end() {
        assert_eq!(
            action(&Ime::Preedit("にほ".into(), None)),
            Action::Compose {
                text: "にほ".into(),
                selection: (2, 2),
            }
        );
    }

    #[test]
    fn a_preedit_selection_is_counted_in_utf16_units_not_bytes() {
        // Rune gives byte offsets: "a" (1) + "😀" (4 bytes, 2 units) + "b".
        let event = Ime::Preedit("a😀b".into(), Some((0, 5)));
        assert_eq!(
            action(&event),
            Action::Compose {
                text: "a😀b".into(),
                selection: (0, 3),
            }
        );
        // A byte offset inside the astral scalar rounds down to unit 1.
        assert_eq!(
            action(&Ime::Preedit("a😀b".into(), Some((3, 5)))),
            Action::Compose {
                text: "a😀b".into(),
                selection: (1, 3),
            }
        );
    }

    #[test]
    fn an_empty_preedit_cancels_and_an_empty_commit_is_ignored() {
        assert_eq!(action(&Ime::Preedit(String::new(), None)), Action::Cancel);
        assert_eq!(action(&Ime::Commit(String::new())), Action::Ignore);
        assert_eq!(action(&Ime::Enabled), Action::Ignore);
        assert_eq!(action(&Ime::Disabled), Action::Ignore);
    }

    #[test]
    fn a_commit_carries_astral_text_in_one_piece() {
        let committed = action(&Ime::Commit("café 你好 😀".into()));
        assert_eq!(committed, Action::Commit("café 你好 😀".into()));
        let Action::Commit(text) = committed else {
            panic!("a commit is one commit");
        };
        assert_eq!(utf16_units(&text), 4 + 1 + 2 + 1 + 2);
    }

    #[test]
    fn a_range_becomes_a_pane_local_caret_rect() {
        let range = OsrImeRange::new(
            (0, 2),
            vec![
                crab_cef::OsrRect::new(10, 20, 12, 18),
                crab_cef::OsrRect::new(22, 20, 12, 18),
            ],
        );
        assert_eq!(caret(&range), Some([10.0, 20.0, 24.0, 18.0]));
        assert_eq!(caret(&OsrImeRange::default()), None);
    }

    #[test]
    fn the_caret_keeps_the_last_anchor_until_a_range_arrives() {
        let mut ime = ImeState::default();
        assert_eq!(ime.caret(), None);
        assert!(!ime.composing());

        ime.anchor(120.0, 48.0);
        assert_eq!(ime.caret(), Some([120.0, 48.0, 1.0, 1.0]));

        ime.follow(None);
        assert_eq!(
            ime.caret(),
            Some([120.0, 48.0, 1.0, 1.0]),
            "no report must not move the candidate window"
        );

        ime.follow(Some([10.0, 20.0, 24.0, 18.0]));
        assert_eq!(ime.caret(), Some([10.0, 20.0, 24.0, 18.0]));

        ime.composing = true;
        ime.clear();
        assert_eq!(ime.caret(), None);
        assert!(!ime.composing());
    }
}
