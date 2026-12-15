//! Native permission review and download status controls for the Rune preview.

use super::*;
use crab_cef::downloads::{DownloadKey, DownloadPhase, DownloadSnapshot};
use crab_cef::runtime::{
    PendingPermission, PermissionDecision, PermissionKind, PermissionRequestId,
};

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) enum CloseIntent {
    Window,
    Tab(SidebarItemID),
}

#[derive(Clone, Debug, Eq, PartialEq)]
enum DeferredFocus {
    Rune {
        key: String,
    },
    Page {
        item: SidebarItemID,
        browser: BrowserId,
        document_version: u64,
    },
}

struct PermissionReview {
    request: PendingPermission,
    return_focus: dialogs::ReturnFocus,
}

struct CloseConfirmation {
    intent: CloseIntent,
    keys: Vec<DownloadKey>,
    names: Vec<String>,
    return_focus: dialogs::ReturnFocus,
}

enum Confirmation {
    Download {
        key: DownloadKey,
        name: String,
        return_focus: dialogs::ReturnFocus,
    },
    Close(CloseConfirmation),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum ModalAction {
    Permission(PermissionRequestId, PermissionDecision),
    Keep,
    Confirm,
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct ModalControl {
    key: String,
    action: ModalAction,
}

pub(super) struct NativeFlows {
    permissions: Vec<PendingPermission>,
    review: Option<PermissionReview>,
    downloads: Vec<DownloadSnapshot>,
    all_downloads: Vec<DownloadSnapshot>,
    visible_profile: Option<crab_cef::runtime::ProfileSpec>,
    download_error: Option<String>,
    download_order: Vec<DownloadKey>,
    /// Product ids for downloads seen in this process, keyed by the engine's
    /// per-process identity so a re-observed terminal row updates in place.
    download_ids: BTreeMap<(i32, u32), String>,
    confirmation: Option<Confirmation>,
    focus_index: usize,
    deferred_focus: Option<DeferredFocus>,
    defer_focus_once: bool,
    fake_media: bool,
}

impl Default for NativeFlows {
    fn default() -> Self {
        Self {
            permissions: Vec::new(),
            review: None,
            downloads: Vec::new(),
            all_downloads: Vec::new(),
            visible_profile: None,
            download_error: None,
            download_order: Vec::new(),
            download_ids: BTreeMap::new(),
            confirmation: None,
            focus_index: 0,
            deferred_focus: None,
            defer_focus_once: false,
            fake_media: std::env::var("CRAB_RUST_FAKE_MEDIA").as_deref() == Ok("1"),
        }
    }
}

pub(super) fn review_open(state: &State) -> bool {
    state.ui.native_flows.review.is_some() || state.ui.native_flows.confirmation.is_some()
}

/// Clear profile-local projections synchronously so the next rendered frame
/// cannot show the previous profile's permissions or file names.
pub(super) fn profile_changed(state: &mut State) {
    state.ui.native_flows.permissions.clear();
    state.ui.native_flows.downloads.clear();
    state.ui.native_flows.download_order.clear();
    state.ui.native_flows.visible_profile = None;
    state.ui.native_flows.review = None;
    state.ui.native_flows.confirmation = None;
    state.ui.native_flows.deferred_focus = None;
    state.ui.native_flows.defer_focus_once = false;
}

pub(super) fn needs_response(state: &State, browser: BrowserId) -> bool {
    state
        .ui
        .native_flows
        .permissions
        .iter()
        .any(|request| request.browser_id == browser)
}

pub(super) fn refresh(state: &mut State, tx: &mut Tx) -> bool {
    if state.app.borrow().shutdown {
        return false;
    }
    let profile = profiles::spec_for_space(state, &state.ui.space).ok();
    let (permissions, download_result) = {
        let mut slot = state.engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        let belongs = |browser| {
            profile.as_ref().is_some_and(|profile| {
                runtime.browser_profile(browser).ok().as_ref() == Some(profile)
            })
        };
        let permissions = runtime
            .pending_permissions()
            .unwrap_or_default()
            .into_iter()
            .filter(|request| belongs(request.browser_id))
            .collect::<Vec<_>>();
        let downloads = runtime.downloads().map(|all| {
            let visible = all
                .iter()
                .filter(|snapshot| belongs(BrowserId(snapshot.key.browser_id)))
                .cloned()
                .collect::<Vec<_>>();
            (all, visible)
        });
        (permissions, downloads)
    };
    let (all_downloads, downloads, download_error) = match download_result {
        Ok((all, visible)) => (all, visible, None),
        Err(error) => (Vec::new(), Vec::new(), Some(error.to_string())),
    };
    let profile_changed = state.ui.native_flows.visible_profile != profile;
    let mut changed = profile_changed
        || state.ui.native_flows.permissions != permissions
        || state.ui.native_flows.download_error != download_error
        || state.ui.native_flows.all_downloads.len() != all_downloads.len()
        || state
            .ui
            .native_flows
            .all_downloads
            .iter()
            .zip(&all_downloads)
            .any(|(old, new)| !download_snapshot_eq(old, new));
    let seen = all_downloads.clone();
    state.ui.native_flows.all_downloads = all_downloads;
    // Terminal downloads belong to the profile of the tab that started them.
    for snapshot in seen {
        if !snapshot.phase.is_terminal() {
            continue;
        }
        let Some((item, _)) = state
            .ui
            .browsers
            .iter()
            .find(|(_, browser)| browser.0 == snapshot.key.browser_id)
        else {
            continue;
        };
        let Ok(profile) = profiles::spec_for_item(state, item) else {
            continue;
        };
        let id = state
            .ui
            .native_flows
            .download_ids
            .entry((snapshot.key.browser_id, snapshot.key.download_id))
            .or_insert_with(|| {
                format!(
                    "dl_{}-{}",
                    snapshot.key.browser_id, snapshot.key.download_id
                )
            })
            .clone();
        if state
            .app
            .borrow_mut()
            .downloads
            .entries()
            .iter()
            .any(|row| row.id == id)
        {
            continue;
        }
        let (download_state, failure_reason) = match snapshot.phase {
            DownloadPhase::Complete => (crab_state::DownloadState::Completed, None),
            DownloadPhase::Canceled => (crab_state::DownloadState::Canceled, None),
            DownloadPhase::Interrupted { reason } => (
                crab_state::DownloadState::Failed,
                Some(interrupt_reason_copy(reason)),
            ),
            _ => continue,
        };
        let mut extra = serde_json::Map::new();
        if let Some(reason) = failure_reason {
            extra.insert("failureReason".into(), serde_json::Value::String(reason));
        }
        state
            .app
            .borrow_mut()
            .downloads
            .record(crab_state::Download {
                id,
                file_name: snapshot.name.clone(),
                source_url: None,
                destination: snapshot
                    .destination
                    .as_ref()
                    .map(|path| path.display().to_string()),
                received_bytes: snapshot.received_bytes.max(0) as u64,
                total_bytes: snapshot.total_bytes.unwrap_or_default().max(0) as u64,
                state: download_state,
                started_at: super::seconds_since_2001(),
                profile_id: Some(crab_state::EngineProfileID::new(profile.id.as_str())),
                extra,
            });
    }
    if profile_changed {
        state.ui.native_flows.downloads.clear();
        state.ui.native_flows.download_order.clear();
        state.ui.native_flows.review = None;
        state.ui.native_flows.confirmation = None;
        state.ui.native_flows.deferred_focus = None;
        state.ui.native_flows.defer_focus_once = false;
        state.ui.native_flows.visible_profile = profile;
    }
    state.ui.native_flows.download_error = download_error;
    state.ui.native_flows.permissions = permissions;

    // A deliberate JavaScript dialog Review takes priority over this panel.
    // Keep the native request pending so it can be reviewed afterward.
    if state.ui.review.is_some() || auth_flows::review_open(state) {
        if state.ui.native_flows.review.take().is_some() {
            state.ui.dialog_prompt.focused = false;
            state.ui.notice = "Permission review paused while a page request is open".into();
            changed = true;
        }
        if state.ui.native_flows.confirmation.take().is_some() {
            state.ui.notice = "Download confirmation paused while a page request is open".into();
            changed = true;
        }
    }

    for snapshot in downloads.into_iter().rev() {
        if !state
            .ui
            .native_flows
            .download_order
            .iter()
            .any(|key| key == &snapshot.key)
        {
            state
                .ui
                .native_flows
                .download_order
                .push(snapshot.key.clone());
            changed = true;
        }
        if let Some(existing) = state
            .ui
            .native_flows
            .downloads
            .iter_mut()
            .find(|item| item.key == snapshot.key)
        {
            if !download_snapshot_eq(existing, &snapshot) {
                *existing = snapshot;
                changed = true;
            }
        } else {
            state.ui.native_flows.downloads.push(snapshot);
            changed = true;
        }
    }

    let ended_review = state
        .ui
        .native_flows
        .review
        .as_ref()
        .filter(|review| {
            !state
                .ui
                .native_flows
                .permissions
                .iter()
                .any(|request| request.id == review.request.id)
        })
        .map(|review| {
            (
                review.return_focus,
                review.request.browser_id,
                review.request.document_version,
            )
        });
    if let Some((return_focus, browser, document_version)) = ended_review {
        let same_document = state.active_browser() == Some(browser)
            && state
                .engine
                .borrow()
                .as_ref()
                .and_then(|runtime| runtime.browser_state(browser).ok())
                .is_some_and(|snapshot| snapshot.document_version == document_version);
        if same_document {
            finish_permission_review(state, tx, return_focus);
            state.ui.notice = "Permission request ended".into();
        } else {
            state.ui.native_flows.review = None;
            state.ui.native_flows.deferred_focus = None;
            state.ui.native_flows.defer_focus_once = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = false;
            state.ui.notice = "Permission request ended after the page changed".into();
        }
        changed = true;
    }

    let controls = modal_controls(state);
    if !controls.is_empty() {
        let focused_is_current = tx
            .focused()
            .is_some_and(|focused| controls.iter().any(|control| control.key == focused));
        if !focused_is_current {
            state.ui.native_flows.focus_index =
                state.ui.native_flows.focus_index.min(controls.len() - 1);
            tx.focus(
                controls[state.ui.native_flows.focus_index].key.clone(),
                true,
            );
            changed = true;
        }
    }

    changed |= settle_deferred_focus(state, tx);
    changed
}

fn download_snapshot_eq(left: &DownloadSnapshot, right: &DownloadSnapshot) -> bool {
    left.key == right.key
        && left.name == right.name
        && left.received_bytes == right.received_bytes
        && left.total_bytes == right.total_bytes
        && left.destination == right.destination
        && left.phase == right.phase
        && left.cleanup_succeeded == right.cleanup_succeeded
        && left.error == right.error
}

fn capture_return_focus(state: &State) -> dialogs::ReturnFocus {
    if state.ui.draft.focused {
        dialogs::ReturnFocus::Draft
    } else if state.ui.address.focused {
        dialogs::ReturnFocus::Address
    } else {
        match state.ui.last_chrome_edit {
            dialogs::ReturnFocus::Draft => dialogs::ReturnFocus::Draft,
            dialogs::ReturnFocus::Address => dialogs::ReturnFocus::Address,
            dialogs::ReturnFocus::Page => dialogs::ReturnFocus::Page,
        }
    }
}

fn focus_confirmation(state: &mut State, key: &'static str, tx: &mut Tx) {
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = false;
    state.ui.chrome_focused = true;
    state.ui.native_flows.focus_index = 0;
    tx.focus(key, true);
    queue_rune_focus(state, key);
}

fn focus_key(state: &mut State, focus: dialogs::ReturnFocus, tx: &mut Tx) {
    match focus {
        dialogs::ReturnFocus::Draft => {
            state.ui.address.focused = false;
            state.ui.draft.focused = true;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = true;
            tx.focus("rust-draft", true);
            queue_rune_focus(state, "rust-draft");
        }
        dialogs::ReturnFocus::Address => {
            state.ui.address.focused = true;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = true;
            tx.focus("rust-address", true);
            queue_rune_focus(state, "rust-address");
        }
        dialogs::ReturnFocus::Page => {
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.dialog_prompt.focused = false;
            state.ui.chrome_focused = false;
            tx.blur();
            if let (Some(item), Some(browser)) = (state.active_id(), state.active_browser()) {
                let version = state
                    .engine
                    .borrow()
                    .as_ref()
                    .and_then(|runtime| runtime.browser_state(browser).ok())
                    .map(|snapshot| snapshot.document_version);
                if let Some(document_version) = version {
                    state.ui.native_flows.deferred_focus = Some(DeferredFocus::Page {
                        item,
                        browser,
                        document_version,
                    });
                    state.ui.native_flows.defer_focus_once = true;
                }
            }
        }
    }
}

fn queue_rune_focus(state: &mut State, key: impl Into<String>) {
    state.ui.native_flows.deferred_focus = Some(DeferredFocus::Rune { key: key.into() });
    state.ui.native_flows.defer_focus_once = true;
}

fn settle_deferred_focus(state: &mut State, tx: &mut Tx) -> bool {
    let Some(pending) = state.ui.native_flows.deferred_focus.clone() else {
        return false;
    };
    if state.ui.native_flows.defer_focus_once {
        state.ui.native_flows.defer_focus_once = false;
        tx.wake_after(Duration::from_millis(1));
        return false;
    }
    state.ui.native_flows.deferred_focus = None;
    let (target, accepted) = match pending {
        DeferredFocus::Rune { key } => {
            let accepted = state
                .active_browser()
                .and_then(|browser| {
                    state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .map(|runtime| runtime.focus(browser, false).is_ok())
                })
                .unwrap_or(false);
            tx.focus(key, true);
            ("rune", accepted)
        }
        DeferredFocus::Page {
            item,
            browser,
            document_version,
        } => {
            let still_current = state.active_id().as_ref() == Some(&item)
                && state.active_browser() == Some(browser);
            let accepted = still_current
                && state.engine.borrow_mut().as_mut().is_some_and(|runtime| {
                    runtime
                        .browser_state(browser)
                        .ok()
                        .is_some_and(|snapshot| snapshot.document_version == document_version)
                        && runtime.focus(browser, true).is_ok()
                });
            ("page", accepted)
        }
    };
    eprintln!("rust-native-flow-focus-return target={target} accepted={accepted}");
    true
}

fn open_permission_review(state: &mut State, id: PermissionRequestId, tx: &mut Tx) {
    if state.ui.find.open
        || state.ui.review.is_some()
        || auth_flows::review_open(state)
        || state.ui.native_flows.confirmation.is_some()
        || state.ui.close_flow.window_closing()
    {
        return;
    }
    let Some(request) = state
        .ui
        .native_flows
        .permissions
        .iter()
        .find(|request| request.id == id)
        .cloned()
    else {
        return;
    };
    let Some(item) = state
        .ui
        .browsers
        .iter()
        .find_map(|(item, browser)| (*browser == request.browser_id).then(|| item.clone()))
    else {
        state.ui.notice = "Requesting page is unavailable".into();
        return;
    };
    let return_focus = capture_return_focus(state);
    if state.active_id().as_ref() != Some(&item) {
        let _ =
            state
                .app
                .borrow_mut()
                .document
                .select_item(&state.ui.window, &state.ui.space, &item);
        state.sync_browsers();
    }
    state.ui.native_flows.review = Some(PermissionReview {
        request: request.clone(),
        return_focus,
    });
    state.ui.dialog_prompt.focused = false;
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.chrome_focused = true;
    state.ui.native_flows.focus_index = default_permission_control_index(request.kind);
    if let Some(window) = state.ui.shell.borrow().as_ref() {
        window.open();
    }
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        for browser in state.ui.browsers.values() {
            let _ = runtime.set_visible(*browser, *browser == request.browser_id);
        }
    }
    tx.focus(permission_control_key(id, "deny"), true);
    queue_rune_focus(state, permission_control_key(id, "deny"));
    tx.wake_after(Duration::from_millis(1));
}

fn permission_control_key(id: PermissionRequestId, action: &str) -> String {
    format!("rust-permission-{}-{action}", id.0)
}

fn modal_controls(state: &State) -> Vec<ModalControl> {
    if let Some(review) = state.ui.native_flows.review.as_ref() {
        return permission_controls(review.request.id, review.request.kind);
    }
    match state.ui.native_flows.confirmation.as_ref() {
        Some(Confirmation::Download { key, .. }) => download_controls(
            state
                .ui
                .native_flows
                .downloads
                .iter()
                .find(|snapshot| snapshot.key == *key)
                .is_some_and(active_download),
        ),
        Some(Confirmation::Close(_)) => download_controls(true),
        None => Vec::new(),
    }
}

fn download_controls(can_confirm: bool) -> Vec<ModalControl> {
    let mut controls = vec![ModalControl {
        key: "rust-download-cancel-keep".into(),
        action: ModalAction::Keep,
    }];
    if can_confirm {
        controls.push(ModalControl {
            key: "rust-download-cancel-confirm".into(),
            action: ModalAction::Confirm,
        });
    }
    controls
}

fn permission_controls(id: PermissionRequestId, kind: PermissionKind) -> Vec<ModalControl> {
    let mut controls = Vec::with_capacity(3);
    if kind != PermissionKind::Geolocation {
        controls.push(ModalControl {
            key: permission_control_key(id, "allow"),
            action: ModalAction::Permission(id, PermissionDecision::Allow),
        });
    }
    controls.push(ModalControl {
        key: permission_control_key(id, "deny"),
        action: ModalAction::Permission(id, PermissionDecision::Deny),
    });
    controls.push(ModalControl {
        key: permission_control_key(id, "dismiss"),
        action: ModalAction::Permission(id, PermissionDecision::Dismiss),
    });
    controls
}

fn next_control_index(current: usize, count: usize, backwards: bool) -> usize {
    if count == 0 {
        return 0;
    }
    if backwards {
        (current + count - 1) % count
    } else {
        (current + 1) % count
    }
}

fn control_for_focused_key<'a>(
    controls: &'a [ModalControl],
    focused: Option<&str>,
) -> Option<&'a ModalControl> {
    let focused = focused?;
    controls.iter().find(|control| control.key == focused)
}

