//! Quiet page requests. Arrival only updates a badge; deliberate Review owns
//! focus changes, and every action captures the exact native request identity.
use super::*;
use crab_cef::runtime::{PageDialogDecision, PageDialogKind, PendingDialogId};

#[derive(Clone, Copy, Default)]
pub(super) enum ReturnFocus {
    Draft,
    Address,
    #[default]
    Page,
}

pub(super) struct Review {
    pub id: PendingDialogId,
    return_focus: ReturnFocus,
}

fn control_key(id: PendingDialogId, action: &str) -> String {
    format!("rust-dialog-{}-{action}", id.0)
}

fn button(id: PendingDialogId, action: &str, label: &str) -> El {
    let p = harbour::palette();
    el().key(control_key(id, action))
        .role("button")
        .label(label)
        .focusable(true)
        .w_full()
        .h(44.0)
        .min_h(44.0)
        .radius(5.0)
        .fill(p.control)
        .child(text(label).color(p.text))
}

fn kind_label(kind: &PageDialogKind) -> &'static str {
    match kind {
        PageDialogKind::Alert => "Page message",
        PageDialogKind::Confirm => "Page confirmation",
        PageDialogKind::Prompt => "Page text request",
        PageDialogKind::BeforeUnload { .. } => "Unsaved page changes",
    }
}

pub(super) fn refresh(state: &mut State, pending: Vec<PendingPageDialog>, tx: &mut Tx) -> bool {
    let changed = state.ui.pending_dialogs != pending;
    state.ui.pending_dialogs = pending;
    if state
        .ui
        .review
        .as_ref()
        .is_some_and(|review| !state.ui.pending_dialogs.iter().any(|p| p.id == review.id))
    {
        finish_review(state, tx);
        state.ui.notice = "Page request ended".into();
        return true;
    }
    changed
}

fn begin_review(state: &mut State, id: PendingDialogId, tx: &mut Tx) {
    if auth_flows::review_open(state) || native_flows::review_open(state) {
        return;
    }
    let Some(pending) = state
        .ui
        .pending_dialogs
        .iter()
        .find(|p| p.id == id)
        .cloned()
    else {
        return;
    };
    let return_focus = state.ui.last_chrome_edit;
    if state.active_browser() != Some(pending.browser_id) {
        let item = state
            .ui
            .browsers
            .iter()
            .find_map(|(item, browser)| (*browser == pending.browser_id).then(|| item.clone()));
        if let Some(item) = item {
            // Explicit Review may select a queued request in a concealed profile.
            if profiles::enabled(state) {
                if let Err(error) = profiles::select_for_review(state, &item, tx) {
                    state.ui.notice = error;
                    return;
                }
            }
            if let Err(error) = state.app.borrow_mut().document.select_item(
                &state.ui.window,
                &state.ui.space,
                &item,
            ) {
                state.ui.notice = error.to_string();
                return;
            }
            state.sync_browsers();
        }
    }
    state.ui.review = Some(Review { id, return_focus });
    state
        .ui
        .dialog_prompt
        .replace_text(&pending.default_prompt_text);
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = matches!(pending.kind, PageDialogKind::Prompt);
    state.ui.chrome_focused = true;
    // Review is an explicit request to work with this window. Reveal and
    // activate it before coordinating Rune/AppKit focus; arrival never does so.
    if let Some(window) = state.ui.shell.borrow().as_ref() {
        window.open();
    }
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        // A global close may have reached a formerly hidden tab. Review shows
        // exactly that page while keeping every other native view concealed.
        for browser in state.ui.browsers.values() {
            let _ = runtime.set_visible(*browser, *browser == pending.browser_id);
        }
        let _ = runtime.focus(pending.browser_id, false);
    }
    let action = match pending.kind {
        PageDialogKind::Alert => "continue",
        PageDialogKind::Confirm => "cancel",
        PageDialogKind::Prompt => "text",
        PageDialogKind::BeforeUnload { .. } => "stay",
    };
    tx.focus(control_key(id, action), true);
    tx.wake_after(Duration::from_millis(1));
}

