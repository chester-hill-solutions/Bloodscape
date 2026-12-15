//! Space and folder organisation for the Harbour context sidebar.

use super::*;
use crab_state::Space;

#[derive(Clone, Debug, Eq, PartialEq)]
enum RenameTarget {
    Space(SpaceID),
    Folder(SidebarItemID),
}

#[derive(Default)]
pub(super) struct SpacesUi {
    rename: TextEdit,
    target: Option<RenameTarget>,
    error: Option<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(super) enum SpaceEntry {
    Folder {
        id: SidebarItemID,
        title: String,
        count: usize,
    },
    Tab {
        id: SidebarItemID,
        depth: u8,
    },
}

fn rename_edit(state: &mut State) -> &mut TextEdit {
    &mut state.ui.spaces.rename
}

/// The rename error, shown only while its row is still being renamed.
fn rename_error(state: &State) -> Option<&str> {
    state
        .ui
        .spaces
        .error
        .as_deref()
        .filter(|_| state.ui.spaces.target.is_some())
}

fn blocked(state: &State) -> bool {
    state.app.borrow().shutdown
        || state.ui.close_flow.window_closing()
        || state.ui.review.is_some()
        || state.ui.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

fn active_space(state: &State) -> Option<Space> {
    state
        .app
        .borrow()
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .cloned()
}

fn folder_id(folder: &serde_json::Value) -> Option<&str> {
    folder
        .get("id")
        .and_then(|id| id.get("rawValue"))
        .and_then(serde_json::Value::as_str)
}

fn folder_title(folder: &serde_json::Value) -> &str {
    folder
        .get("title")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("Folder")
}

fn folder_tier(folder: &serde_json::Value) -> &str {
    folder
        .get("tier")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("unpinned")
}

fn folder_members(folder: &serde_json::Value) -> Vec<String> {
    folder
        .get("itemIDs")
        .and_then(serde_json::Value::as_array)
        .map(|ids| {
            ids.iter()
                .filter_map(|id| {
                    id.get("rawValue")
                        .and_then(serde_json::Value::as_str)
                        .map(str::to_owned)
                })
                .collect()
        })
        .unwrap_or_default()
}

/// Folder headers and tabs in sidebar order. Folder members stay in their
/// original tier, so the list is folders first and then the remaining tabs.
pub(super) fn entries(state: &State) -> Vec<SpaceEntry> {
    let Some(space) = active_space(state) else {
        return Vec::new();
    };
    let mut entries = Vec::new();
    let mut rendered = std::collections::BTreeSet::new();
    for tier in ["pinned", "unpinned"] {
        for folder in space
            .folders
            .iter()
            .filter(|folder| folder_tier(folder) == tier)
        {
            let Some(id) = folder_id(folder) else {
                continue;
            };
            let members = folder_members(folder);
            entries.push(SpaceEntry::Folder {
                id: SidebarItemID::new(id),
                title: folder_title(folder).to_owned(),
                count: members.len(),
            });
            for member in members {
                if rendered.insert(member.clone()) {
                    entries.push(SpaceEntry::Tab {
                        id: SidebarItemID::new(member),
                        depth: 1,
                    });
                }
            }
        }
        let tabs: &[crab_state::SidebarItem] = if tier == "pinned" {
            &space.pinned
        } else {
            &space.unpinned
        };
        for tab in tabs {
            if rendered.insert(tab.id.as_str().to_owned()) {
                entries.push(SpaceEntry::Tab {
                    id: tab.id.clone(),
                    depth: 0,
                });
            }
        }
    }
    entries
}

pub(super) fn space_section(state: &State) -> ui::SidebarSection {
    let (spaces, agent_profiles) = {
        let app = state.app.borrow();
        let Some(window) = app.document.workspace().window(&state.ui.window) else {
            return ui::SidebarSection::new("Spaces");
        };
        let agent_profiles = app
            .document
            .profiles()
            .unwrap_or_default()
            .into_iter()
            .filter(|profile| profile.is_agent_profile)
            .map(|profile| profile.id.as_str().to_owned())
            .collect::<std::collections::BTreeSet<_>>();
        (window.spaces.clone(), agent_profiles)
    };
    if spaces.is_empty() {
        return ui::SidebarSection::new("Spaces");
    }
    let mut rows = spaces
        .iter()
        .filter(|space| !agent_profiles.contains(space.profile_id.as_str()))
        .map(|space| {
            let id = space.id.clone();
            let selected = id == state.ui.space;
            let select_id = id.clone();
            let rename_id = id.clone();
            let rename_button_id = id.clone();
            let mut row = ui::SidebarRow::new(space.title.clone())
                .icon(&icons::DOC)
                .selected(selected)
                // The pencil shares the row's end and appears under the pointer, so
                // the title keeps the width. Double-click still starts the same rename.
                .trailing(
                    rune_kit::IconButton::new(&icons::RENAME)
                        .variant(rune_kit::IconButtonVariant::GhostMuted)
                        .control_size(rune_kit::ControlSize::Mini)
                        .label(format!("Rename {}", space.title))
                        .build(harbour::kit())
                        .key(format!("rust-space-rename-{}", id.as_str()))
                        .group_opacity(0.0, 1.0)
                        .on_press_tx(move |state: &mut State, _tx: &mut Tx| {
                            begin_rename_space(state, rename_button_id.clone());
                        }),
                )
                .on_select(move |state: &mut State, tx: &mut Tx| {
                    if let Err(error) = profiles::select_space(state, select_id.clone(), tx) {
                        state.ui.notice = error;
                    }
                })
                .on_double_click(move |state: &mut State, _tx: &mut Tx| {
                    begin_rename_space(state, rename_id.clone());
                });
            if state.ui.spaces.target == Some(RenameTarget::Space(space.id.clone())) {
                row = row.renaming(
                    &state.ui.spaces.rename,
                    rename_edit,
                    commit_rename,
                    cancel_rename,
                );
            }
            row.build(harbour::kit())
                .key(format!("rust-space-{}", space.id.as_str()))
                .w_full()
        })
        .chain(std::iter::once(
            ui::SidebarRow::new("New space")
                .icon(&icons::PLUS)
                .on_select(new_space)
                .build(harbour::kit())
                .key("rust-new-space")
                .w_full(),
        ))
        .collect::<Vec<_>>();
    if let Some(error) = rename_error(state) {
        rows.push(
            text(error.to_owned())
                .color(harbour::palette().error)
                .w_full()
                .wrap(),
        );
    }
    ui::SidebarSection::new("Spaces").rows(rows)
}

pub(super) fn folder_row(state: &State, id: &SidebarItemID, title: &str, count: usize) -> El {
    let rename_id = id.clone();
    let rename_button_id = id.clone();
    let mut row = ui::SidebarRow::new(title.to_owned())
        .icon(&icons::DOC)
        .detail(count.to_string())
        .trailing(
            rune_kit::IconButton::new(&icons::RENAME)
                .variant(rune_kit::IconButtonVariant::GhostMuted)
                .control_size(rune_kit::ControlSize::Mini)
                .label(format!("Rename {title}"))
                .build(harbour::kit())
                .key(format!("rust-folder-rename-{}", id.as_str()))
                .group_opacity(0.0, 1.0)
                .on_press_tx(move |state: &mut State, _tx: &mut Tx| {
                    begin_rename_folder(state, rename_button_id.clone());
                }),
        )
        .on_double_click(move |state: &mut State, _tx: &mut Tx| {
            begin_rename_folder(state, rename_id.clone());
        });
    if state.ui.spaces.target == Some(RenameTarget::Folder(id.clone())) {
        row = row.renaming(
            &state.ui.spaces.rename,
            rename_edit,
            commit_rename,
            cancel_rename,
        );
    }
    row.build(harbour::kit())
        .key(format!("rust-folder-{}", id.as_str()))
        .w_full()
}

pub(super) fn new_space(state: &mut State, tx: &mut Tx) {
    if blocked(state) || state.app.borrow_mut().next_id > 999_999_999_994 {
        return;
    }
    let Some(space) = active_space(state) else {
        return;
    };
    let profile = space.profile_id.clone();
    let person_profile = state
        .app
        .borrow_mut()
        .document
        .profiles()
        .unwrap_or_default()
        .into_iter()
        .find(|candidate| candidate.id == profile)
        .is_some_and(|candidate| candidate.is_switchable());
    if !person_profile {
        state.ui.notice = "New spaces are limited to person profiles".into();
        return;
    }
    let space_id = SpaceID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let pane = PaneID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let item = SidebarItemID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let created = state.app.borrow_mut().document.create_space(
        &state.ui.window,
        &profile,
        space_id.clone(),
        pane,
        item,
        "New space",
        true,
    );
    match created {
        Ok(()) => {
            if let Err(error) = profiles::select_space(state, space_id.clone(), tx) {
                state.ui.notice = error;
                return;
            }
            begin_rename_space(state, space_id);
            tx.wake_after(Duration::from_millis(1));
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

pub(super) fn begin_rename_space(state: &mut State, id: SpaceID) {
    let Some(title) = state
        .app
        .borrow_mut()
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&id))
        .map(|space| space.title.clone())
    else {
        return;
    };
    state.ui.spaces.rename.replace_text(title);
    state.ui.spaces.target = Some(RenameTarget::Space(id));
    state.ui.spaces.rename.focused = true;
}

pub(super) fn begin_rename_folder(state: &mut State, id: SidebarItemID) {
    let Some(title) = active_space(state).and_then(|space| {
        space
            .folders
            .iter()
            .find(|folder| folder_id(folder) == Some(id.as_str()))
            .map(|folder| folder_title(folder).to_owned())
    }) else {
        return;
    };
    state.ui.spaces.rename.replace_text(title);
    state.ui.spaces.target = Some(RenameTarget::Folder(id));
    state.ui.spaces.rename.focused = true;
}

pub(super) fn commit_rename(state: &mut State, tx: &mut Tx) {
    let Some(target) = state.ui.spaces.target.clone() else {
        return;
    };
    let title = state.ui.spaces.rename.text.clone();
    let result = match target {
        RenameTarget::Space(id) => state
            .app
            .borrow_mut()
            .document
            .rename_space(&state.ui.window, &id, &title)
            .map(|_| ()),
        RenameTarget::Folder(id) => state
            .app
            .borrow_mut()
            .document
            .rename_folder(&state.ui.window, &state.ui.space, &id, &title)
            .map(|_| ()),
    };
    match result {
        Ok(()) => {
            state.ui.spaces.target = None;
            state.ui.spaces.rename.focused = false;
            state.ui.spaces.error = None;
            tx.wake_after(Duration::from_millis(1));
        }
        Err(error) => {
            state.ui.spaces.error = Some(error.to_string());
            state.ui.spaces.rename.focused = true;
        }
    }
}

pub(super) fn cancel_rename(state: &mut State, _tx: &mut Tx) {
    state.ui.spaces.target = None;
    state.ui.spaces.rename.focused = false;
    state.ui.spaces.error = None;
}

pub(super) fn close_for_context_change(state: &mut State) {
    if state.ui.spaces.target.is_none() {
        return;
    }
    state.ui.spaces.target = None;
    state.ui.spaces.rename = TextEdit::default();
    state.ui.spaces.error = None;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn configured() -> State {
        let mut state = crate::initial_state();
        profiles::configure(&mut state).unwrap();
        // Production restores next_id from the document; tests construct it directly.
        state.app.borrow_mut().next_id = 1_000;
        state
    }

    #[test]
    fn new_space_selects_it_and_starts_a_rename() {
        let mut state = configured();
        let mut tx = Tx::default();
        let before = state.app.borrow_mut().document.workspace().windows[0]
            .spaces
            .len();
        new_space(&mut state, &mut tx);
        assert_eq!(
            state.app.borrow_mut().document.workspace().windows[0]
                .spaces
                .len(),
            before + 1
        );
        let selected = state.ui.space.clone();
        assert_eq!(
            state.app.borrow_mut().document.workspace().windows[0].active_space_id,
            Some(selected.clone())
        );
        assert!(state.ui.spaces.rename.focused);
        assert_eq!(
            state.ui.spaces.target,
            Some(RenameTarget::Space(selected.clone()))
        );

        state.ui.spaces.rename.replace_text("  Focus  ");
        commit_rename(&mut state, &mut tx);
        assert_eq!(
            state.app.borrow_mut().document.workspace().windows[0]
                .space(&selected)
                .unwrap()
                .title,
            "Focus"
        );
        assert!(state.ui.spaces.target.is_none());

        begin_rename_space(&mut state, selected.clone());
        state.ui.spaces.rename.replace_text("   ");
        commit_rename(&mut state, &mut tx);
        assert!(state.ui.spaces.target.is_some());
        assert!(state.ui.spaces.error.is_some());
        assert!(rename_error(&state).is_some());
        cancel_rename(&mut state, &mut tx);
        assert!(state.ui.spaces.target.is_none());
        assert!(rename_error(&state).is_none());
    }

    #[test]
    fn a_folder_rename_starts_and_empty_folders_stay_visible() {
        let mut state = configured();
        // Folders are no longer created from the chrome; the model still holds them.
        let folder = SidebarItemID::new("00000000-0000-4000-8000-000000009001");
        state
            .app
            .borrow_mut()
            .document
            .create_folder(
                &state.ui.window,
                &state.ui.space,
                &folder,
                "New folder",
                false,
            )
            .unwrap();
        begin_rename_folder(&mut state, folder.clone());
        assert!(state.ui.notice.is_empty(), "{}", state.ui.notice);
        let space = active_space(&state).expect("space");
        assert_eq!(space.folders.len(), 1);
        let title = folder_title(&space.folders[0]);
        assert_eq!(title, "New folder");
        assert!(state.ui.spaces.rename.focused);
        assert_eq!(
            state.ui.spaces.target,
            Some(RenameTarget::Folder(folder.clone()))
        );
        assert!(
            entries(&state)
                .iter()
                .any(|entry| matches!(entry, SpaceEntry::Folder { id, .. } if id == &folder))
        );
    }

    #[test]
    fn folder_members_are_listed_under_the_folder_at_depth_one() {
        let mut state = configured();
        let mut tx = Tx::default();
        let created = SidebarItemID::new("00000000-0000-4000-8000-000000009002");
        state
            .app
            .borrow_mut()
            .document
            .create_folder(
                &state.ui.window,
                &state.ui.space,
                &created,
                "New folder",
                false,
            )
            .unwrap();
        begin_rename_folder(&mut state, created);
        cancel_rename(&mut state, &mut tx);
        let folder = active_space(&state)
            .and_then(|space| space.folders.first().and_then(folder_id).map(str::to_owned))
            .map(SidebarItemID::new)
            .expect("folder");
        let item = state.active_id().expect("active tab");
        state
            .app
            .borrow_mut()
            .document
            .move_tab_into_folder(&state.ui.window, &state.ui.space, &item, &folder)
            .unwrap();
        let entries = entries(&state);
        let folder_index = entries
            .iter()
            .position(|entry| matches!(entry, SpaceEntry::Folder { id, .. } if id == &folder))
            .expect("folder entry");
        assert_eq!(
            entries.get(folder_index + 1),
            Some(&SpaceEntry::Tab { id: item, depth: 1 })
        );
    }

    #[test]
    fn closing_a_rename_does_not_touch_the_document() {
        let mut state = configured();
        let mut tx = Tx::default();
        new_space(&mut state, &mut tx);
        let document = state.app.borrow_mut().document.clone();
        state.ui.spaces.rename.replace_text("unsaved");
        cancel_rename(&mut state, &mut tx);
        assert_eq!(state.app.borrow_mut().document, document);
        assert!(state.ui.spaces.target.is_none());
    }
}