fn default_permission_control_index(kind: PermissionKind) -> usize {
    if kind == PermissionKind::Geolocation {
        0
    } else {
        1
    }
}

fn permission_kind_label(kind: &PermissionKind) -> &'static str {
    match kind {
        PermissionKind::Geolocation => "Location",
        PermissionKind::Camera => "Camera",
        PermissionKind::Microphone => "Microphone",
        PermissionKind::CameraAndMicrophone => "Camera and microphone",
    }
}

fn resolve_permission(
    state: &mut State,
    id: PermissionRequestId,
    decision: PermissionDecision,
    tx: &mut Tx,
) {
    let Some(review) = state.ui.native_flows.review.as_ref() else {
        return;
    };
    if review.request.id != id
        || !state
            .ui
            .native_flows
            .permissions
            .iter()
            .any(|request| request.id == id)
    {
        return;
    }
    let result = state
        .engine
        .borrow_mut()
        .as_mut()
        .map(|runtime| runtime.resolve_permission(id, decision));
    match result {
        Some(Ok(())) => {
            let return_focus = state
                .ui
                .native_flows
                .review
                .take()
                .map(|review| review.return_focus)
                .unwrap_or(dialogs::ReturnFocus::Page);
            state
                .ui
                .native_flows
                .permissions
                .retain(|request| request.id != id);
            state.ui.notice.clear();
            focus_key(state, return_focus, tx);
        }
        Some(Err(error)) => state.ui.notice = error.to_string(),
        None => state.ui.notice = "Browser unavailable".into(),
    }
    tx.wake_after(Duration::from_millis(1));
}

