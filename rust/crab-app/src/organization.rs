//! Person-opened tab organization controls. Operations are fenced to the
//! captured tab, space, window, and browser profile.

use super::*;
use crab_cef::runtime::ProfileSpec;
use crab_state::TabMove;
use serde_json::Value;

const EDITOR_KEY: &str = "rust-tab-rename";
const TITLE_KEY: &str = "rust-tab-title-edit";

#[derive(Clone, Debug, Eq, PartialEq)]
struct Target {
    window: WindowID,
    space: SpaceID,
    item: SidebarItemID,
    profile: ProfileSpec,
    pinned: bool,
    can_reorder: bool,
}

#[derive(Clone, Debug, Eq, PartialEq)]
enum DeferredFocus {
    Editor(Target),
    Page {
        item: SidebarItemID,
        browser: BrowserId,
        document_version: u64,
    },
}

#[derive(Default)]
pub(super) struct OrganizationState {
    target: Option<Target>,
    title: TextEdit,
    return_focus: dialogs::ReturnFocus,
    deferred_focus: Option<DeferredFocus>,
    defer_focus_once: bool,
    error: Option<String>,
}

pub(super) fn is_open(state: &State) -> bool {
    state.organization.target.is_some()
}

pub(super) fn close_for_context_change(state: &mut State) {
    super::spaces::close_for_context_change(state);
    if !is_open(state) {
        return;
    }
    state.organization.target = None;
    state.organization.title = TextEdit::default();
    state.organization.error = None;
    state.organization.deferred_focus = None;
    state.organization.defer_focus_once = false;
}

