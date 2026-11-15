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

pub(super) struct NativeFlows {
    permissions: Vec<PendingPermission>,
    review: Option<PermissionReview>,
    downloads: Vec<DownloadSnapshot>,
    download_error: Option<String>,
    download_order: Vec<DownloadKey>,
    confirmation: Option<Confirmation>,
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
            download_error: None,
            download_order: Vec::new(),
            confirmation: None,
            deferred_focus: None,
            defer_focus_once: false,
            fake_media: std::env::var("CRAB_RUST_FAKE_MEDIA").as_deref() == Ok("1"),
        }
    }
}

pub(super) fn review_open(state: &State) -> bool {
    state.native_flows.review.is_some() || state.native_flows.confirmation.is_some()
}

pub(super) fn needs_response(state: &State, browser: BrowserId) -> bool {
    state
        .native_flows
        .permissions
        .iter()
        .any(|request| request.browser_id == browser)
}

pub(super) fn refresh(state: &mut State, tx: &mut Tx) -> bool {
    if state.shutdown {
        return false;
    }
    let (permissions, download_result) = {
        let mut slot = state.engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        (
            runtime.pending_permissions().unwrap_or_default(),
            runtime.downloads(),
        )
    };
    let (downloads, download_error) = match download_result {
        Ok(downloads) => (downloads, None),
        Err(error) => (Vec::new(), Some(error.to_string())),
    };
    let mut changed = state.native_flows.permissions != permissions
        || state.native_flows.download_error != download_error;
    state.native_flows.download_error = download_error;
    state.native_flows.permissions = permissions;

    // A deliberate JavaScript dialog Review takes priority over this panel.
    // Keep the native request pending so it can be reviewed afterward.
    if state.review.is_some() {
        if state.native_flows.review.take().is_some() {
            state.dialog_prompt.focused = false;
            state.notice = "Permission review paused while a page request is open".into();
            changed = true;
        }
        if state.native_flows.confirmation.take().is_some() {
            state.notice = "Download confirmation paused while a page request is open".into();
            changed = true;
        }
    }

    for snapshot in downloads.into_iter().rev() {
        if !state
            .native_flows
            .download_order
            .iter()
            .any(|key| key == &snapshot.key)
        {
            state.native_flows.download_order.push(snapshot.key.clone());
            changed = true;
        }
        if let Some(existing) = state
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
            state.native_flows.downloads.push(snapshot);
            changed = true;
        }
    }

    let ended_review = state
        .native_flows
        .review
        .as_ref()
        .filter(|review| {
            !state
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
            state.notice = "Permission request ended".into();
        } else {
            state.native_flows.review = None;
            state.native_flows.deferred_focus = None;
            state.native_flows.defer_focus_once = false;
            state.dialog_prompt.focused = false;
            state.chrome_focused = false;
            state.notice = "Permission request ended after the page changed".into();
        }
        changed = true;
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
    if state.draft.focused {
        dialogs::ReturnFocus::Draft
    } else if state.address.focused {
        dialogs::ReturnFocus::Address
    } else {
        match state.last_chrome_edit {
            dialogs::ReturnFocus::Draft => dialogs::ReturnFocus::Draft,
            dialogs::ReturnFocus::Address => dialogs::ReturnFocus::Address,
            dialogs::ReturnFocus::Page => dialogs::ReturnFocus::Page,
        }
    }
}

fn focus_confirmation(state: &mut State, key: &'static str, tx: &mut Tx) {
    state.address.focused = false;
    state.draft.focused = false;
    state.dialog_prompt.focused = false;
    state.chrome_focused = true;
    tx.focus(key, true);
    queue_rune_focus(state, key);
}

