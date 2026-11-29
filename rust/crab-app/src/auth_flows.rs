//! Deliberate, one-shot HTTP authentication review for the Rune preview.
//!
//! Credentials stay in secure Rune inputs and are sent directly to CEF. They
//! are not copied to the workspace, draft, status text, or logs.

use super::*;
use crab_cef::runtime::{AuthChallengeId, AuthResolution, PendingAuthChallenge};

#[derive(Clone)]
struct AuthReview {
    challenge: PendingAuthChallenge,
    return_focus: dialogs::ReturnFocus,
    return_item: Option<SidebarItemID>,
    return_browser: Option<BrowserId>,
    return_document_version: Option<u64>,
}

#[derive(Clone)]
enum DeferredFocus {
    Rune(String),
    Page {
        item: SidebarItemID,
        browser: BrowserId,
        document_version: u64,
    },
}

pub(super) struct AuthFlows {
    pending: Vec<PendingAuthChallenge>,
    review: Option<AuthReview>,
    username: TextEdit,
    password: TextEdit,
    notice: String,
    deferred_focus: Option<DeferredFocus>,
    defer_focus_once: bool,
}

impl Default for AuthFlows {
    fn default() -> Self {
        let mut password = TextEdit::default();
        password.set_secure(true);
        Self {
            pending: Vec::new(),
            review: None,
            username: TextEdit::default(),
            password,
            notice: String::new(),
            deferred_focus: None,
            defer_focus_once: false,
        }
    }
}

pub(super) fn review_open(state: &State) -> bool {
    state.ui.auth_flows.review.is_some()
}

pub(super) fn needs_response(state: &State, browser: BrowserId) -> bool {
    state
        .ui
        .auth_flows
        .pending
        .iter()
        .any(|challenge| challenge.browser_id == browser)
}

/// Arrival only adds a quiet badge. It never changes the active tab or focus.
pub(super) fn refresh(state: &mut State, tx: &mut Tx) -> bool {
    if state.app.borrow().shutdown {
        return false;
    }
    let pending = state
        .engine
        .borrow_mut()
        .as_mut()
        .and_then(|runtime| runtime.pending_auth_challenges().ok())
        .unwrap_or_default();
    let changed = state.ui.auth_flows.pending != pending;
    state.ui.auth_flows.pending = pending;

    let stale_review = state.ui.auth_flows.review.as_ref().is_some_and(|review| {
        !state
            .ui
            .auth_flows
            .pending
            .iter()
            .any(|challenge| challenge.id == review.challenge.id)
    });
    let mut changed = changed;
    if stale_review {
        let review = state.ui.auth_flows.review.take().expect("review checked");
        clear_credentials(state);
        state.ui.auth_flows.notice = "Sign-in request ended".into();
        let same_document = review.return_browser.is_some_and(|browser| {
            state.active_browser() == Some(browser)
                && state
                    .engine
                    .borrow()
                    .as_ref()
                    .and_then(|runtime| runtime.browser_state(browser).ok())
                    .is_some_and(|snapshot| {
                        Some(snapshot.document_version) == review.return_document_version
                    })
        });
        if same_document {
            restore_focus(state, review, tx);
        } else {
            state.ui.auth_flows.deferred_focus = None;
            state.ui.auth_flows.defer_focus_once = false;
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = false;
            state.sync_browsers();
            tx.blur();
        }
        changed = true;
    }

    if let Some(review) = state.ui.auth_flows.review.as_ref() {
        let key = controls(review.challenge.id)
            .iter()
            .any(|control| Some(control.key.as_str()) == tx.focused());
        if !key {
            let key = control_key(review.challenge.id, "cancel");
            tx.focus(key.clone(), true);
            state.ui.auth_flows.deferred_focus = Some(DeferredFocus::Rune(key));
            state.ui.auth_flows.defer_focus_once = true;
            changed = true;
        }
    }
    changed |= settle_deferred_focus(state, tx);
    changed
}

fn active_profile_challenges(state: &State) -> Vec<PendingAuthChallenge> {
    let Some(profile) = profiles::spec_for_space(state, &state.ui.space).ok() else {
        return Vec::new();
    };
    state
        .ui
        .auth_flows
        .pending
        .iter()
        .filter(|challenge| challenge.profile == profile)
        .cloned()
        .collect()
}