fn blocked(state: &State) -> bool {
    state.shutdown
        || state.close_flow.window_closing()
        || state.review.is_some()
        || state.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

pub(super) fn can_open(state: &State) -> bool {
    if blocked(state) {
        return false;
    }
    let Some(item) = state.active_id() else {
        return false;
    };
    let Some((window, space)) = state.document.workspace().item_location(&item) else {
        return false;
    };
    if window != &state.window || space != &state.space {
        return false;
    }
    state
        .document
        .tabs(window, space)
        .is_some_and(|tabs| tabs.iter().any(|tab| tab.id == item))
        && !state
            .document
            .workspace()
            .window(window)
            .and_then(|window| window.space(space))
            .is_some_and(|space| space.top_apps.iter().any(|entry| entry.id == item))
}

pub(super) fn open(state: &mut State, tx: &mut Tx) {
    if blocked(state) {
        return;
    }
    omnibox::dismiss(state, tx);
    let Some(item) = state.active_id() else {
        return;
    };
    let Some((window, space)) = state.document.workspace().item_location(&item) else {
        state.notice = "The selected tab is no longer available".into();
        return;
    };
    if window != &state.window || space != &state.space {
        state.notice = "The selected tab is no longer in this space".into();
        return;
    }
    let Some(tab) = state
        .document
        .tabs(window, space)
        .and_then(|tabs| tabs.into_iter().find(|tab| tab.id == item))
    else {
        state.notice = "The selected item is not a tab".into();
        return;
    };
    let Some(space_record) = state
        .document
        .workspace()
        .window(window)
        .and_then(|window| window.space(space))
    else {
        state.notice = "The selected space is no longer available".into();
        return;
    };
    if space_record.top_apps.iter().any(|entry| entry.id == item) {
        state.notice = "Organizing top-app entries is unavailable".into();
        return;
    }
    let can_reorder = !is_folder_member(&space_record.folders, &item);
    let profile = match profiles::spec_for_item(state, &item) {
        Ok(profile) => profile,
        Err(error) => {
            state.notice = error;
            return;
        }
    };
    let title = super::display_tab_title(state, &item, &tab.title);

    state.organization.return_focus = if state.draft.focused {
        dialogs::ReturnFocus::Draft
    } else if state.address.focused {
        dialogs::ReturnFocus::Address
    } else {
        state.last_chrome_edit
    };
    state.organization.title = TextEdit::default();
    state.organization.title.replace_text(title);
    state.organization.title.focused = true;
    state.organization.target = Some(Target {
        window: window.clone(),
        space: space.clone(),
        item,
        profile,
        pinned: tab.is_pinned,
        can_reorder,
    });
    // CEF can keep a focused page input as AppKit's first responder after the
    // editor row is inserted. Relinquish it now; the deferred handoff below
    // focuses the newly rendered Rune editor on the following poll.
    if let (Some(browser), Some(runtime)) =
        (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(browser, false);
    }
    state.organization.error = None;
    state.address.focused = false;
    state.draft.focused = false;
    state.chrome_focused = true;
    state.organization.deferred_focus =
        state.organization.target.clone().map(DeferredFocus::Editor);
    state.organization.defer_focus_once = true;
    tx.focus(TITLE_KEY, true);
    tx.wake_after(Duration::from_millis(1));
}

pub(super) fn cancel(state: &mut State, tx: &mut Tx) {
    let Some(target) = state.organization.target.take() else {
        return;
    };
    state.organization.title = TextEdit::default();
    state.organization.error = None;
    state.organization.deferred_focus = restore_target(state, target.item, tx);
    state.organization.defer_focus_once = matches!(
        state.organization.deferred_focus.as_ref(),
        Some(DeferredFocus::Page { .. })
    );
    tx.wake_after(Duration::from_millis(1));
}

fn restore_target(state: &mut State, item: SidebarItemID, tx: &mut Tx) -> Option<DeferredFocus> {
    match state.organization.return_focus {
        dialogs::ReturnFocus::Draft => {
            state.draft.focused = true;
            state.address.focused = false;
            state.chrome_focused = true;
            tx.focus("rust-draft", true);
            None
        }
        dialogs::ReturnFocus::Address => {
            state.address.focused = true;
            state.draft.focused = false;
            state.chrome_focused = true;
            tx.focus("rust-address", true);
            None
        }
        dialogs::ReturnFocus::Page => {
            state.address.focused = false;
            state.draft.focused = false;
            state.chrome_focused = false;
            tx.blur();
            state.active_browser().and_then(|browser| {
                let document_version = state
                    .engine
                    .borrow()
                    .as_ref()
                    .and_then(|runtime| runtime.browser_state(browser).ok())?
                    .document_version;
                Some(DeferredFocus::Page {
                    item,
                    browser,
                    document_version,
                })
            })
        }
    }
}

fn target_matches(state: &State, target: &Target) -> bool {
    let Some((window, space)) = state.document.workspace().item_location(&target.item) else {
        return false;
    };
    state.active_id().as_ref() == Some(&target.item)
        && state.window == target.window
        && state.space == target.space
        && captured_target_matches(
            target,
            window,
            space,
            &profiles::spec_for_item(state, &target.item).ok(),
        )
}

fn captured_target_matches(
    target: &Target,
    window: &WindowID,
    space: &SpaceID,
    profile: &Option<ProfileSpec>,
) -> bool {
    target.window == *window && target.space == *space && profile.as_ref() == Some(&target.profile)
}

fn is_folder_member(folders: &[Value], item: &SidebarItemID) -> bool {
    folders.iter().any(|folder| {
        folder
            .get("itemIDs")
            .and_then(Value::as_array)
            .is_some_and(|ids| {
                ids.iter()
                    .any(|id| id.get("rawValue").and_then(Value::as_str) == Some(item.as_str()))
            })
    })
}

fn apply_rename(state: &mut State, use_page_title: bool) -> bool {
    if blocked_except_organization(state) {
        state.organization.error =
            Some("Tab controls are unavailable while a review is open.".into());
        return false;
    }
    let Some(target) = state.organization.target.clone() else {
        return false;
    };
    if !target_matches(state, &target) {
        state.organization.error = Some("The selected tab changed; reopen these controls.".into());
        return false;
    }
    match state.document.rename_tab(
        &target.window,
        &target.space,
        &target.item,
        if use_page_title {
            None
        } else {
            Some(&state.organization.title.text)
        },
    ) {
        Ok(_changed) => {
            state.organization.error = None;
            true
        }
        Err(error) => {
            state.organization.error = Some(error.to_string());
            false
        }
    }
}

fn set_pinned(state: &mut State, pinned: bool) {
    if blocked_except_organization(state) {
        state.organization.error =
            Some("Tab controls are unavailable while a review is open.".into());
        return;
    }
    let Some(target) = state.organization.target.clone() else {
        return;
    };
    if !target.can_reorder {
        state.organization.error = Some("Pinning folder tabs is unavailable".into());
        return;
    }
    if !target_matches(state, &target) {
        state.organization.error = Some("The selected tab changed; reopen these controls.".into());
        return;
    }
    match state
        .document
        .set_tab_pinned(&target.window, &target.space, &target.item, pinned)
    {
        Ok(_) => {
            state.organization.error = None;
            if let Some(target) = state.organization.target.as_mut() {
                target.pinned = pinned;
            }
        }
        Err(error) => state.organization.error = Some(error.to_string()),
    }
}

fn move_tab(state: &mut State, direction: TabMove) {
    if blocked_except_organization(state) {
        state.organization.error =
            Some("Tab controls are unavailable while a review is open.".into());
        return;
    }
    let Some(target) = state.organization.target.clone() else {
        return;
    };
    if !target.can_reorder {
        state.organization.error = Some("Moving folder tabs is unavailable".into());
        return;
    }
    if !target_matches(state, &target) {
        state.organization.error = Some("The selected tab changed; reopen these controls.".into());
        return;
    }
    match state
        .document
        .move_tab(&target.window, &target.space, &target.item, direction)
    {
        Ok(_) => state.organization.error = None,
        Err(error) => state.organization.error = Some(error.to_string()),
    }
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !is_open(state) {
        return false;
    }
    if blocked_except_organization(state) {
        close_for_context_change(state);
        return false;
    }
    if state.organization.title.is_composing() {
        return false;
    }
    if event.key == Key::Escape {
        cancel(state, tx);
        return true;
    }
    if event.key == Key::Enter && state.organization.title.focused {
        if apply_rename(state, false) {
            cancel(state, tx);
            return true;
        }
    }
    false
}

pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    let mut changed = false;
    if let Some(target) = state.organization.target.as_ref() {
        if !target_matches(state, target) || blocked_except_organization(state) {
            let higher_priority_ui_owns_focus = state.review.is_some()
                || state.find.open
                || native_flows::review_open(state)
                || auth_flows::review_open(state);
            state.organization.target = None;
            state.organization.title = TextEdit::default();
            state.organization.error = None;
            state.organization.deferred_focus = None;
            state.organization.defer_focus_once = false;
            if !higher_priority_ui_owns_focus {
                state.chrome_focused = false;
                tx.blur();
            }
            return true;
        }
    }
    if let Some(pending) = state.organization.deferred_focus.clone() {
        if state.organization.defer_focus_once {
            state.organization.defer_focus_once = false;
            tx.wake_after(Duration::from_millis(1));
        } else {
            let accepted = match pending {
                DeferredFocus::Editor(target) => {
                    if target_matches(state, &target) && is_open(state) {
                        state.organization.title.focused = true;
                        state.address.focused = false;
                        state.draft.focused = false;
                        state.chrome_focused = true;
                        tx.focus(TITLE_KEY, true);
                        state.active_browser().is_some_and(|browser| {
                            state
                                .engine
                                .borrow_mut()
                                .as_mut()
                                .is_some_and(|runtime| runtime.focus(browser, false).is_ok())
                        })
                    } else {
                        false
                    }
                }
                DeferredFocus::Page {
                    item,
                    browser,
                    document_version,
                } => {
                    state.active_id().as_ref() == Some(&item)
                        && state.active_browser() == Some(browser)
                        && state.engine.borrow_mut().as_mut().is_some_and(|runtime| {
                            runtime.browser_state(browser).ok().is_some_and(|snapshot| {
                                snapshot.document_version == document_version
                            }) && runtime.focus(browser, true).is_ok()
                        })
                }
            };
            eprintln!("rust-tab-organization-focus accepted={accepted}");
            state.organization.deferred_focus = None;
            changed = true;
        }
    }
    changed
}

