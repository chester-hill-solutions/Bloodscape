//! Native CEF Find state and the compact Rune Find row.
//!
//! The CEF owner supplies find requests/results. This module owns only the
//! active-query presentation, stale-result filtering, and shell focus policy.

use super::*;
use crab_cef::runtime::FindRequestId;

const FIND_ROW_HEIGHT: f64 = 42.0;
const FIND_QUERY_KEY: &str = "rust-find-query";

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub(super) enum ReturnFocus {
    Draft,
    Address,
    #[default]
    Page,
}

#[derive(Clone, Debug, Eq, PartialEq)]
enum DeferredFocus {
    Find,
    Page {
        item: SidebarItemID,
        browser: BrowserId,
        document_version: u64,
    },
}

#[derive(Clone, Debug)]
struct SearchTarget {
    item: SidebarItemID,
    browser: BrowserId,
    document_version: u64,
    request: FindRequestId,
}

pub(super) struct FindState {
    pub(super) query: TextEdit,
    pub(super) open: bool,
    status: String,
    target: Option<SearchTarget>,
    match_count: Option<i64>,
    active_ordinal: Option<i64>,
    final_update: bool,
    return_focus: ReturnFocus,
    deferred_focus: Option<DeferredFocus>,
    defer_focus_once: bool,
}

impl Default for FindState {
    fn default() -> Self {
        Self {
            query: TextEdit::default(),
            open: false,
            status: String::new(),
            target: None,
            match_count: None,
            active_ordinal: None,
            final_update: false,
            return_focus: ReturnFocus::Page,
            deferred_focus: None,
            defer_focus_once: false,
        }
    }
}

/// Open Find while recording which shell/page field should regain focus.
pub(super) fn open(state: &mut State, tx: &mut Tx) {
    if state.app.borrow().shutdown
        || state.ui.close_flow.window_closing()
        || state.ui.review.is_some()
    {
        return;
    }
    if !state.ui.find.open {
        state.ui.find.return_focus =
            return_focus_for(state.ui.draft.focused, state.ui.address.focused);
    }
    state.ui.find.open = true;
    state.ui.find.status.clear();
    state.ui.find.query.focused = true;
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = false;
    state.ui.chrome_focused = true;
    if state.ui.find.return_focus == ReturnFocus::Page && state.active_browser().is_some() {
        // Cmd-F can arrive inside the app poll, before Rune commits the Find
        // row. Reassert both physical and Rune focus on the following poll.
        state.ui.find.deferred_focus = Some(DeferredFocus::Find);
        state.ui.find.defer_focus_once = true;
    } else if let Some(browser) = state.active_browser() {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            let _ = runtime.focus(browser, false);
        }
    } else {
        state.ui.find.status = "Find is unavailable for this page.".into();
    }
    state
        .ui
        .find
        .query
        .set_selection(0, state.ui.find.query.text.len());
    tx.focus(FIND_QUERY_KEY, true);
    tx.wake_after(Duration::from_millis(1));
}

/// Stop the current native search and restore the exact shell/page focus owner.
pub(super) fn close(state: &mut State, tx: &mut Tx) {
    state.ui.find.deferred_focus = None;
    state.ui.find.defer_focus_once = false;
    if let Some(target) = state.ui.find.target.take() {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            let _ = runtime.stop_find(target.browser, true);
        }
    }
    state.ui.find.open = false;
    state.ui.find.query.focused = false;
    clear_result(state);
    state.ui.find.status.clear();

    match state.ui.find.return_focus {
        ReturnFocus::Draft => {
            state.ui.address.focused = false;
            state.ui.draft.focused = true;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = true;
            focus_shell_field(state, "rust-draft", tx);
        }
        ReturnFocus::Address => {
            state.ui.address.focused = true;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = true;
            focus_shell_field(state, "rust-address", tx);
        }
        ReturnFocus::Page => {
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = false;
            tx.blur();
            if let (Some(item), Some(browser)) = (state.active_id(), state.active_browser()) {
                let document_version = state
                    .engine
                    .borrow()
                    .as_ref()
                    .and_then(|runtime| runtime.browser_state(browser).ok())
                    .map(|snapshot| snapshot.document_version);
                if let Some(document_version) = document_version {
                    state.ui.find.deferred_focus = Some(DeferredFocus::Page {
                        item,
                        browser,
                        document_version,
                    });
                    state.ui.find.defer_focus_once = true;
                }
            }
        }
    }
    tx.wake_after(Duration::from_millis(1));
}