fn return_focus(state: &State) -> dialogs::ReturnFocus {
    if state.ui.draft.focused {
        dialogs::ReturnFocus::Draft
    } else if state.ui.address.focused {
        dialogs::ReturnFocus::Address
    } else {
        state.ui.last_chrome_edit
    }
}

fn begin_review(state: &mut State, id: AuthChallengeId, tx: &mut Tx) {
    if state.app.borrow().shutdown
        || state.ui.close_flow.window_closing()
        || state.ui.find.open
        || state.ui.review.is_some()
        || native_flows::review_open(state)
        || review_open(state)
    {
        return;
    }
    let Some(challenge) = state
        .ui
        .auth_flows
        .pending
        .iter()
        .find(|challenge| challenge.id == id)
        .cloned()
    else {
        return;
    };
    let Some(profile) = profiles::spec_for_space(state, &state.ui.space).ok() else {
        return;
    };
    if challenge.profile != profile {
        return;
    }
    let Some(item) = state
        .ui
        .browsers
        .iter()
        .find_map(|(item, browser)| (*browser == challenge.browser_id).then(|| item.clone()))
    else {
        state.ui.auth_flows.notice = "Requesting page is unavailable".into();
        return;
    };
    let prior_focus = return_focus(state);
    if state.active_id().as_ref() != Some(&item) {
        if let Err(error) =
            state
                .app
                .borrow_mut()
                .document
                .select_item(&state.ui.window, &state.ui.space, &item)
        {
            state.ui.auth_flows.notice = error.to_string();
            return;
        }
        state.sync_browsers();
    }
    let document_version = state
        .engine
        .borrow()
        .as_ref()
        .and_then(|runtime| runtime.browser_state(challenge.browser_id).ok())
        .map(|snapshot| snapshot.document_version);
    state.ui.auth_flows.review = Some(AuthReview {
        challenge,
        return_focus: prior_focus,
        return_item: state.active_id(),
        return_browser: state.active_browser(),
        return_document_version: document_version,
    });
    state.ui.auth_flows.notice.clear();
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = false;
    state.ui.auth_flows.username.focused = false;
    state.ui.auth_flows.password.focused = false;
    state.ui.chrome_focused = true;
    if let Some(window) = state.ui.shell.borrow().as_ref() {
        window.open();
    }
    state.sync_browsers();
    tx.focus(control_key(id, "cancel"), true);
    queue_rune_focus(state, control_key(id, "cancel"));
    tx.wake_after(Duration::from_millis(1));
}

fn cancel_challenge(state: &mut State, id: AuthChallengeId) -> bool {
    let result = state
        .engine
        .borrow_mut()
        .as_mut()
        .map(|runtime| runtime.resolve_auth_challenge(id, AuthResolution::Cancel));
    matches!(result, Some(Ok(())))
}

fn submit_credentials(state: &mut State, tx: &mut Tx) {
    let Some(review) = state.ui.auth_flows.review.clone() else {
        return;
    };
    let current = state
        .engine
        .borrow()
        .as_ref()
        .and_then(|runtime| runtime.browser_state(review.challenge.browser_id).ok())
        .is_some_and(|snapshot| {
            !snapshot.closed && snapshot.document_version == review.challenge.document_version
        });
    if !current {
        let _ = cancel_challenge(state, review.challenge.id);
        state.ui.auth_flows.notice = "Sign-in request ended".into();
        restore_focus(state, review, tx);
        return;
    }
    let username = state.ui.auth_flows.username.text.clone();
    let password = state.ui.auth_flows.password.text.clone();
    clear_credentials(state);
    let result = state.engine.borrow_mut().as_mut().map(|runtime| {
        runtime.resolve_auth_challenge(
            review.challenge.id,
            AuthResolution::Provide { username, password },
        )
    });
    match result {
        Some(Ok(())) => {
            state.ui.auth_flows.review = None;
            state.ui.auth_flows.notice.clear();
            restore_focus(state, review, tx);
        }
        _ => {
            state.ui.auth_flows.notice =
                "Sign-in could not be completed. Enter credentials again.".into();
            state.ui.auth_flows.username.focused = true;
            state.ui.auth_flows.password.focused = false;
            tx.focus(control_key(review.challenge.id, "username"), true);
        }
    }
}

fn cancel_from_panel(state: &mut State, tx: &mut Tx) {
    let Some(review) = state.ui.auth_flows.review.clone() else {
        return;
    };
    let _ = cancel_challenge(state, review.challenge.id);
    state.ui.auth_flows.review = None;
    state.ui.auth_flows.notice.clear();
    clear_credentials(state);
    restore_focus(state, review, tx);
}