fn focus_key(state: &mut State, focus: dialogs::ReturnFocus, tx: &mut Tx) {
    match focus {
        dialogs::ReturnFocus::Draft => {
            state.address.focused = false;
            state.draft.focused = true;
            state.dialog_prompt.focused = false;
            state.chrome_focused = true;
            tx.focus("rust-draft", true);
            queue_rune_focus(state, "rust-draft");
        }
        dialogs::ReturnFocus::Address => {
            state.address.focused = true;
            state.draft.focused = false;
            state.dialog_prompt.focused = false;
            state.chrome_focused = true;
            tx.focus("rust-address", true);
            queue_rune_focus(state, "rust-address");
        }
        dialogs::ReturnFocus::Page => {
            state.address.focused = false;
            state.draft.focused = false;
            state.dialog_prompt.focused = false;
            state.chrome_focused = false;
            tx.blur();
            if let (Some(item), Some(browser)) = (state.active_id(), state.active_browser()) {
                let version = state
                    .engine
                    .borrow()
                    .as_ref()
                    .and_then(|runtime| runtime.browser_state(browser).ok())
                    .map(|snapshot| snapshot.document_version);
                if let Some(document_version) = version {
                    state.native_flows.deferred_focus = Some(DeferredFocus::Page {
                        item,
                        browser,
                        document_version,
                    });
                    state.native_flows.defer_focus_once = true;
                }
            }
        }
    }
}

fn queue_rune_focus(state: &mut State, key: impl Into<String>) {
    state.native_flows.deferred_focus = Some(DeferredFocus::Rune { key: key.into() });
    state.native_flows.defer_focus_once = true;
}

fn settle_deferred_focus(state: &mut State, tx: &mut Tx) -> bool {
    let Some(pending) = state.native_flows.deferred_focus.clone() else {
        return false;
    };
    if state.native_flows.defer_focus_once {
        state.native_flows.defer_focus_once = false;
        tx.wake_after(Duration::from_millis(1));
        return false;
    }
    state.native_flows.deferred_focus = None;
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
    if state.find.open
        || state.review.is_some()
        || state.native_flows.confirmation.is_some()
        || state.close_flow.window_closing()
    {
        return;
    }
    let Some(request) = state
        .native_flows
        .permissions
        .iter()
        .find(|request| request.id == id)
        .cloned()
    else {
        return;
    };
    let Some(item) = state
        .browsers
        .iter()
        .find_map(|(item, browser)| (*browser == request.browser_id).then(|| item.clone()))
    else {
        state.notice = "Requesting page is unavailable".into();
        return;
    };
    let return_focus = capture_return_focus(state);
    if state.active_id().as_ref() != Some(&item) {
        let _ = state
            .document
            .select_item(&state.window, &state.space, &item);
        state.sync_browsers();
    }
    state.native_flows.review = Some(PermissionReview {
        request: request.clone(),
        return_focus,
    });
    state.dialog_prompt.focused = false;
    state.address.focused = false;
    state.draft.focused = false;
    state.chrome_focused = true;
    if let Some(window) = state.shell.borrow().as_ref() {
        window.open();
    }
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        for browser in state.browsers.values() {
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
    let Some(review) = state.native_flows.review.as_ref() else {
        return;
    };
    if review.request.id != id
        || !state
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
                .native_flows
                .review
                .take()
                .map(|review| review.return_focus)
                .unwrap_or(dialogs::ReturnFocus::Page);
            state
                .native_flows
                .permissions
                .retain(|request| request.id != id);
            state.notice.clear();
            focus_key(state, return_focus, tx);
        }
        Some(Err(error)) => state.notice = error.to_string(),
        None => state.notice = "Browser unavailable".into(),
    }
    tx.wake_after(Duration::from_millis(1));
}

fn finish_permission_review(state: &mut State, tx: &mut Tx, return_focus: dialogs::ReturnFocus) {
    state.native_flows.review = None;
    state.dialog_prompt.focused = false;
    focus_key(state, return_focus, tx);
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if event.key != Key::Escape {
        return false;
    }
    if let Some(id) = state
        .native_flows
        .review
        .as_ref()
        .map(|review| review.request.id)
    {
        resolve_permission(state, id, PermissionDecision::Dismiss, tx);
        return true;
    }
    if state.native_flows.confirmation.is_some() {
        dismiss_confirmation(state, tx);
        return true;
    }
    false
}

fn active_download(snapshot: &DownloadSnapshot) -> bool {
    matches!(&snapshot.phase, DownloadPhase::InProgress { .. })
}