/// Close the Find row before showing another Rune overlay without restoring
/// focus to the page underneath that overlay.
pub(super) fn close_for_overlay(state: &mut State, tx: &mut Tx) {
    close(state, tx);
    state.ui.find.deferred_focus = None;
    state.ui.find.defer_focus_once = false;
}

fn focus_shell_field(state: &mut State, key: &str, tx: &mut Tx) {
    if let (Some(browser), Some(runtime)) =
        (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(browser, false);
    }
    tx.focus(key, true);
}

/// Consume Find-specific shortcuts before the consumer's general key handler.
pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !state.ui.find.open {
        return false;
    }
    if event.key == Key::Escape {
        close(state, tx);
        return true;
    }
    if event.key == Key::Enter {
        find_next(state, forward_for_shift(event.mods.shift));
        return true;
    }
    false
}

/// Record a real page click while the Find overlay remains open. Escape should
/// return to the newly selected page instead of a field that launched Find.
pub(super) fn page_focused(state: &mut State) {
    if state.ui.find.open {
        state.ui.find.deferred_focus = None;
        state.ui.find.defer_focus_once = false;
        state.ui.find.query.focused = false;
        state.ui.find.return_focus = ReturnFocus::Page;
    }
}

/// Poll native Find results and retarget the preserved query after tab/document changes.
/// All host calls and snapshots are copied out before mutating Rune state.
pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    if state.app.borrow().shutdown {
        return false;
    }
    let mut changed = false;
    if let Some(pending) = state.ui.find.deferred_focus.clone() {
        if state.ui.find.defer_focus_once {
            // open/close may run in the same application poll. Let Rune commit
            // the changed row before touching AppKit's first responder.
            state.ui.find.defer_focus_once = false;
            tx.wake_after(Duration::from_millis(1));
        } else {
            let accepted = match &pending {
                DeferredFocus::Find => {
                    state.ui.find.query.focused = true;
                    state.ui.address.focused = false;
                    state.ui.draft.focused = false;
                    state.ui.dialog_prompt.focused = false;
                    state.ui.chrome_focused = true;
                    tx.focus(FIND_QUERY_KEY, true);
                    state
                        .active_browser()
                        .and_then(|browser| {
                            state
                                .engine
                                .borrow_mut()
                                .as_mut()
                                .map(|runtime| runtime.focus(browser, false).is_ok())
                        })
                        .unwrap_or(false)
                }
                DeferredFocus::Page {
                    item,
                    browser,
                    document_version,
                } => {
                    let still_target = state.active_id().as_ref() == Some(item)
                        && state.active_browser() == Some(*browser);
                    if still_target {
                        state.engine.borrow_mut().as_mut().is_some_and(|runtime| {
                            runtime
                                .browser_state(*browser)
                                .ok()
                                .is_some_and(|snapshot| {
                                    snapshot.document_version == *document_version
                                })
                                && runtime.focus(*browser, true).is_ok()
                        })
                    } else {
                        false
                    }
                }
            };
            eprintln!("rust-find-focus-handoff target={pending:?} accepted={accepted}");
            state.ui.find.deferred_focus = None;
            changed = true;
        }
    }
    if !state.ui.find.open {
        return changed;
    }
    let active_item = state.active_id();
    let active_browser = state.active_browser();
    let observations = {
        let mut slot = state.engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        let results = runtime.take_find_results().unwrap_or_default();
        let version = active_browser
            .and_then(|browser| runtime.browser_state(browser).ok())
            .map(|snapshot| snapshot.document_version);
        (results, version)
    };
    let (results, active_version) = observations;

    let target_current = match (
        &state.ui.find.target,
        &active_item,
        active_browser,
        active_version,
    ) {
        (Some(target), Some(item), Some(browser), Some(version)) => {
            target.item == *item && target.browser == browser && target.document_version == version
        }
        _ => false,
    };
    if !target_current
        && !state.ui.find.query.text.is_empty()
        && (active_browser.is_some() || state.ui.find.target.is_some())
    {
        retarget_query(state);
        changed = true;
    }

    if let Some(target) = state.ui.find.target.as_ref() {
        for result in results {
            if !result_target_matches(
                &target.request,
                &target.browser,
                target.document_version,
                &target.item,
                &result.request_id,
                &result.browser_id,
                result.document_version,
                active_item.as_ref(),
                active_browser.as_ref(),
                active_version,
            ) {
                continue;
            }
            let count = i64::from(result.count);
            let ordinal = (result.active_ordinal > 0).then_some(i64::from(result.active_ordinal));
            changed |= state.ui.find.final_update != result.final_update
                || state.ui.find.match_count != Some(count)
                || state.ui.find.active_ordinal != ordinal;
            state.ui.find.final_update = result.final_update;
            state.ui.find.match_count = Some(count);
            state.ui.find.active_ordinal = ordinal;
            if result.final_update {
                state.ui.find.status.clear();
            }
        }
    }
    changed
}

