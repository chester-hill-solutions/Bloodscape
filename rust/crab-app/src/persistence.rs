//! The preview writes only its own disposable workspace. Store refusal happens
//! before CEF startup, and a failed flush prevents normal quit from losing edits.
use super::*;
use crab_state::{WindowMode, WorkspaceFileStore};
use std::time::Instant;

pub(super) struct Persistence {
    store: WorkspaceFileStore,
    saved: String,
    observed: String,
    deadline: Option<Instant>,
    pub error: Option<String>,
}

pub(super) fn validate_preview(document: &WorkspaceDocument) -> Result<(), String> {
    let workspace = document.workspace();
    let supported = workspace.windows.len() == 1
        && workspace.windows[0].mode == WindowMode::Normal
        && workspace.windows[0].spaces.len() == 1
        && workspace.profiles.len() == 1
        && workspace.profiles[0]
            .get("storageID")
            .and_then(|v| v.as_str())
            == Some("rust-browser-disposable")
        && workspace.profiles[0]
            .get("isIncognito")
            .and_then(|v| v.as_bool())
            == Some(false)
        && workspace.profiles[0]
            .get("isAgentProfile")
            .and_then(|v| v.as_bool())
            == Some(false);
    if supported {
        Ok(())
    } else {
        Err("This preview can restore only its own single-window disposable workspace; the file was preserved.".into())
    }
}

fn highest_counter(value: &serde_json::Value) -> u64 {
    match value {
        serde_json::Value::Object(map) => map
            .iter()
            .map(|(key, value)| {
                if key == "rawValue" {
                    value
                        .as_str()
                        .and_then(|s| s.strip_prefix("00000000-0000-4000-8000-"))
                        .and_then(|s| s.parse().ok())
                        .unwrap_or(0)
                } else {
                    highest_counter(value)
                }
            })
            .max()
            .unwrap_or(0),
        serde_json::Value::Array(values) => values.iter().map(highest_counter).max().unwrap_or(0),
        _ => 0,
    }
}

pub(super) fn attach(
    state: &mut State,
    store: WorkspaceFileStore,
    restored: Option<WorkspaceDocument>,
) -> Result<(), String> {
    if let Some(document) = restored {
        if profiles::enabled(state) {
            profiles::validate_product_persisted_document(state, &document)?;
        } else {
            validate_preview(&document)?;
        }
        let window = &document.workspace().windows[0];
        state.window = window.id.clone();
        state.space = if profiles::enabled(state) {
            window
                .active_space_id_for_selection()
                .cloned()
                .ok_or_else(|| {
                    "Profile preview has no active space; the file was preserved.".to_owned()
                })?
        } else {
            window.spaces[0].id.clone()
        };
        let highest = highest_counter(&document.to_value().map_err(|e| e.to_string())?);
        if highest >= 999_999_999_997 {
            return Err("Workspace ID sequence is exhausted".into());
        }
        state.next_id = (highest + 1).max(6);
        state.document = if profiles::enabled(state) {
            profiles::restore_product_document(state, document)?
        } else {
            document
        };
        if state
            .document
            .tabs(&state.window, &state.space)
            .unwrap_or_default()
            .is_empty()
        {
            let item = SidebarItemID::new(format!("00000000-0000-4000-8000-{:012}", state.next_id));
            let pane = PaneID::new(format!("00000000-0000-4000-8000-{:012}", state.next_id + 1));
            state.next_id += 2;
            state
                .document
                .open_tab(
                    &state.window,
                    &state.space,
                    pane,
                    item,
                    Some("New tab".into()),
                    Some(state.initial_url.clone()),
                    true,
                )
                .map_err(|e| e.to_string())?;
        }
        state.address.replace_text(
            state
                .document
                .current_url(&state.window)
                .unwrap_or("about:blank"),
        );
        eprintln!(
            "RUST_WORKSPACE_RESTORED tabs={}",
            state
                .document
                .tabs(&state.window, &state.space)
                .unwrap_or_default()
                .len()
        );
    }
    store.save(&state.document).map_err(|e| e.to_string())?;
    let saved = state.document.to_json().map_err(|e| e.to_string())?;
    state.persistence = Some(Persistence {
        store,
        observed: saved.clone(),
        saved,
        deadline: None,
        error: None,
    });
    Ok(())
}