pub(super) fn guard_close(state: &mut State, intent: CloseIntent, tx: &mut Tx) -> bool {
    if let Some(confirmation) = state.native_flows.confirmation.as_ref() {
        if let Confirmation::Close(current) = confirmation {
            if current.intent == intent {
                return true;
            }
        }
    }
    if state.native_flows.review.is_some() || state.review.is_some() {
        state.notice = "Finish the open request review before closing.".into();
        return true;
    }
    if state.find.open {
        find_ui::close_for_overlay(state, tx);
    }
    let keys = state
        .native_flows
        .downloads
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
                .native_flows
                .downloads
                .iter()
                .find(|snapshot| snapshot.key == *key)
                .map(|snapshot| snapshot.name.clone())
        })
        .collect();
    let return_focus = capture_return_focus(state);
    state.native_flows.confirmation = Some(Confirmation::Close(CloseConfirmation {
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
            .browsers
            .get(item)
            .is_some_and(|browser| browser.0 == snapshot.key.browser_id),
    }
}

fn request_download_cancel(state: &mut State, key: &DownloadKey) -> bool {
    if !state
        .native_flows
        .downloads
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
            if let Some(snapshot) = state
                .native_flows
                .downloads
                .iter_mut()
                .find(|snapshot| snapshot.key == *key)
            {
                if let DownloadPhase::InProgress { cancel_requested } = &mut snapshot.phase {
                    *cancel_requested = true;
                }
            }
            true
        }
        Some(Err(error)) => {
            state.notice = error.to_string();
            false
        }
        None => {
            state.notice = "Browser unavailable".into();
            false
        }
    }
}

fn begin_download_cancel(state: &mut State, key: DownloadKey, tx: &mut Tx) {
    if state.native_flows.review.is_some() || state.review.is_some() || state.find.open {
        state.notice = "Finish the open review before stopping a download.".into();
        return;
    }
    let name = state
        .native_flows
        .downloads
        .iter()
        .find(|snapshot| snapshot.key == key)
        .map(|snapshot| snapshot.name.clone())
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "this download".into());
    let return_focus = capture_return_focus(state);
    state.native_flows.confirmation = Some(Confirmation::Download {
        key,
        name,
        return_focus,
    });
    focus_confirmation(state, "rust-download-cancel-keep", tx);
    tx.wake_after(Duration::from_millis(1));
}

fn dismiss_confirmation(state: &mut State, tx: &mut Tx) {
    let confirmation = state.native_flows.confirmation.take();
    match confirmation {
        Some(Confirmation::Close(close)) => focus_key(state, close.return_focus, tx),
        Some(Confirmation::Download { return_focus, .. }) => focus_key(state, return_focus, tx),
        None => {}
    }
}

fn confirm_stop(state: &mut State, tx: &mut Tx) {
    let Some(confirmation) = state.native_flows.confirmation.take() else {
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
            state.native_flows.deferred_focus = None;
            state.native_flows.defer_focus_once = false;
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
    if state.review.is_some() || state.find.open {
        return el().h(0.0);
    }
    let mut panel = col().key("rust-native-flows").w_full().gap(8.0);
    if let Some(error) = &state.native_flows.download_error {
        panel = panel.child(
            text(format!(
                "Downloads unavailable: {error}. Restart the preview to try again."
            ))
            .role("status")
            .w_full()
            .wrap()
            .color(harbour::palette().secondary),
        );
    }
    if let Some(confirmation) = state.native_flows.confirmation.as_ref() {
        let (title, helper, keep_label, stop_label, stop_enabled) = match confirmation {
            Confirmation::Download { key, name, .. } => {
                let current = state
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
                            .native_flows
                            .downloads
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
                                .native_flows
                                .downloads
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
    if let Some(review) = state.native_flows.review.as_ref() {
        let request = &review.request;
        let id = request.id;
        let label = permission_kind_label(&request.kind);
        let origin = request.origin.chars().take(512).collect::<String>();
        panel = panel
            .key(permission_control_key(id, "form"))
            .role("dialog")
            .label(format!("{label} permission"))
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
            if state.native_flows.fake_media {
                panel = panel.child(
                    text("Simulated camera and microphone data in this preview.")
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
    } else if let Some(candidate) = state.native_flows.permissions.first() {
        let id = candidate.id;
        let count = state.native_flows.permissions.len();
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
        .native_flows
        .download_order
        .iter()
        .rev()
        .take(5)
        .filter_map(|key| {
            state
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