fn retarget_query(state: &mut State) {
    if let Some(old) = state.ui.find.target.take() {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            let _ = runtime.stop_find(old.browser, true);
        }
    }
    clear_result(state);
    if state.ui.find.query.text.is_empty() {
        state.ui.find.status.clear();
        return;
    }
    start_query(state, true);
}

fn query_changed(state: &mut State) {
    if !state.ui.find.open {
        return;
    }
    retarget_query(state);
}

fn start_query(state: &mut State, forward: bool) {
    let Some(item) = state.active_id() else {
        state.ui.find.status = "Find is unavailable for this page.".into();
        return;
    };
    let Some(browser) = state.active_browser() else {
        state.ui.find.status = "Find is unavailable for this page.".into();
        return;
    };
    let query = state.ui.find.query.text.clone();
    let outcome = (|| {
        let mut slot = state.engine.borrow_mut();
        let runtime = slot.as_mut().ok_or(())?;
        let version = runtime
            .browser_state(browser)
            .map_err(|_| ())?
            .document_version;
        runtime
            .start_find(browser, &query, forward, false)
            .map(|request| (version, request))
            .map_err(|_| ())
    })();
    match outcome {
        Ok((document_version, request)) => {
            state.ui.find.target = Some(SearchTarget {
                item,
                browser,
                document_version,
                request,
            });
            state.ui.find.status = "Searching…".into();
        }
        Err(_) => state.ui.find.status = "Find is unavailable for this page.".into(),
    }
}

fn find_next(state: &mut State, forward: bool) {
    clear_result(state);
    if state.ui.find.query.text.is_empty() {
        retarget_query(state);
        state.ui.find.status = "Enter text to find in this page.".into();
        return;
    }
    let (Some(item), Some(browser)) = (state.active_id(), state.active_browser()) else {
        state.ui.find.status = "Find is unavailable for this page.".into();
        return;
    };
    let same_target = state.ui.find.target.as_ref().is_some_and(|target| {
        target.item == item
            && target.browser == browser
            && state
                .engine
                .borrow()
                .as_ref()
                .and_then(|runtime| runtime.browser_state(browser).ok())
                .is_some_and(|snapshot| target.document_version == snapshot.document_version)
    });
    let query = state.ui.find.query.text.clone();
    let version_and_target = (|| {
        let mut slot = state.engine.borrow_mut();
        let runtime = slot.as_mut().ok_or(())?;
        let version = runtime
            .browser_state(browser)
            .map_err(|_| ())?
            .document_version;
        if same_target {
            runtime
                .find_next(browser, forward)
                .map(|request| (version, request))
                .map_err(|_| ())
        } else {
            runtime
                .start_find(browser, &query, forward, false)
                .map(|request| (version, request))
                .map_err(|_| ())
        }
    })();
    match version_and_target {
        Ok((document_version, request)) => {
            state.ui.find.target = Some(SearchTarget {
                item,
                browser,
                document_version,
                request,
            });
            clear_result(state);
            state.ui.find.status = "Searching…".into();
        }
        Err(_) => state.ui.find.status = "Find is unavailable for this page.".into(),
    }
}

fn clear_result(state: &mut State) {
    state.ui.find.match_count = None;
    state.ui.find.active_ordinal = None;
    state.ui.find.final_update = false;
}

fn result_target_matches<R: Eq, B: Eq, I: Eq>(
    expected_request: &R,
    expected_browser: &B,
    expected_version: u64,
    expected_item: &I,
    actual_request: &R,
    actual_browser: &B,
    actual_version: u64,
    active_item: Option<&I>,
    active_browser: Option<&B>,
    active_version: Option<u64>,
) -> bool {
    expected_request == actual_request
        && expected_browser == actual_browser
        && expected_version == actual_version
        && active_item == Some(expected_item)
        && active_browser == Some(expected_browser)
        && active_version == Some(expected_version)
}

fn result_message(final_update: bool, count: Option<i64>, ordinal: Option<i64>) -> Option<String> {
    if !final_update {
        return None;
    }
    match count? {
        0 => Some("No matches found.".into()),
        count => match ordinal {
            Some(ordinal) if (1..=count).contains(&ordinal) => {
                Some(format!("Match {ordinal} of {count}."))
            }
            _ => Some(format!("Found {count} matches.")),
        },
    }
}