fn finish_permission_review(state: &mut State, tx: &mut Tx, return_focus: dialogs::ReturnFocus) {
    state.ui.native_flows.review = None;
    state.ui.dialog_prompt.focused = false;
    focus_key(state, return_focus, tx);
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    let controls = modal_controls(state);
    if controls.is_empty() {
        return false;
    }
    if event.mods.cmd || event.mods.ctrl || event.mods.alt || event.mods.logo {
        return false;
    }
    match &event.key {
        Key::Escape if !event.mods.shift => {
            if tx.key_repeat() {
                return true;
            }
            if let Some(id) = state
                .ui
                .native_flows
                .review
                .as_ref()
                .map(|review| review.request.id)
            {
                resolve_permission(state, id, PermissionDecision::Dismiss, tx);
            } else {
                dismiss_confirmation(state, tx);
            }
            true
        }
        Key::Tab => {
            let current = tx
                .focused()
                .and_then(|focused| controls.iter().position(|control| control.key == focused))
                .unwrap_or_else(|| state.ui.native_flows.focus_index.min(controls.len() - 1));
            let next = next_control_index(current, controls.len(), event.mods.shift);
            state.ui.native_flows.focus_index = next;
            tx.focus(controls[next].key.clone(), true);
            true
        }
        Key::Enter => activate_focused_control(state, &controls, event, tx),
        Key::Text(text) if text == " " => activate_focused_control(state, &controls, event, tx),
        _ => false,
    }
}