fn finish_review(state: &mut State, tx: &mut Tx) {
    let Some(review) = state.ui.review.take() else {
        return;
    };
    state.ui.dialog_prompt.focused = false;
    match review.return_focus {
        ReturnFocus::Draft | ReturnFocus::Address => {
            let draft = matches!(review.return_focus, ReturnFocus::Draft);
            state.ui.draft.focused = draft;
            state.ui.address.focused = !draft;
            state.ui.chrome_focused = true;
            if let (Some(browser), Some(runtime)) =
                (state.active_browser(), state.engine.borrow_mut().as_mut())
            {
                let _ = runtime.focus(browser, false);
            }
            tx.focus(if draft { "rust-draft" } else { "rust-address" }, true);
        }
        ReturnFocus::Page => {
            state.ui.chrome_focused = false;
            tx.blur();
            if let (Some(browser), Some(runtime)) =
                (state.active_browser(), state.engine.borrow_mut().as_mut())
            {
                let _ = runtime.focus(browser, true);
            }
        }
    }
}

fn resolve(state: &mut State, id: PendingDialogId, decision: PageDialogDecision, tx: &mut Tx) {
    // A detached/stale AX control cannot answer a newer request.
    if state.ui.review.as_ref().map(|r| r.id) != Some(id) {
        return;
    }
    let Some(pending) = state
        .ui
        .pending_dialogs
        .iter()
        .find(|p| p.id == id)
        .cloned()
    else {
        return;
    };
    let stayed = matches!(decision, PageDialogDecision::Stay);
    let result = state
        .engine
        .borrow_mut()
        .as_mut()
        .map(|r| r.resolve_dialog(id, decision));
    match result {
        Some(Ok(())) => {
            if stayed {
                if let Some(item) = state.ui.browsers.iter().find_map(|(item, browser)| {
                    (*browser == pending.browser_id).then(|| item.clone())
                }) {
                    state.ui.close_flow.cancel(&item);
                }
                state.ui.notice = "Stayed on page · close cancelled".into();
                if let Some(window) = state.ui.shell.borrow().as_ref() {
                    window.show();
                }
            } else {
                state.ui.notice.clear();
            }
            state.ui.pending_dialogs.retain(|p| p.id != id);
            finish_review(state, tx);
        }
        Some(Err(error)) => state.ui.notice = error.to_string(),
        None => state.ui.notice = "Browser unavailable".into(),
    }
    tx.wake_after(Duration::from_millis(1));
}

pub(super) fn escape(state: &mut State, tx: &mut Tx) -> bool {
    let Some(id) = state.ui.review.as_ref().map(|r| r.id) else {
        return false;
    };
    let Some(pending) = state.ui.pending_dialogs.iter().find(|p| p.id == id) else {
        return false;
    };
    let decision = match pending.kind {
        PageDialogKind::Alert => PageDialogDecision::Acknowledge,
        PageDialogKind::BeforeUnload { .. } => PageDialogDecision::Stay,
        _ => PageDialogDecision::Dismiss,
    };
    resolve(state, id, decision, tx);
    true
}