/// Cancel auth first when the app is quitting. The caller continues its normal
/// close queue after this exact challenge has been answered.
pub(super) fn cancel_review(state: &mut State, tx: &mut Tx) {
    let Some(review) = state.ui.auth_flows.review.take() else {
        clear_credentials(state);
        return;
    };
    let _ = cancel_challenge(state, review.challenge.id);
    clear_credentials(state);
    state.ui.auth_flows.notice.clear();
    state.ui.auth_flows.deferred_focus = None;
    state.ui.auth_flows.defer_focus_once = false;
    state.ui.chrome_focused = false;
    state.sync_browsers();
    tx.blur();
}

/// A profile switch clears transient credentials and the active form while
/// leaving CEF's outstanding challenge queued for its owning profile.
pub(super) fn profile_changed(state: &mut State) {
    state.ui.auth_flows.review = None;
    clear_credentials(state);
    state.ui.auth_flows.deferred_focus = None;
    state.ui.auth_flows.defer_focus_once = false;
}

fn restore_focus(state: &mut State, review: AuthReview, tx: &mut Tx) {
    clear_credentials(state);
    state.ui.auth_flows.review = None;
    state.sync_browsers();
    match review.return_focus {
        dialogs::ReturnFocus::Draft => {
            state.ui.address.focused = false;
            state.ui.draft.focused = true;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = true;
            tx.focus("rust-draft", true);
            if let Some(browser) = state.active_browser() {
                if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                    let _ = runtime.focus(browser, false);
                }
            }
            queue_rune_focus(state, "rust-draft");
        }
        dialogs::ReturnFocus::Address => {
            state.ui.address.focused = true;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = true;
            tx.focus("rust-address", true);
            if let Some(browser) = state.active_browser() {
                if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                    let _ = runtime.focus(browser, false);
                }
            }
            queue_rune_focus(state, "rust-address");
        }
        dialogs::ReturnFocus::Page => {
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = false;
            tx.blur();
            if let (Some(item), Some(browser), Some(document_version)) = (
                review.return_item,
                review.return_browser,
                review.return_document_version,
            ) {
                state.ui.auth_flows.deferred_focus = Some(DeferredFocus::Page {
                    item,
                    browser,
                    document_version,
                });
                state.ui.auth_flows.defer_focus_once = true;
            }
        }
    }
    tx.wake_after(Duration::from_millis(1));
}

fn queue_rune_focus(state: &mut State, key: impl Into<String>) {
    state.ui.auth_flows.deferred_focus = Some(DeferredFocus::Rune(key.into()));
    state.ui.auth_flows.defer_focus_once = true;
}

fn settle_deferred_focus(state: &mut State, tx: &mut Tx) -> bool {
    let Some(focus) = state.ui.auth_flows.deferred_focus.clone() else {
        return false;
    };
    if state.ui.auth_flows.defer_focus_once {
        state.ui.auth_flows.defer_focus_once = false;
        tx.wake_after(Duration::from_millis(1));
        return false;
    }
    state.ui.auth_flows.deferred_focus = None;
    match focus {
        DeferredFocus::Rune(key) if review_open(state) => {
            if let Some(browser) = state.active_browser() {
                if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                    let _ = runtime.focus(browser, false);
                }
            }
            tx.focus(key, true);
        }
        DeferredFocus::Rune(key) => tx.focus(key, true),
        DeferredFocus::Page {
            item,
            browser,
            document_version,
        } => {
            let current = state.active_id().as_ref() == Some(&item)
                && state.active_browser() == Some(browser);
            let accepted = current
                && state.engine.borrow_mut().as_mut().is_some_and(|runtime| {
                    runtime
                        .browser_state(browser)
                        .ok()
                        .is_some_and(|snapshot| snapshot.document_version == document_version)
                        && runtime.focus(browser, true).is_ok()
                });
            eprintln!("rust-auth-focus-return target=page accepted={accepted}");
        }
    }
    true
}