fn activate_focused_control(
    state: &mut State,
    controls: &[ModalControl],
    event: &KeyEvent,
    tx: &mut Tx,
) -> bool {
    if event.mods.shift || tx.key_repeat() {
        return true;
    }
    let Some(control) = control_for_focused_key(&controls, tx.focused()) else {
        return true;
    };
    match control.action {
        ModalAction::Permission(id, decision) => resolve_permission(state, id, decision, tx),
        ModalAction::Keep => dismiss_confirmation(state, tx),
        ModalAction::Confirm => confirm_stop(state, tx),
    }
    true
}

fn active_download(snapshot: &DownloadSnapshot) -> bool {
    matches!(&snapshot.phase, DownloadPhase::InProgress { .. })
}

pub(super) fn guard_close(state: &mut State, intent: CloseIntent, tx: &mut Tx) -> bool {
    if let Some(confirmation) = state.ui.native_flows.confirmation.as_ref() {
        if let Confirmation::Close(current) = confirmation {
            if current.intent == intent {
                return true;
            }
        }
    }
    if state.ui.native_flows.review.is_some()
        || state.ui.review.is_some()
        || auth_flows::review_open(state)
    {
        state.ui.notice = "Finish the open request review before closing.".into();
        return true;
    }
    if state.ui.find.open {
        find_ui::close_for_overlay(state, tx);
    }
    let keys = state
        .ui
        .native_flows
        .all_downloads
        .iter()
        .filter(|download| {
            active_download(download) && intent_matches_download(state, &intent, download)
        })
        .map(|download| download.key.clone())
        .collect::<Vec<_>>();
    if keys.is_empty() {
        return false;
    }
    let names = keys
        .iter()
        .filter_map(|key| {
            state
                .ui
                .native_flows
                .all_downloads
                .iter()
                .find(|snapshot| snapshot.key == *key)
                .map(|snapshot| snapshot.name.clone())
        })
        .collect();
    let return_focus = capture_return_focus(state);
    state.ui.native_flows.confirmation = Some(Confirmation::Close(CloseConfirmation {
        intent,
        keys,
        names,
        return_focus,
    }));
    focus_confirmation(state, "rust-download-cancel-keep", tx);
    tx.wake_after(Duration::from_millis(1));
    true
}