pub(super) fn flush(state: &mut State) -> bool {
    let Some(persistence) = state.persistence.as_mut() else {
        return true;
    };
    let current = match state.document.to_json() {
        Ok(current) => current,
        Err(error) => {
            persistence.error = Some(error.to_string());
            return false;
        }
    };
    if current == persistence.saved {
        persistence.error = None;
        return true;
    }
    persistence.observed = current.clone();
    persistence.deadline = None;
    match persistence.store.save(&state.document) {
        Ok(()) => {
            persistence.saved = current;
            persistence.error = None;
            eprintln!("RUST_WORKSPACE_SAVED");
            true
        }
        Err(error) => {
            persistence.error = Some(error.to_string());
            false
        }
    }
}

pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    // Closing removes native resources and transient in-memory tabs; the full
    // restore checkpoint was saved before asking any page to close.
    if state.close_flow.window_closing() {
        return false;
    }
    let Ok(current) = state.document.to_json() else {
        return false;
    };
    let Some(persistence) = state.persistence.as_mut() else {
        return false;
    };
    let changed = current != persistence.observed;
    if changed {
        persistence.observed = current;
        persistence.deadline = Some(Instant::now() + Duration::from_millis(350));
    }
    let Some(deadline) = persistence.deadline else {
        return changed;
    };
    if deadline > Instant::now() {
        tx.wake_after(deadline.saturating_duration_since(Instant::now()));
        return changed;
    }
    flush(state);
    true
}

pub(super) fn retry(state: &mut State, tx: &mut Tx) {
    flush(state);
    tx.wake_after(Duration::from_millis(1));
}