fn return_focus_for(draft_focused: bool, address_focused: bool) -> ReturnFocus {
    if draft_focused {
        ReturnFocus::Draft
    } else if address_focused {
        ReturnFocus::Address
    } else {
        ReturnFocus::Page
    }
}

fn forward_for_shift(shift: bool) -> bool {
    !shift
}

/// Return the exact height reserved above the CEF child while Find is visible.
pub(super) fn height(state: &State) -> f64 {
    if state.ui.find.open {
        FIND_ROW_HEIGHT
    } else {
        0.0
    }
}

/// Render Find inside the page column, above its native CEF viewport.
pub(super) fn view(state: &State) -> El {
    if !state.ui.find.open {
        return el();
    }
    let p = harbour::palette();
    let available = state.active_browser().is_some() && !state.ui.close_flow.window_closing();
    let result = result_message(
        state.ui.find.final_update,
        state.ui.find.match_count,
        state.ui.find.active_ordinal,
    )
    .or_else(|| (!state.ui.find.status.is_empty()).then(|| state.ui.find.status.clone()))
    .unwrap_or_default();
    let field = text_input(&state.ui.find.query, type_::BODY)
        .key(FIND_QUERY_KEY)
        .label("Find in page")
        .single_line()
        .w(0.0)
        .grow(1.0)
        .min_w(0.0)
        .h(34.0)
        .padding(8.0)
        .radius(5.0)
        .fill(p.page)
        .placeholder("Find in page", p.secondary)
        .on_edit(|s: &mut State| &mut s.ui.find.query)
        .on_input_change(|s: &mut State, _| query_changed(s))
        .on_submit(|s: &mut State, _tx: &mut Tx| find_next(s, true))
        .on_input_key(key);
    row()
        .key("rust-find-row")
        .w_full()
        .min_w(0.0)
        .h(height(state) as f32)
        .gap(6.0)
        .center_y()
        .fill(p.control)
        .child(field)
        .child(text(result).role("status").color(p.secondary))
        .child(
            button("rust-find-previous", "Previous", 76.0)
                .disabled(!available)
                .on_press(|s: &mut State| find_next(s, false)),
        )
        .child(
            button("rust-find-next", "Next", 58.0)
                .disabled(!available)
                .on_press(|s: &mut State| find_next(s, true)),
        )
        .child(
            button("rust-find-close", "Close", 60.0).on_press_tx(|s: &mut State, tx| close(s, tx)),
        )
}

fn button(key: &'static str, label: &'static str, width: f32) -> El {
    let p = harbour::palette();
    el().key(key)
        .role("button")
        .label(label)
        .focusable(true)
        .size(width, 34.0)
        .radius(5.0)
        .fill(p.control)
        .child(text(label).color(p.text))
}

#[cfg(test)]
mod tests {
    use super::{
        ReturnFocus, forward_for_shift, result_message, result_target_matches, return_focus_for,
    };

    #[test]
    fn result_messages_require_final_current_update() {
        assert_eq!(result_message(false, Some(4), Some(2)), None);
        assert_eq!(
            result_message(true, Some(0), None).as_deref(),
            Some("No matches found.")
        );
        assert_eq!(
            result_message(true, Some(4), Some(2)).as_deref(),
            Some("Match 2 of 4.")
        );
        assert_eq!(
            result_message(true, Some(4), None).as_deref(),
            Some("Found 4 matches.")
        );
    }

    #[test]
    fn result_is_rejected_when_request_tab_or_document_is_stale() {
        let matches = result_target_matches(
            &8,
            &3,
            12,
            &"si_a",
            &8,
            &3,
            12,
            Some(&"si_a"),
            Some(&3),
            Some(12),
        );
        assert!(matches);
        assert!(!result_target_matches(
            &8,
            &3,
            12,
            &"si_a",
            &7,
            &3,
            12,
            Some(&"si_a"),
            Some(&3),
            Some(12)
        ));
        assert!(!result_target_matches(
            &8,
            &3,
            12,
            &"si_a",
            &8,
            &3,
            12,
            Some(&"si_b"),
            Some(&3),
            Some(12)
        ));
        assert!(!result_target_matches(
            &8,
            &3,
            12,
            &"si_a",
            &8,
            &3,
            12,
            Some(&"si_a"),
            Some(&3),
            Some(13)
        ));
    }

    #[test]
    fn return_focus_and_return_direction_are_explicit() {
        assert_eq!(return_focus_for(true, false), ReturnFocus::Draft);
        assert_eq!(return_focus_for(false, true), ReturnFocus::Address);
        assert_eq!(return_focus_for(false, false), ReturnFocus::Page);
        assert!(forward_for_shift(false));
        assert!(!forward_for_shift(true));
    }
}