fn intent_matches_download(
    state: &State,
    intent: &CloseIntent,
    snapshot: &DownloadSnapshot,
) -> bool {
    match intent {
        CloseIntent::Window => true,
        CloseIntent::Tab(item) => state
            .ui
            .browsers
            .get(item)
            .is_some_and(|browser| browser.0 == snapshot.key.browser_id),
    }
}

fn request_download_cancel(state: &mut State, key: &DownloadKey) -> bool {
    if !state
        .ui
        .native_flows
        .all_downloads
        .iter()
        .find(|snapshot| snapshot.key == *key)
        .is_some_and(active_download)
    {
        return false;
    }
    let result = state
        .engine
        .borrow_mut()
        .as_mut()
        .map(|runtime| runtime.cancel_download(key.clone()));
    match result {
        Some(Ok(())) => {
            let flows = &mut state.ui.native_flows;
            for snapshot in flows
                .all_downloads
                .iter_mut()
                .chain(flows.downloads.iter_mut())
                .filter(|snapshot| snapshot.key == *key)
            {
                if let DownloadPhase::InProgress { cancel_requested } = &mut snapshot.phase {
                    *cancel_requested = true;
                }
            }
            true
        }
        Some(Err(error)) => {
            state.ui.notice = error.to_string();
            false
        }
        None => {
            state.ui.notice = "Browser unavailable".into();
            false
        }
    }
}