fn blocked_except_organization(state: &State) -> bool {
    state.shutdown
        || state.close_flow.window_closing()
        || state.review.is_some()
        || state.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

fn action_button(key: String, label: String, action: impl Fn(&mut State, &mut Tx) + 'static) -> El {
    ui::Button::new(label.clone())
        .variant(ui::ButtonVariant::Ghost)
        .size(ui::ButtonSize::Xs)
        .width(140.0)
        .build()
        .key(key)
        .label(label)
        .on_press_tx(action)
}

fn move_active_to_space(state: &mut State, target: &Target, destination: SpaceID, tx: &mut Tx) {
    match state.document.move_tab_to_space(
        &target.window,
        &target.space,
        &target.item,
        &destination,
    ) {
        Ok(_) => {
            if let Err(error) = profiles::select_space(state, destination, tx) {
                state.notice = error;
                return;
            }
            select_tab(state, target.item.clone(), tx);
            cancel(state, tx);
        }
        Err(error) => state.notice = error.to_string(),
    }
}

fn add_active_to_folder(state: &mut State, target: &Target, folder: SidebarItemID, tx: &mut Tx) {
    match state
        .document
        .move_tab_into_folder(&target.window, &target.space, &target.item, &folder)
    {
        Ok(_) => cancel(state, tx),
        Err(error) => state.notice = error.to_string(),
    }
}

fn remove_active_from_folder(state: &mut State, target: &Target, tx: &mut Tx) {
    match state
        .document
        .move_tab_out_of_folder(&target.window, &target.space, &target.item)
    {
        Ok(_) => cancel(state, tx),
        Err(error) => state.notice = error.to_string(),
    }
}

pub(super) fn view(state: &State) -> El {
    let p = harbour::palette();
    let Some(target) = state.organization.target.as_ref() else {
        return el().h(0.0);
    };
    let button = |key: &'static str, label: &'static str, width: f32| {
        el().key(key)
            .role("button")
            .label(label)
            .focusable(true)
            .center()
            .size(width, 34.0)
            .border(1.0, p.line)
            .radius(5.0)
            .fill(p.control)
            .child(text(label).color(p.text))
    };
    let current_pinned = target.pinned;
    let can_reorder = target.can_reorder;
    let error = state.organization.error.clone();
    let controls = col()
        .key(EDITOR_KEY)
        .w_full()
        .gap(5.0)
        .child(
            text_input(&state.organization.title, type_::BODY)
                .key(TITLE_KEY)
                .label("Tab name")
                .single_line()
                .w_full()
                .h(34.0)
                .padding(6.0)
                .border(1.0, p.line)
                .radius(5.0)
                .fill(p.control)
                .placeholder("Tab name", p.secondary)
                .on_edit(|s: &mut State| &mut s.organization.title)
                .on_input_key(key),
        )
        .child(row().w_full().gap(4.0).child(
            button("rust-tab-use-page-title", "Use page title", 140.0).on_press_tx(
                |state: &mut State, tx| {
                    if apply_rename(state, true) {
                        cancel(state, tx);
                    }
                },
            ),
        ))
        .child(
            row()
                .w_full()
                .gap(4.0)
                .child(
                    button(
                        "rust-tab-pin-toggle",
                        if current_pinned { "Unpin" } else { "Pin" },
                        68.0,
                    )
                    .disabled(!can_reorder)
                    .on_press_tx(move |state, _| set_pinned(state, !current_pinned)),
                )
                .child(
                    button("rust-tab-move-earlier", "Earlier", 68.0)
                        .disabled(!can_reorder)
                        .on_press_tx(move |state, _| move_tab(state, TabMove::Earlier)),
                ),
        )
        .child(
            row()
                .w_full()
                .gap(4.0)
                .child(
                    button("rust-tab-move-later", "Later", 68.0)
                        .disabled(!can_reorder)
                        .on_press_tx(move |state, _| move_tab(state, TabMove::Later)),
                )
                .child(button("rust-tab-save", "Save name", 68.0).on_press_tx(
                    move |state: &mut State, tx| {
                        if apply_rename(state, false) {
                            cancel(state, tx);
                        }
                    },
                )),
        )
        .child(
            button("rust-tab-cancel", "Cancel", 140.0).on_press_tx(|state, tx| cancel(state, tx)),
        );
    let current = state
        .document
        .workspace()
        .window(&target.window)
        .and_then(|window| window.space(&target.space));
    let current_folder = current.and_then(|space| {
        space
            .folders
            .iter()
            .find(|folder| is_folder_member(std::slice::from_ref(*folder), &target.item))
    });
    let mut extras = col().w_full().gap(4.0);
    if let Some(space) = current {
        let destinations = state
            .document
            .workspace()
            .window(&target.window)
            .map(|window| {
                window
                    .spaces
                    .iter()
                    .filter(|candidate| {
                        candidate.id != target.space && candidate.profile_id == space.profile_id
                    })
                    .map(|candidate| (candidate.id.clone(), candidate.title.clone()))
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        if !destinations.is_empty() {
            extras = extras.child(text("Move to space").color(p.secondary));
        }
        for (id, title) in destinations {
            let captured = target.clone();
            extras = extras.child(action_button(
                format!("rust-tab-to-space-{}", id.as_str()),
                format!("To {}", title),
                move |state: &mut State, tx: &mut Tx| {
                    move_active_to_space(state, &captured, id.clone(), tx)
                },
            ));
        }
        if current_folder.is_some() {
            let captured = target.clone();
            extras = extras.child(action_button(
                "rust-tab-folder-out".into(),
                "Remove from folder".into(),
                move |state: &mut State, tx: &mut Tx| {
                    remove_active_from_folder(state, &captured, tx)
                },
            ));
        } else {
            let folders = space
                .folders
                .iter()
                .filter(|folder| {
                    folder
                        .get("tier")
                        .and_then(Value::as_str)
                        .is_some_and(|tier| (tier == "pinned") == target.pinned)
                })
                .filter_map(|folder| {
                    let id = folder
                        .get("id")
                        .and_then(|id| id.get("rawValue"))
                        .and_then(Value::as_str)?;
                    let title = folder
                        .get("title")
                        .and_then(Value::as_str)
                        .unwrap_or("Folder");
                    Some((SidebarItemID::new(id), title.to_owned()))
                })
                .collect::<Vec<_>>();
            if !folders.is_empty() {
                extras = extras.child(text("Folders").color(p.secondary));
            }
            for (id, title) in folders {
                let captured = target.clone();
                extras = extras.child(action_button(
                    format!("rust-tab-to-folder-{}", id.as_str()),
                    format!("Add to {}", title),
                    move |state: &mut State, tx: &mut Tx| {
                        add_active_to_folder(state, &captured, id.clone(), tx)
                    },
                ));
            }
        }
    }
    let controls = controls.child(extras);
    if !can_reorder {
        controls.child(
            text("Pinning and moving folder tabs is unavailable.")
                .w_full()
                .wrap()
                .color(p.secondary),
        )
    } else if let Some(error) = error {
        controls.child(text(error).w_full().wrap().color(p.secondary))
    } else {
        controls
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn captured_target_rejects_space_or_profile_changes() {
        let window = WindowID::new("00000000-0000-4000-8000-000000000001");
        let space = SpaceID::new("00000000-0000-4000-8000-000000000002");
        let item = SidebarItemID::new("00000000-0000-4000-8000-000000000003");
        let profile = ProfileSpec {
            id: crab_cef::runtime::ProfileId::new("profile-a").unwrap(),
            storage: crab_cef::runtime::ProfileStorage::Persistent,
        };
        let target = Target {
            window: window.clone(),
            space: space.clone(),
            item: item.clone(),
            profile: profile.clone(),
            pinned: false,
            can_reorder: true,
        };
        assert!(captured_target_matches(
            &target,
            &window,
            &space,
            &Some(profile.clone())
        ));
        assert!(!captured_target_matches(
            &target,
            &window,
            &SpaceID::new("other"),
            &Some(profile.clone())
        ));
        assert!(!captured_target_matches(
            &target,
            &window,
            &space,
            &Some(ProfileSpec {
                id: crab_cef::runtime::ProfileId::new("profile-b").unwrap(),
                storage: crab_cef::runtime::ProfileStorage::Persistent,
            })
        ));
    }

    #[test]
    fn cancel_preserves_page_model_and_chat_draft() {
        let mut state = super::initial_state();
        state.draft.replace_text("keep this draft");
        let original = state.document.clone();
        let mut tx = Tx::default();
        open(&mut state, &mut tx);
        assert!(is_open(&state));
        state.organization.title.replace_text("unsaved title");
        cancel(&mut state, &mut tx);
        assert!(!is_open(&state));
        assert_eq!(state.draft.text, "keep this draft");
        assert_eq!(state.document, original);
    }

    #[test]
    fn opening_from_page_defers_editor_focus_until_after_render() {
        let mut state = super::initial_state();
        state.last_chrome_edit = dialogs::ReturnFocus::Page;
        state.chrome_focused = false;
        let mut tx = Tx::default();

        open(&mut state, &mut tx);

        assert!(is_open(&state));
        assert!(state.organization.title.focused);
        assert!(state.organization.defer_focus_once);
        assert!(matches!(
            state.organization.deferred_focus,
            Some(DeferredFocus::Editor(_))
        ));
    }

    #[test]
    fn folder_membership_fences_only_pin_and_move_controls() {
        let item = SidebarItemID::new("si_in_folder");
        let folders = [serde_json::json!({
            "id": {"rawValue": "fd_tabs"},
            "itemIDs": [{"rawValue": "si_in_folder"}]
        })];
        assert!(is_folder_member(&folders, &item));
        assert!(!is_folder_member(&[], &item));
    }

    #[test]
    fn stale_captured_tab_cannot_receive_a_rename() {
        let mut state = super::initial_state();
        let captured = state.active_id().unwrap();
        let mut tx = Tx::default();
        open(&mut state, &mut tx);
        state.organization.title.replace_text("wrong target");
        let replacement = SidebarItemID::new("00000000-0000-4000-8000-000000000007");
        state
            .document
            .open_tab(
                &state.window,
                &state.space,
                PaneID::new("00000000-0000-4000-8000-000000000008"),
                replacement.clone(),
                None,
                Some("about:blank".into()),
                true,
            )
            .unwrap();
        state
            .document
            .select_item(&state.window, &state.space, &replacement)
            .unwrap();
        let after_selection = state.document.clone();

        assert!(!apply_rename(&mut state, false));
        assert_eq!(state.document, after_selection);
        assert_ne!(state.active_id(), Some(captured));
    }
}