pub(super) fn panel(state: &State) -> El {
    let p = harbour::palette();
    let pending = state
        .ui
        .review
        .as_ref()
        .and_then(|review| state.ui.pending_dialogs.iter().find(|d| d.id == review.id));
    let Some(pending) = pending else {
        let candidate = state
            .ui
            .pending_dialogs
            .iter()
            .find(|d| Some(d.browser_id) == state.active_browser())
            .or(state.ui.pending_dialogs.first());
        let Some(candidate) = candidate else {
            return el().h(0.0);
        };
        let id = candidate.id;
        return col()
            .key("rust-page-request-waiting")
            .w_full()
            .gap(8.0)
            .child(el().h(1.0).w_full().fill(p.line))
            .child(
                text(format!(
                    "Page response needed ({})",
                    state.ui.pending_dialogs.len()
                ))
                .role("status")
                .wrap()
                .color(p.text),
            )
            .child(
                text("Your draft stays here. Review when ready.")
                    .wrap()
                    .color(p.secondary),
            )
            .child(
                button(id, "review", "Review page request")
                    .on_press_tx(move |s, tx| begin_review(s, id, tx)),
            );
    };
    let id = pending.id;
    let mut panel = col()
        .key(control_key(id, "form"))
        .role("dialog")
        .label(kind_label(&pending.kind))
        .w_full()
        .h(0.0)
        .grow(1.0)
        .min_h(0.0)
        .gap(8.0)
        .scroll(rune::ScrollSpec {
            stick_bottom: false,
        })
        .child(el().h(1.0).w_full().fill(p.line))
        .child(text(kind_label(&pending.kind)).color(p.text))
        .child(text(&pending.origin).w_full().wrap().color(p.secondary))
        .child(text(&pending.message).w_full().wrap().color(p.text));
    match pending.kind {
        PageDialogKind::Alert => {
            panel = panel.child(
                button(id, "continue", "Continue")
                    .on_press_tx(move |s, tx| resolve(s, id, PageDialogDecision::Acknowledge, tx)),
            )
        }
        PageDialogKind::Confirm => {
            panel = panel
                .child(
                    button(id, "cancel", "Cancel")
                        .on_press_tx(move |s, tx| resolve(s, id, PageDialogDecision::Dismiss, tx)),
                )
                .child(
                    button(id, "accept", "Accept")
                        .on_press_tx(move |s, tx| resolve(s, id, PageDialogDecision::Accept, tx)),
                );
        }
        PageDialogKind::Prompt => {
            panel = panel
                .child(
                    text_input(&state.ui.dialog_prompt, type_::BODY)
                        .key(control_key(id, "text"))
                        .label("Page response text")
                        .single_line()
                        .w_full()
                        .h(44.0)
                        .padding(8.0)
                        .fill(p.control)
                        .on_edit(|s: &mut State| &mut s.ui.dialog_prompt)
                        .on_submit(move |s: &mut State, tx| {
                            resolve(
                                s,
                                id,
                                PageDialogDecision::SubmitPrompt(s.ui.dialog_prompt.text.clone()),
                                tx,
                            )
                        })
                        .on_input_key(super::key),
                )
                .child(
                    button(id, "cancel", "Cancel")
                        .on_press_tx(move |s, tx| resolve(s, id, PageDialogDecision::Dismiss, tx)),
                )
                .child(button(id, "submit", "Submit text").on_press_tx(
                    move |s: &mut State, tx| {
                        resolve(
                            s,
                            id,
                            PageDialogDecision::SubmitPrompt(s.ui.dialog_prompt.text.clone()),
                            tx,
                        )
                    },
                ));
        }
        PageDialogKind::BeforeUnload { .. } => {
            panel = panel
                .child(
                    text("Leaving may discard this page’s unsaved changes.")
                        .wrap()
                        .color(p.secondary),
                )
                .child(
                    button(id, "stay", "Stay on page")
                        .on_press_tx(move |s, tx| resolve(s, id, PageDialogDecision::Stay, tx)),
                )
                .child(
                    button(id, "leave", "Leave page")
                        .on_press_tx(move |s, tx| resolve(s, id, PageDialogDecision::Leave, tx)),
                );
        }
    }
    panel
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_review_control_cannot_answer_a_newer_request() {
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        let current = PendingDialogId(2);
        state.ui.review = Some(Review {
            id: current,
            return_focus: ReturnFocus::Draft,
        });
        state.ui.notice = "untouched".into();
        resolve(
            &mut state,
            PendingDialogId(1),
            PageDialogDecision::Leave,
            &mut Tx::default(),
        );
        assert_eq!(state.ui.review.as_ref().unwrap().id, current);
        assert_eq!(state.ui.notice, "untouched");
        assert_ne!(
            control_key(current, "leave"),
            control_key(PendingDialogId(1), "leave")
        );
    }
}