fn begin_download_cancel(state: &mut State, key: DownloadKey, tx: &mut Tx) {
    if state.ui.native_flows.review.is_some()
        || state.ui.review.is_some()
        || auth_flows::review_open(state)
        || state.ui.find.open
    {
        state.ui.notice = "Finish the open review before stopping a download.".into();
        return;
    }
    let name = state
        .ui
        .native_flows
        .downloads
        .iter()
        .find(|snapshot| snapshot.key == key)
        .map(|snapshot| snapshot.name.clone())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "this download".into());
    let return_focus = capture_return_focus(state);
    state.ui.native_flows.confirmation = Some(Confirmation::Download {
        key,
        name,
        return_focus,
    });
    focus_confirmation(state, "rust-download-cancel-keep", tx);
    tx.wake_after(Duration::from_millis(1));
}

fn dismiss_confirmation(state: &mut State, tx: &mut Tx) {
    let confirmation = state.ui.native_flows.confirmation.take();
    match confirmation {
        Some(Confirmation::Close(close)) => focus_key(state, close.return_focus, tx),
        Some(Confirmation::Download { return_focus, .. }) => focus_key(state, return_focus, tx),
        None => {}
    }
}

fn confirm_stop(state: &mut State, tx: &mut Tx) {
    let Some(confirmation) = state.ui.native_flows.confirmation.take() else {
        return;
    };
    match confirmation {
        Confirmation::Download {
            key, return_focus, ..
        } => {
            let _ = request_download_cancel(state, &key);
            focus_key(state, return_focus, tx);
        }
        Confirmation::Close(close) => {
            for key in &close.keys {
                let _ = request_download_cancel(state, key);
            }
            state.ui.native_flows.deferred_focus = None;
            state.ui.native_flows.defer_focus_once = false;
            match &close.intent {
                CloseIntent::Window => super::request_close_confirmed(state, tx),
                CloseIntent::Tab(item) => super::close_tab_confirmed(state, item, tx),
            }
        }
    }
}

fn button(key: impl Into<String>, label: &str, enabled: bool) -> El {
    let p = harbour::palette();
    el().key(key)
        .role("button")
        .label(label)
        .focusable(true)
        .disabled(!enabled)
        .w_full()
        .h(44.0)
        .min_h(44.0)
        .radius(5.0)
        .fill(p.control)
        .child(text(label).color(p.text))
}

#[cfg(test)]
mod tests {
    use super::{
        ModalAction, control_for_focused_key, default_permission_control_index, download_controls,
        next_control_index, permission_controls,
    };
    use crab_cef::runtime::{PermissionDecision, PermissionKind, PermissionRequestId};

    #[test]
    fn permission_review_defaults_to_deny_and_tab_order_is_explicit() {
        let id = PermissionRequestId(17);
        let location = permission_controls(id, PermissionKind::Geolocation);
        assert_eq!(location.len(), 2);
        assert_eq!(
            location[default_permission_control_index(PermissionKind::Geolocation)].action,
            ModalAction::Permission(id, PermissionDecision::Deny)
        );
        assert_eq!(
            location[0].action,
            ModalAction::Permission(id, PermissionDecision::Deny)
        );
        assert_eq!(
            location[1].action,
            ModalAction::Permission(id, PermissionDecision::Dismiss)
        );

        let media = permission_controls(id, PermissionKind::CameraAndMicrophone);
        assert_eq!(media.len(), 3);
        assert_eq!(
            media[0].action,
            ModalAction::Permission(id, PermissionDecision::Allow)
        );
        assert_eq!(
            media[default_permission_control_index(PermissionKind::CameraAndMicrophone)].action,
            ModalAction::Permission(id, PermissionDecision::Deny)
        );
        assert_eq!(
            media[2].action,
            ModalAction::Permission(id, PermissionDecision::Dismiss)
        );
    }

    #[test]
    fn modal_tab_cycles_forward_and_backward_without_leaving_controls() {
        assert_eq!(next_control_index(0, 3, false), 1);
        assert_eq!(next_control_index(2, 3, false), 0);
        assert_eq!(next_control_index(0, 3, true), 2);
        assert_eq!(next_control_index(2, 3, true), 1);
        assert_eq!(next_control_index(0, 0, false), 0);
    }

    #[test]
    fn stale_cancel_confirmation_removes_stop_action_and_focus_never_defaults() {
        let active = download_controls(true);
        let finished = download_controls(false);
        assert_eq!(active.len(), 2);
        assert_eq!(finished.len(), 1);
        assert_eq!(
            active[1].action,
            ModalAction::Confirm,
            "the second control is an explicit stop action"
        );
        assert_eq!(finished[0].action, ModalAction::Keep);
        assert!(control_for_focused_key(&active, None).is_none());
        assert!(control_for_focused_key(&active, Some("outside-modal")).is_none());
    }
}