fn clear_credentials(state: &mut State) {
    state.ui.auth_flows.username = TextEdit::default();
    let mut password = TextEdit::default();
    password.set_secure(true);
    state.ui.auth_flows.password = password;
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Action {
    Cancel,
    Submit,
    Input,
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct Control {
    key: String,
    action: Action,
}

fn controls(id: AuthChallengeId) -> Vec<Control> {
    vec![
        Control {
            key: control_key(id, "username"),
            action: Action::Input,
        },
        Control {
            key: control_key(id, "password"),
            action: Action::Input,
        },
        Control {
            key: control_key(id, "cancel"),
            action: Action::Cancel,
        },
        Control {
            key: control_key(id, "submit"),
            action: Action::Submit,
        },
    ]
}

fn control_key(id: AuthChallengeId, action: &str) -> String {
    format!("rust-auth-{}-{action}", id.0)
}

fn handle_key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    let Some(review) = state.ui.auth_flows.review.as_ref() else {
        return false;
    };
    if event.is_command('q') {
        cancel_review(state, tx);
        return false;
    }
    if event.mods.cmd || event.mods.ctrl || event.mods.alt || event.mods.logo {
        return false;
    }
    match &event.key {
        Key::Escape if !event.mods.shift => {
            if !tx.key_repeat() {
                cancel_from_panel(state, tx);
            }
            true
        }
        Key::Tab => {
            let controls = controls(review.challenge.id);
            let current = tx
                .focused()
                .and_then(|focused| controls.iter().position(|control| control.key == focused))
                .unwrap_or(0);
            let next = if event.mods.shift {
                if current == 0 {
                    controls.len() - 1
                } else {
                    current - 1
                }
            } else {
                (current + 1) % controls.len()
            };
            focus_control(state, &controls[next].key, tx);
            true
        }
        Key::Enter => activate_focused(state, review.challenge.id, tx),
        Key::Text(text) if text == " " => activate_space(state, review.challenge.id, tx),
        _ => false,
    }
}

fn activate_focused(state: &mut State, id: AuthChallengeId, tx: &mut Tx) -> bool {
    if tx.key_repeat() || tx.focused().is_none() {
        return true;
    }
    match tx.focused() {
        Some(key) if key == control_key(id, "cancel") => cancel_from_panel(state, tx),
        Some(key) if key == control_key(id, "submit") => submit_credentials(state, tx),
        _ => {}
    }
    true
}

fn activate_space(state: &mut State, id: AuthChallengeId, tx: &mut Tx) -> bool {
    if tx.key_repeat() {
        return true;
    }
    match tx.focused() {
        Some(key) if key == control_key(id, "cancel") => cancel_from_panel(state, tx),
        Some(key) if key == control_key(id, "submit") => submit_credentials(state, tx),
        _ => return false,
    }
    true
}

fn focus_control(state: &mut State, key: &str, tx: &mut Tx) {
    state.ui.auth_flows.username.focused = key.ends_with("-username");
    state.ui.auth_flows.password.focused = key.ends_with("-password");
    tx.focus(key.to_owned(), true);
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    handle_key(state, event, tx)
}

pub(super) fn panel(state: &State) -> El {
    let p = harbour::palette();
    if native_flows::review_open(state) || state.ui.review.is_some() || state.ui.find.open {
        return el().h(0.0);
    }
    if let Some(review) = state.ui.auth_flows.review.as_ref() {
        let challenge = &review.challenge;
        let origin = safe_metadata(&challenge.origin_url, 200);
        let host = safe_metadata(&challenge.host, 120);
        let realm = challenge
            .realm
            .as_deref()
            .map(|value| safe_metadata(value, 120))
            .filter(|value| !value.is_empty());
        let request_kind = if challenge.is_proxy {
            "Proxy sign-in request"
        } else {
            "Website sign-in request"
        };
        let mut content = col()
            .key("rust-auth-review")
            .role("dialog")
            .label(request_kind)
            .on_key(key)
            .w_full()
            .h(0.0)
            .grow(1.0)
            .min_h(0.0)
            .gap(7.0)
            .scroll(rune::ScrollSpec {
                stick_bottom: false,
            })
            .child(el().h(1.0).w_full().fill(p.line))
            .child(text(request_kind).role("status").color(p.text))
            .child(text(origin).w_full().wrap().color(p.secondary))
            .child(
                text(format!("{} · {}", host, challenge.port))
                    .w_full()
                    .wrap()
                    .color(p.secondary),
            );
        if let Some(realm) = realm {
            content = content.child(
                text(format!("Realm: {realm}"))
                    .w_full()
                    .wrap()
                    .color(p.secondary),
            );
        }
        if !state.ui.auth_flows.notice.is_empty() {
            content = content.child(
                text(&state.ui.auth_flows.notice)
                    .role("status")
                    .wrap()
                    .color(p.secondary),
            );
        }
        let id = challenge.id;
        let cancel_key = control_key(id, "cancel");
        let username_key = control_key(id, "username");
        let password_key = control_key(id, "password");
        let submit_key = control_key(id, "submit");
        let cancel = auth_button(cancel_key.clone(), "Cancel");
        let submit = auth_button(submit_key, "Sign in");
        return content
            .child(
                text_input(&state.ui.auth_flows.username, type_::BODY)
                    .key(username_key)
                    .label("Username")
                    .w_full()
                    .h(44.0)
                    .min_h(44.0)
                    .padding(8.0)
                    .radius(5.0)
                    .fill(p.page)
                    .placeholder("Username", p.secondary)
                    .single_line()
                    .on_edit(|state: &mut State| &mut state.ui.auth_flows.username),
            )
            .child(
                text_input(&state.ui.auth_flows.password, type_::BODY)
                    .key(password_key)
                    .label("Password")
                    .w_full()
                    .h(44.0)
                    .min_h(44.0)
                    .padding(8.0)
                    .radius(5.0)
                    .fill(p.page)
                    .placeholder("Password", p.secondary)
                    .single_line()
                    .secure()
                    .on_edit(|state: &mut State| &mut state.ui.auth_flows.password),
            )
            .child(cancel.on_press_tx(move |state: &mut State, tx| {
                if state
                    .ui
                    .auth_flows
                    .review
                    .as_ref()
                    .is_some_and(|review| review.challenge.id == id)
                {
                    cancel_from_panel(state, tx);
                }
            }))
            .child(submit.on_press_tx(move |state: &mut State, tx| {
                if state
                    .ui
                    .auth_flows
                    .review
                    .as_ref()
                    .is_some_and(|review| review.challenge.id == id)
                {
                    submit_credentials(state, tx);
                }
            }));
    }

    let challenges = active_profile_challenges(state);
    if challenges.is_empty() {
        return el().h(0.0);
    }
    let mut content = col()
        .key("rust-auth-pending")
        .w_full()
        .gap(7.0)
        .child(el().h(1.0).w_full().fill(p.line))
        .child(
            text(if challenges.len() == 1 {
                "Sign-in request"
            } else {
                "Sign-in requests"
            })
            .role("status")
            .color(p.text),
        );
    for challenge in challenges.into_iter().take(4) {
        let id = challenge.id;
        let kind = if challenge.is_proxy {
            "Proxy sign-in requested"
        } else {
            "Sign-in requested"
        };
        let origin = safe_metadata(&challenge.origin_url, 200);
        content = content
            .child(text(kind).color(p.text))
            .child(text(origin).w_full().wrap().color(p.secondary))
            .child(
                auth_button(control_key(id, "review"), "Review sign-in")
                    .on_press_tx(move |state: &mut State, tx| begin_review(state, id, tx)),
            );
    }
    content
}

fn auth_button(key: impl Into<String>, label: &'static str) -> El {
    let p = harbour::palette();
    el().key(key.into())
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

fn safe_metadata(value: &str, max_chars: usize) -> String {
    value
        .chars()
        .filter(|character| !character.is_control())
        .take(max_chars)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn auth_metadata_is_control_free_and_bounded() {
        assert_eq!(safe_metadata("host\nname", 20), "hostname");
        assert_eq!(safe_metadata("abcdef", 3), "abc");
    }

    #[test]
    fn secure_password_model_is_not_plaintext() {
        let flow = AuthFlows::default();
        assert!(flow.password.is_secure());
        assert!(flow.password.text.is_empty());
    }

    #[test]
    fn credential_models_are_replaced_when_review_ends() {
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        state.ui.auth_flows.username.replace_text("prior-user");
        state.ui.auth_flows.password.replace_text("prior-secret");
        clear_credentials(&mut state);
        assert!(state.ui.auth_flows.username.text.is_empty());
        assert!(state.ui.auth_flows.password.text.is_empty());
        assert!(state.ui.auth_flows.password.is_secure());
    }

    #[test]
    fn tab_order_matches_fields_then_cancel_then_sign_in() {
        let id = AuthChallengeId(42);
        let keys = controls(id)
            .into_iter()
            .map(|control| control.key)
            .collect::<Vec<_>>();
        assert_eq!(
            keys,
            [
                control_key(id, "username"),
                control_key(id, "password"),
                control_key(id, "cancel"),
                control_key(id, "submit"),
            ]
        );
    }
}