pub(super) fn status(state: &State) -> String {
    if profiles::is_private_active(state) {
        return "Private · Session only".into();
    }
    if profiles::is_agent_active(state) {
        return "Agent tabs · Session only".into();
    }
    match state.persistence.as_ref() {
        Some(p) if p.error.is_some() => format!("Unsaved changes · {}", p.error.as_ref().unwrap()),
        Some(p) if p.deadline.is_some() => "Saving locally…".into(),
        Some(_) => "Saved locally".into(),
        None => "Session only".into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn restored_ids_include_opaque_archive_and_retained_ids() {
        let value = serde_json::json!({"archive":[{"id":{"rawValue":"00000000-0000-4000-8000-000000000991"}}],"retainedAgentTabIDs":[{"rawValue":"00000000-0000-4000-8000-000000000999"}]});
        assert_eq!(highest_counter(&value), 999);
    }

    #[test]
    fn accepted_quit_preserves_restore_checkpoint_and_stay_saves_remaining_tabs() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-checkpoint-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let file = path.join("workspace-v7.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        attach(
            &mut state,
            WorkspaceFileStore::acquire(&file).unwrap(),
            None,
        )
        .unwrap();
        state
            .document
            .open_tab(
                &state.window,
                &state.space,
                PaneID::new("pane-next"),
                SidebarItemID::new("tab-next"),
                Some("Next".into()),
                Some("https://example.invalid/".into()),
                true,
            )
            .unwrap();
        let items = state.document.tabs(&state.window, &state.space).unwrap();
        for (index, tab) in items.iter().enumerate() {
            state
                .browsers
                .insert(tab.id.clone(), BrowserId(index as i32 + 1));
        }
        request_close(&mut state, &mut Tx::default());
        assert_eq!(
            state
                .persistence
                .as_ref()
                .unwrap()
                .store
                .load()
                .unwrap()
                .unwrap()
                .tabs(&state.window, &state.space)
                .unwrap()
                .len(),
            2
        );
        let accepted = state.close_flow.pending().unwrap().clone();
        commit_closed_tab(&mut state, &accepted);
        poll(&mut state, &mut Tx::default());
        // Accepted native closures do not destroy the pre-quit disk checkpoint.
        assert_eq!(
            state
                .persistence
                .as_ref()
                .unwrap()
                .store
                .load()
                .unwrap()
                .unwrap()
                .tabs(&state.window, &state.space)
                .unwrap()
                .len(),
            2
        );
        advance_close(&mut state);
        let stayed = state.close_flow.pending().unwrap().clone();
        assert!(state.close_flow.cancel(&stayed));
        assert!(flush(&mut state));
        let restored = state
            .persistence
            .as_ref()
            .unwrap()
            .store
            .load()
            .unwrap()
            .unwrap();
        let tabs = restored.tabs(&state.window, &state.space).unwrap();
        assert_eq!(tabs.len(), 1);
        assert_eq!(tabs[0].id, stayed);
        drop(state);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn profile_restore_uses_active_space_and_keeps_legacy_validator_strict() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-profile-restore-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let file = path.join("workspace-v7.json");
        let mut configured = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut configured).unwrap();
        let mut value = configured.document.to_value().unwrap();
        value["document"]["windows"][0]["activeSpaceID"] =
            serde_json::json!({"rawValue": "sp_rust_profile_b"});
        let restored = WorkspaceDocument::from_value(value).unwrap();
        assert!(validate_preview(&restored).is_err());
        let store = WorkspaceFileStore::acquire(&file).unwrap();
        store.save(&restored).unwrap();

        let mut startup = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut startup).unwrap();
        attach(&mut startup, store, Some(restored)).unwrap();
        assert_eq!(startup.space.as_str(), "sp_rust_profile_b");
        assert_eq!(
            startup.document.current_url(&startup.window),
            Some("https://example.test/")
        );
        drop(startup);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn private_restore_drops_session_data_and_injects_a_fresh_blank_space() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-private-restore-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let file = path.join("workspace-v7.json");
        let mut original = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/start".into(),
        );
        profiles::configure_private(&mut original).unwrap();
        let private_space = original.profile_ui.private_space_id.clone().unwrap();
        let original_private_profile = original.profile_ui.private_profile_id.clone().unwrap();
        let original_private_tab = original
            .document
            .tabs(&original.window, &private_space)
            .unwrap()[0]
            .id
            .clone();
        original
            .document
            .open_tab(
                &original.window,
                &SpaceID::new("sp_rust_profile_a"),
                PaneID::new("00000000-0000-4000-8000-000000000011"),
                SidebarItemID::new("00000000-0000-4000-8000-000000000012"),
                Some("A extra tab".into()),
                Some("https://a-extra.example/".into()),
                true,
            )
            .unwrap();
        original.draft.replace_text("private draft secret");
        let mut document_value = original.document.to_value().unwrap();
        document_value["document"]["windows"][0]["activeSpaceID"] =
            serde_json::json!({"rawValue": private_space.as_str()});
        document_value["document"]["windows"][0]["spaces"][2]["unpinned"][0]["content"]["value"]
            ["url"] = serde_json::json!("https://private-secret.example/private-path");
        original.document = WorkspaceDocument::from_value(document_value).unwrap();

        let store = WorkspaceFileStore::acquire(&file).unwrap();
        store.save(&original.document).unwrap();
        let disk = std::fs::read_to_string(&file).unwrap();
        assert!(!disk.contains("private-secret.example"));
        assert!(!disk.contains("private draft secret"));
        assert!(!disk.contains(original_private_profile.as_str()));
        assert!(!disk.contains(original_private_tab.as_str()));
        let restored = store.load().unwrap().unwrap();
        profiles::validate_private_persisted_document(&restored).unwrap();
        assert_eq!(
            restored.workspace().windows[0]
                .active_space_id_for_selection()
                .unwrap()
                .as_str(),
            "sp_rust_profile_a"
        );
        assert_eq!(
            restored
                .tabs(
                    &WindowID::new("ws_rust_profiles"),
                    &SpaceID::new("sp_rust_profile_a")
                )
                .unwrap()
                .len(),
            2
        );

        let mut startup = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/start".into(),
        );
        profiles::configure_private(&mut startup).unwrap();
        attach(&mut startup, store, Some(restored)).unwrap();
        assert_eq!(startup.space.as_str(), "sp_rust_profile_a");
        assert!(startup.draft.text.is_empty());
        let fresh_private_space = startup.profile_ui.private_space_id.clone().unwrap();
        assert_ne!(fresh_private_space, private_space);
        let fresh_private_profile = startup.profile_ui.private_profile_id.as_deref().unwrap();
        assert_ne!(fresh_private_profile, original_private_profile);
        let private_tabs = startup
            .document
            .tabs(&startup.window, &fresh_private_space)
            .unwrap();
        assert_eq!(private_tabs.len(), 1);
        assert_ne!(private_tabs[0].id, original_private_tab);
        assert_eq!(private_tabs[0].url.as_deref(), Some("about:blank"));
        assert_eq!(
            startup
                .document
                .tabs(&startup.window, &SpaceID::new("sp_rust_profile_a"))
                .unwrap()
                .len(),
            2
        );
        assert_eq!(status(&startup), "Saved locally");
        startup.space = fresh_private_space;
        assert_eq!(status(&startup), "Private · Session only");
        drop(startup);
        drop(original);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn combined_agent_private_restore_uses_one_projection_and_refreshes_agent_tabs() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-combined-profiles-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let file = path.join("workspace-v7.json");
        let mut original = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/start".into(),
        );
        profiles::configure_product(&mut original, true, true).unwrap();
        let private_space = original.profile_ui.private_space_id.clone().unwrap();
        let private_profile = original.profile_ui.private_profile_id.clone().unwrap();
        let agent_space = original.profile_ui.agent_space_id.clone().unwrap();
        let agent_profile = original.profile_ui.agent_profile_id.clone().unwrap();
        let retained_agent_item = original
            .document
            .tabs(&original.window, &agent_space)
            .unwrap()[0]
            .id
            .clone();
        let mut value = original.document.to_value().unwrap();
        value["document"]["retainedAgentTabIDs"] = serde_json::json!([
            {"rawValue": retained_agent_item.as_str()}
        ]);
        value["document"]["windows"][0]["activeSpaceID"] =
            serde_json::json!({"rawValue": private_space.as_str()});
        let spaces = value["document"]["windows"][0]["spaces"]
            .as_array_mut()
            .unwrap();
        let private = spaces
            .iter_mut()
            .find(|space| space["profileID"]["rawValue"].as_str() == Some(private_profile.as_str()))
            .unwrap();
        private["unpinned"][0]["content"]["value"]["url"] =
            serde_json::json!("https://private-secret.example/private");
        original.document = WorkspaceDocument::from_value(value).unwrap();
        original.space = private_space.clone();
        original.draft.replace_text("private draft secret");

        let store = WorkspaceFileStore::acquire(&file).unwrap();
        store.save(&original.document).unwrap();
        let disk = std::fs::read_to_string(&file).unwrap();
        assert!(!disk.contains("private-secret.example"));
        assert!(!disk.contains("private draft secret"));
        assert!(!disk.contains(private_profile.as_str()));
        assert!(disk.contains(agent_profile.as_str()));
        assert!(disk.contains(retained_agent_item.as_str()));

        let restored = store.load().unwrap().unwrap();
        profiles::validate_product_persisted_document(&original, &restored).unwrap();
        assert_eq!(restored.workspace().profiles.len(), 3);
        assert_eq!(
            restored
                .tabs(&original.window, &agent_space)
                .unwrap()
                .iter()
                .map(|tab| tab.id.as_str())
                .collect::<Vec<_>>(),
            [retained_agent_item.as_str()]
        );
        assert_eq!(
            restored.workspace().windows[0]
                .active_space_id_for_selection()
                .unwrap()
                .as_str(),
            "sp_rust_profile_a"
        );

        let mut startup = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/start".into(),
        );
        profiles::configure_product(&mut startup, true, true).unwrap();
        attach(&mut startup, store, Some(restored)).unwrap();
        assert_eq!(startup.space.as_str(), "sp_rust_profile_a");
        assert!(startup.draft.text.is_empty());
        assert_eq!(
            startup.profile_ui.agent_profile_id.as_deref(),
            Some(agent_profile.as_str())
        );
        assert_ne!(
            startup.profile_ui.private_profile_id.as_deref(),
            Some(private_profile.as_str())
        );
        let agent_tabs = startup
            .document
            .tabs(&startup.window, &agent_space)
            .unwrap();
        assert_eq!(agent_tabs.len(), 2);
        assert!(agent_tabs.iter().any(|tab| tab.id == retained_agent_item));
        assert!(agent_tabs.iter().any(|tab| {
            tab.id != retained_agent_item && tab.url.as_deref() == Some("about:blank")
        }));
        let fresh_private_space = startup.profile_ui.private_space_id.clone().unwrap();
        assert_ne!(fresh_private_space, private_space);
        let private_tabs = startup
            .document
            .tabs(&startup.window, &fresh_private_space)
            .unwrap();
        assert_eq!(private_tabs.len(), 1);
        assert_eq!(private_tabs[0].url.as_deref(), Some("about:blank"));
        assert_eq!(status(&startup), "Saved locally");
        drop(startup);
        drop(original);
        std::fs::remove_dir_all(path).unwrap();
    }
}