/// CEF's download interrupt reasons, in the person's words.
fn interrupt_reason_copy(reason: i32) -> String {
    match reason {
        1 => "the file could not be written",
        2 => "access to the file was denied",
        3 => "there is no disk space",
        4 => "the file name is too long",
        5 => "the file is too large",
        6 => "the file failed a virus scan",
        8 => "the file was blocked",
        12 => "the network failed",
        13 => "the network timed out",
        14 => "the network disconnected",
        15 => "the server went down",
        17 => "the server failed",
        20 => "the server refused the request",
        22 => "the server forbade the download",
        23 => "the server was unreachable",
        26 => "it was cancelled",
        27 => "the browser shut down",
        28 => "the browser crashed",
        _ => "the download was interrupted",
    }
    .to_owned()
}

fn download_status(snapshot: &DownloadSnapshot) -> String {
    let bytes = match snapshot.total_bytes.filter(|total| *total > 0) {
        Some(total) => format!("{} of {total} bytes", snapshot.received_bytes),
        None => format!("{} bytes; total unknown", snapshot.received_bytes),
    };
    match &snapshot.phase {
        DownloadPhase::InProgress {
            cancel_requested: true,
        } => format!("Cancellation requested · {bytes}"),
        DownloadPhase::InProgress {
            cancel_requested: false,
        } => format!("Downloading · {bytes}"),
        DownloadPhase::Complete if snapshot.destination.is_none() => {
            "Download finished · file unavailable".into()
        }
        DownloadPhase::Complete => "Download complete".into(),
        DownloadPhase::Canceled | DownloadPhase::Interrupted { .. } => {
            let outcome = if matches!(snapshot.phase, DownloadPhase::Canceled) {
                "Download canceled"
            } else {
                "Download interrupted"
            };
            match snapshot.cleanup_succeeded {
                Some(true) => format!("{outcome} · partial file removed"),
                Some(false) => format!("{outcome} · partial file could not be removed"),
                None => outcome.into(),
            }
        }
        DownloadPhase::ClosedUnconfirmed => "Browser closed before completion was confirmed".into(),
    }
}

pub(super) fn panel(state: &State) -> El {
    if state.ui.review.is_some() || state.ui.find.open || auth_flows::review_open(state) {
        return el().h(0.0);
    }
    let mut panel = col().key("rust-native-flows").w_full().gap(8.0);
    if let Some(error) = &state.ui.native_flows.download_error {
        panel = panel.child(
            text(format!(
                "Downloads unavailable: {error}. Restart CrabScape to try again."
            ))
            .role("status")
            .w_full()
            .wrap()
            .color(harbour::palette().secondary),
        );
    }
    if let Some(confirmation) = state.ui.native_flows.confirmation.as_ref() {
        let (title, helper, keep_label, stop_label, stop_enabled) = match confirmation {
            Confirmation::Download { key, name, .. } => {
                let current = state
                    .ui
                    .native_flows
                    .downloads
                    .iter()
                    .find(|snapshot| snapshot.key == *key);
                if current.is_some_and(active_download) {
                    (
                        format!("Stop {name}?"),
                        format!("Stopping {name} may discard its incomplete file."),
                        "Keep downloading".to_owned(),
                        "Stop download".to_owned(),
                        true,
                    )
                } else {
                    (
                        format!("{name} is no longer active."),
                        current.map(download_status).unwrap_or_else(|| {
                            "No current status is available for this download.".into()
                        }),
                        "Return".to_owned(),
                        "Stop download".to_owned(),
                        false,
                    )
                }
            }
            Confirmation::Close(close) => {
                let active_count = close
                    .keys
                    .iter()
                    .filter(|key| {
                        state
                            .ui
                            .native_flows
                            .all_downloads
                            .iter()
                            .find(|snapshot| snapshot.key == **key)
                            .is_some_and(active_download)
                    })
                    .count();
                let (title, helper, stop_label) = if active_count == 0 {
                    let statuses = close
                        .keys
                        .iter()
                        .filter_map(|key| {
                            state
                                .ui
                                .native_flows
                                .all_downloads
                                .iter()
                                .find(|snapshot| snapshot.key == *key)
                        })
                        .take(3)
                        .map(|snapshot| format!("{}: {}", snapshot.name, download_status(snapshot)))
                        .collect::<Vec<_>>();
                    (
                        "No listed downloads remain active.",
                        if statuses.is_empty() {
                            "No current status is available for the captured downloads.".into()
                        } else {
                            statuses.join(" · ")
                        },
                        "Close now",
                    )
                } else {
                    match &close.intent {
                        CloseIntent::Window => (
                            "Downloads are still in progress.",
                            "Closing the window may leave incomplete files.".to_owned(),
                            "Stop downloads and close",
                        ),
                        CloseIntent::Tab(_) => (
                            "Downloads are still in progress.",
                            "Closing this tab may leave incomplete files.".to_owned(),
                            "Stop downloads and close",
                        ),
                    }
                };
                let names = close
                    .names
                    .iter()
                    .filter(|name| !name.is_empty())
                    .take(3)
                    .cloned()
                    .collect::<Vec<_>>();
                let extra = close.names.len().saturating_sub(names.len());
                let helper = if names.is_empty() {
                    helper.to_owned()
                } else if extra == 0 {
                    format!("{helper} {}", names.join(", "))
                } else {
                    format!("{helper} {}, and {extra} more", names.join(", "))
                };
                (
                    title.to_owned(),
                    helper,
                    "Keep downloading".to_owned(),
                    stop_label.to_owned(),
                    true,
                )
            }
        };
        return panel
            .role("dialog")
            .label(title.clone())
            .on_key(key)
            .child(text(title).role("status").color(harbour::palette().text))
            .child(text(helper).wrap().color(harbour::palette().secondary))
            .child(
                button("rust-download-cancel-keep", &keep_label, true)
                    .on_press_tx(|state: &mut State, tx| dismiss_confirmation(state, tx)),
            )
            .child(
                button("rust-download-cancel-confirm", &stop_label, stop_enabled)
                    .on_press_tx(|state: &mut State, tx| confirm_stop(state, tx)),
            );
    }
    if let Some(review) = state.ui.native_flows.review.as_ref() {
        let request = &review.request;
        let id = request.id;
        let label = permission_kind_label(&request.kind);
        let origin = request.origin.chars().take(512).collect::<String>();
        panel = panel
            .key(permission_control_key(id, "form"))
            .role("dialog")
            .label(format!("{label} permission"))
            .on_key(key)
            .child(text(format!("{label} permission request")).color(harbour::palette().text))
            .child(
                text(if request.is_main_frame == Some(false) {
                    format!("An embedded page at {origin} is requesting {label}.")
                } else {
                    format!("{origin} is requesting {label}.")
                })
                .wrap()
                .color(harbour::palette().secondary),
            );
        if request.kind != PermissionKind::Geolocation {
            if state.ui.native_flows.fake_media {
                panel = panel.child(
                    text("Simulated camera and microphone data.")
                        .wrap()
                        .color(harbour::palette().secondary),
                );
            }
            panel = panel.child(
                button(permission_control_key(id, "allow"), "Allow", true).on_press_tx(
                    move |state, tx| resolve_permission(state, id, PermissionDecision::Allow, tx),
                ),
            );
        }
        panel = panel
            .child(
                button(permission_control_key(id, "deny"), "Deny", true).on_press_tx(
                    move |state, tx| resolve_permission(state, id, PermissionDecision::Deny, tx),
                ),
            )
            .child(
                button(permission_control_key(id, "dismiss"), "Dismiss", true).on_press_tx(
                    move |state, tx| resolve_permission(state, id, PermissionDecision::Dismiss, tx),
                ),
            );
    } else if let Some(candidate) = state.ui.native_flows.permissions.first() {
        let id = candidate.id;
        let count = state.ui.native_flows.permissions.len();
        panel = panel
            .child(
                text(if count == 1 {
                    "A page is waiting for a permission decision."
                } else {
                    "Pages are waiting for permission decisions."
                })
                .role("status")
                .wrap()
                .color(harbour::palette().text),
            )
            .child(
                button(
                    permission_control_key(id, "review"),
                    "Review permission",
                    true,
                )
                .on_press_tx(move |state, tx| open_permission_review(state, id, tx)),
            );
    }

    let recent = state
        .ui
        .native_flows
        .download_order
        .iter()
        .rev()
        .take(5)
        .filter_map(|key| {
            state
                .ui
                .native_flows
                .downloads
                .iter()
                .find(|snapshot| &snapshot.key == key)
        })
        .cloned()
        .collect::<Vec<_>>();
    if !recent.is_empty() {
        panel = panel.child(text("Downloads").color(harbour::palette().text));
    }
    for snapshot in recent {
        let name = if snapshot.name.is_empty() {
            "Download".to_owned()
        } else {
            snapshot.name.clone()
        };
        let status = snapshot
            .error
            .as_ref()
            .map(|error| format!("{} · {error}", download_status(&snapshot)))
            .unwrap_or_else(|| download_status(&snapshot));
        panel = panel
            .child(text(name).w_full().wrap().color(harbour::palette().text))
            .child(
                text(status)
                    .role("status")
                    .w_full()
                    .wrap()
                    .color(harbour::palette().secondary),
            );
        if active_download(&snapshot) {
            let key = snapshot.key.clone();
            let cancel_requested = matches!(
                snapshot.phase,
                DownloadPhase::InProgress {
                    cancel_requested: true
                }
            );
            panel = panel.child(
                button(
                    format!(
                        "rust-download-cancel-{}-{}",
                        key.browser_id, key.download_id
                    ),
                    if cancel_requested {
                        "Cancellation requested"
                    } else {
                        "Cancel download…"
                    },
                    !cancel_requested,
                )
                .on_press_tx(move |state, tx| begin_download_cancel(state, key.clone(), tx)),
            );
        }
    }
    panel
}
