//! One writer for the person's workspace. Store refusal happens before CEF
//! startup, and a failed flush prevents normal quit from losing edits.
use super::*;
use crab_state::{
    Bookmarks, BookmarksFileStore, DEFAULT_BOOKMARK_LIMIT, DEFAULT_DOWNLOAD_LIMIT,
    DEFAULT_HISTORY_LIMIT, Downloads, DownloadsFileStore, History, HistoryFileStore, Settings,
    SettingsFileStore, WorkspaceFileStore,
};
use std::time::Instant;

struct HistoryWriter {
    store: HistoryFileStore,
    saved: String,
    observed: String,
}

struct BookmarksWriter {
    store: BookmarksFileStore,
    saved: String,
    observed: String,
}

struct DownloadsWriter {
    store: DownloadsFileStore,
    saved: String,
    observed: String,
}

struct SettingsWriter {
    store: SettingsFileStore,
    saved: String,
    observed: String,
    error: Option<String>,
}

pub(super) struct Persistence {
    store: WorkspaceFileStore,
    saved: String,
    observed: String,
    /// History is convenience state: a failed write is logged and retried, and
    /// it never blocks the workspace save or a normal quit.
    history: Option<HistoryWriter>,
    bookmarks: Option<BookmarksWriter>,
    downloads: Option<DownloadsWriter>,
    settings: Option<SettingsWriter>,
    deadline: Option<Instant>,
    pub error: Option<String>,
}

fn history_json(history: &History) -> Result<String, String> {
    serde_json::to_string(&history.to_value()).map_err(|error| error.to_string())
}

fn bookmarks_json(bookmarks: &Bookmarks) -> Result<String, String> {
    serde_json::to_string(&bookmarks.to_value()).map_err(|error| error.to_string())
}

fn downloads_json(downloads: &Downloads) -> Result<String, String> {
    serde_json::to_string(&downloads.to_value()).map_err(|error| error.to_string())
}

fn settings_json(settings: &Settings) -> Result<String, String> {
    serde_json::to_string(settings).map_err(|error| error.to_string())
}

/// Loads app-wide settings. The store owns missing and corrupt-file handling;
/// a load error is logged and falls back to defaults instead of aborting launch.
pub(super) fn attach_settings(state: &mut State, mut store: SettingsFileStore) {
    let settings = match store.load() {
        Ok(settings) => settings,
        Err(error) => {
            eprintln!("RUST_SETTINGS_LOAD_FAILED {error}");
            Settings::default()
        }
    };
    if let Some(warning) = store.warning() {
        eprintln!("RUST_SETTINGS_WARNING {warning}");
        if state.ui.notice.is_empty() {
            state.ui.notice = warning.to_owned();
        }
    }
    let saved = settings_json(&settings).unwrap_or_else(|_| "{}".into());
    state.app.borrow_mut().settings = settings;
    let mut app = state.app.borrow_mut();
    if let Some(persistence) = app.persistence.as_mut() {
        persistence.settings = Some(SettingsWriter {
            store,
            saved: saved.clone(),
            observed: saved,
            error: None,
        });
    } else {
        eprintln!("RUST_SETTINGS_WRITER_NOT_ATTACHED");
    }
}

/// Loads the download record and gives it the same one-writer home.
pub(super) fn attach_downloads(
    state: &mut State,
    mut store: DownloadsFileStore,
) -> Result<(), String> {
    let downloads = store
        .load(DEFAULT_DOWNLOAD_LIMIT)
        .map_err(|error| error.to_string())?;
    if let Some(warning) = store.warning() {
        eprintln!("RUST_DOWNLOADS_WARNING {warning}");
    }
    let saved = downloads_json(&downloads)?;
    state.app.borrow_mut().downloads = downloads;
    let mut app = state.app.borrow_mut();
    let Some(persistence) = app.persistence.as_mut() else {
        return Err("downloads must attach after the workspace writer".into());
    };
    persistence.downloads = Some(DownloadsWriter {
        store,
        observed: saved.clone(),
        saved,
    });
    Ok(())
}

/// Loads saved pages and gives them the same one-writer home as the workspace.
pub(super) fn attach_bookmarks(
    state: &mut State,
    mut store: BookmarksFileStore,
) -> Result<(), String> {
    let bookmarks = store
        .load(DEFAULT_BOOKMARK_LIMIT)
        .map_err(|error| error.to_string())?;
    if let Some(warning) = store.warning() {
        eprintln!("RUST_BOOKMARKS_WARNING {warning}");
    }
    let saved = bookmarks_json(&bookmarks)?;
    state.app.borrow_mut().bookmarks = bookmarks;
    let mut app = state.app.borrow_mut();
    let Some(persistence) = app.persistence.as_mut() else {
        return Err("bookmarks must attach after the workspace writer".into());
    };
    persistence.bookmarks = Some(BookmarksWriter {
        store,
        observed: saved.clone(),
        saved,
    });
    Ok(())
}

/// Loads the visit log and gives it the same one-writer home as the workspace.
pub(super) fn attach_history(state: &mut State, store: HistoryFileStore) -> Result<(), String> {
    let history = store
        .load(DEFAULT_HISTORY_LIMIT)
        .map_err(|error| error.to_string())?;
    let saved = history_json(&history)?;
    state.app.borrow_mut().history = history;
    let mut app = state.app.borrow_mut();
    let Some(persistence) = app.persistence.as_mut() else {
        return Err("history must attach after the workspace writer".into());
    };
    persistence.history = Some(HistoryWriter {
        store,
        observed: saved.clone(),
        saved,
    });
    Ok(())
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
        profiles::validate_product_persisted_document(&document)?;
        let window = &document.workspace().windows[0];
        state.ui.window = window.id.clone();
        state.ui.space = window
            .active_space_id_for_selection()
            .cloned()
            .ok_or_else(|| {
                "The saved workspace has no active space; the file was preserved.".to_owned()
            })?;
        let highest = highest_counter(&document.to_value().map_err(|e| e.to_string())?);
        if highest >= 999_999_999_997 {
            return Err("Workspace ID sequence is exhausted".into());
        }
        state.app.borrow_mut().next_id = (highest + 1).max(6);
        state.app.borrow_mut().document = profiles::restore_product_document(state, document)?;
        if state
            .app
            .borrow_mut()
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap_or_default()
            .is_empty()
        {
            let initial_url = state.app.borrow().initial_url.clone();
            let item = SidebarItemID::new(format!(
                "00000000-0000-4000-8000-{:012}",
                state.app.borrow_mut().next_id
            ));
            let pane = PaneID::new(format!(
                "00000000-0000-4000-8000-{:012}",
                state.app.borrow_mut().next_id + 1
            ));
            state.app.borrow_mut().next_id += 2;
            state
                .app
                .borrow_mut()
                .document
                .open_tab(
                    &state.ui.window,
                    &state.ui.space,
                    pane,
                    item,
                    Some("New tab".into()),
                    Some(initial_url),
                    true,
                )
                .map_err(|e| e.to_string())?;
        }
        state.ui.address.replace_text(
            state
                .app
                .borrow_mut()
                .document
                .current_url(&state.ui.window)
                .unwrap_or("about:blank"),
        );
        eprintln!(
            "RUST_WORKSPACE_RESTORED tabs={}",
            state
                .app
                .borrow_mut()
                .document
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap_or_default()
                .len()
        );
    }
    let document = state.app.borrow().document.clone();
    store.save(&document).map_err(|e| e.to_string())?;
    let saved = document.to_json().map_err(|e| e.to_string())?;
    state.app.borrow_mut().persistence = Some(Persistence {
        store,
        observed: saved.clone(),
        saved,
        history: None,
        bookmarks: None,
        downloads: None,
        settings: None,
        deadline: None,
        error: None,
    });
    Ok(())
}

pub(super) fn flush(state: &mut State) -> bool {
    let (document, history, bookmarks, downloads, settings) = {
        let app = state.app.borrow();
        (
            app.document.clone(),
            app.history.clone(),
            app.bookmarks.clone(),
            app.downloads.clone(),
            app.settings.clone(),
        )
    };
    let document_json = document.to_json();
    let history_json = history_json(&history);
    let bookmarks_json = bookmarks_json(&bookmarks);
    let downloads_json = downloads_json(&downloads);
    let settings_json = settings_json(&settings);
    let mut app = state.app.borrow_mut();
    let Some(persistence) = app.persistence.as_mut() else {
        return true;
    };
    // The workspace and history are separate files: either can be dirty alone,
    // so neither write depends on the other having changed.
    let mut ok = true;
    match document_json {
        Ok(current) if current != persistence.saved => {
            persistence.observed = current.clone();
            match persistence.store.save(&document) {
                Ok(()) => {
                    persistence.saved = current;
                    persistence.error = None;
                    eprintln!("RUST_WORKSPACE_SAVED");
                }
                Err(error) => {
                    persistence.error = Some(error.to_string());
                    ok = false;
                }
            }
        }
        Ok(_) => persistence.error = None,
        Err(error) => {
            persistence.error = Some(error.to_string());
            ok = false;
        }
    }
    if let Ok(current) = history_json {
        if let Some(writer) = persistence.history.as_mut() {
            if current != writer.saved {
                match writer.store.save(&history) {
                    Ok(()) => {
                        writer.saved = current;
                        eprintln!("RUST_HISTORY_SAVED");
                    }
                    Err(error) => {
                        // History is convenience state; keep the workspace write
                        // result and retry on the next flush.
                        eprintln!("RUST_HISTORY_SAVE_FAILED {error}");
                    }
                }
            }
        }
    }
    if let Ok(current) = bookmarks_json {
        if let Some(writer) = persistence.bookmarks.as_mut() {
            if current != writer.saved {
                match writer.store.save(&bookmarks) {
                    Ok(()) => {
                        writer.saved = current;
                        eprintln!("RUST_BOOKMARKS_SAVED");
                    }
                    Err(error) => {
                        eprintln!("RUST_BOOKMARKS_SAVE_FAILED {error}");
                    }
                }
            }
        }
    }
    if let Ok(current) = downloads_json {
        if let Some(writer) = persistence.downloads.as_mut() {
            if current != writer.saved {
                match writer.store.save(&downloads) {
                    Ok(()) => {
                        writer.saved = current;
                        eprintln!("RUST_DOWNLOADS_SAVED");
                    }
                    Err(error) => {
                        eprintln!("RUST_DOWNLOADS_SAVE_FAILED {error}");
                    }
                }
            }
        }
    }
    if let Ok(current) = settings_json {
        if let Some(writer) = persistence.settings.as_mut() {
            if current != writer.saved {
                match writer.store.save(&settings) {
                    Ok(()) => {
                        writer.saved = current;
                        writer.error = None;
                        eprintln!("RUST_SETTINGS_SAVED");
                    }
                    Err(error) => {
                        writer.error = Some(error.to_string());
                        eprintln!("RUST_SETTINGS_SAVE_FAILED {error}");
                    }
                }
            }
        }
    }
    persistence.deadline = None;
    ok
}

pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    // Closing removes native resources and transient in-memory tabs; the full
    // restore checkpoint was saved before asking any page to close.
    if state.ui.close_flow.window_closing() {
        return false;
    }
    let (document_json, history_json, bookmarks_json, downloads_json, settings_json) = {
        let app = state.app.borrow();
        (
            app.document.to_json(),
            history_json(&app.history),
            bookmarks_json(&app.bookmarks),
            downloads_json(&app.downloads),
            settings_json(&app.settings),
        )
    };
    let Ok(current) = document_json else {
        return false;
    };
    let history_current = history_json.ok();
    let bookmarks_current = bookmarks_json.ok();
    let downloads_current = downloads_json.ok();
    let settings_current = settings_json.ok();
    let (changed, flush_now, deadline) = {
        let mut app = state.app.borrow_mut();
        let Some(persistence) = app.persistence.as_mut() else {
            return false;
        };
        let workspace_changed = current != persistence.observed;
        let history_changed = history_current.as_deref().is_some_and(|current| {
            persistence
                .history
                .as_ref()
                .is_some_and(|writer| writer.observed != current)
        });
        let bookmarks_changed = bookmarks_current.as_deref().is_some_and(|current| {
            persistence
                .bookmarks
                .as_ref()
                .is_some_and(|writer| writer.observed != current)
        });
        let downloads_changed = downloads_current.as_deref().is_some_and(|current| {
            persistence
                .downloads
                .as_ref()
                .is_some_and(|writer| writer.observed != current)
        });
        let settings_changed = settings_current.as_deref().is_some_and(|current| {
            persistence
                .settings
                .as_ref()
                .is_some_and(|writer| writer.observed != current)
        });
        if workspace_changed {
            persistence.observed = current;
        }
        if history_changed {
            if let (Some(writer), Some(current)) =
                (persistence.history.as_mut(), history_current.as_deref())
            {
                writer.observed = current.to_owned();
            }
        }
        if bookmarks_changed {
            if let (Some(writer), Some(current)) =
                (persistence.bookmarks.as_mut(), bookmarks_current.as_deref())
            {
                writer.observed = current.to_owned();
            }
        }
        if downloads_changed {
            if let (Some(writer), Some(current)) =
                (persistence.downloads.as_mut(), downloads_current.as_deref())
            {
                writer.observed = current.to_owned();
            }
        }
        if settings_changed {
            if let (Some(writer), Some(current)) =
                (persistence.settings.as_mut(), settings_current.as_deref())
            {
                writer.observed = current.to_owned();
            }
        }
        let changed = workspace_changed
            || history_changed
            || bookmarks_changed
            || downloads_changed
            || settings_changed;
        if history_changed || bookmarks_changed || downloads_changed || settings_changed {
            // These change rarely and are small; write them now instead of waiting
            // on a wake an idle window may never get. Workspace edits keep the
            // debounce below.
            (true, true, None)
        } else {
            if changed {
                persistence.deadline = Some(Instant::now() + Duration::from_millis(350));
            }
            (changed, false, persistence.deadline)
        }
    };
    if flush_now {
        flush(state);
        return true;
    }
    let Some(deadline) = deadline else {
        return changed;
    };
    if deadline > Instant::now() {
        tx.wake_after(deadline.saturating_duration_since(Instant::now()));
        return changed;
    }
    flush(state);
    true
}

pub(super) fn settings_error(state: &State) -> Option<String> {
    state
        .app
        .borrow()
        .persistence
        .as_ref()
        .and_then(|persistence| persistence.settings.as_ref())
        .and_then(|writer| writer.error.clone())
}

/// Test-only: the words the About row would show for the current store state.
#[cfg(test)]
pub(super) fn status(state: &State) -> String {
    if profiles::is_private_active(state) {
        return "Private · Session only".into();
    }
    if profiles::is_agent_active(state) {
        return "Agent tabs · Session only".into();
    }
    match state.app.borrow().persistence.as_ref() {
        Some(p) if p.error.is_some() => format!("Unsaved changes · {}", p.error.as_ref().unwrap()),
        Some(p)
            if p.settings
                .as_ref()
                .is_some_and(|writer| writer.error.is_some()) =>
        {
            format!(
                "Settings not saved · {}",
                p.settings
                    .as_ref()
                    .and_then(|writer| writer.error.as_deref())
                    .unwrap_or_default()
            )
        }
        Some(p) if p.deadline.is_some() => "Saving locally…".into(),
        Some(_) => "Saved locally".into(),
        None => "Session only".into(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_startup_defaults_when_absent_and_quarantines_corrupt_files() {
        let root = std::env::temp_dir().join(format!(
            "crab-rune-settings-startup-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let settings_file = root.join("settings.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        attach(
            &mut state,
            WorkspaceFileStore::acquire(root.join("workspace-v7.json")).unwrap(),
            None,
        )
        .unwrap();
        attach_settings(
            &mut state,
            SettingsFileStore::acquire(&settings_file).unwrap(),
        );
        assert_eq!(state.app.borrow().settings, Settings::default());
        assert!(!settings_file.exists());

        std::fs::write(&settings_file, b"{not valid json").unwrap();
        attach_settings(
            &mut state,
            SettingsFileStore::acquire(&settings_file).unwrap(),
        );
        assert_eq!(state.app.borrow().settings, Settings::default());
        assert!(!settings_file.exists());
        assert!(
            std::fs::read_dir(&root)
                .unwrap()
                .filter_map(Result::ok)
                .any(|entry| entry
                    .file_name()
                    .to_string_lossy()
                    .starts_with("settings.json.corrupt-")),
            "the store must quarantine, not discard, corrupt settings"
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn settings_changes_flush_and_reload_through_the_file_store() {
        let root = std::env::temp_dir().join(format!(
            "crab-rune-settings-roundtrip-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let settings_file = root.join("settings.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        attach(
            &mut state,
            WorkspaceFileStore::acquire(root.join("workspace-v7.json")).unwrap(),
            None,
        )
        .unwrap();
        attach_settings(
            &mut state,
            SettingsFileStore::acquire(&settings_file).unwrap(),
        );
        {
            let mut app = state.app.borrow_mut();
            app.settings
                .set_search_template("https://search.example/?q=%s")
                .unwrap();
            app.settings.set_default_zoom(1.4).unwrap();
        }
        assert!(flush(&mut state));
        let loaded = SettingsFileStore::acquire(&settings_file)
            .unwrap()
            .load()
            .unwrap();
        assert_eq!(loaded.search_template, "https://search.example/?q=%s");
        assert_eq!(loaded.default_zoom, 1.4);
        std::fs::remove_dir_all(root).unwrap();
    }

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
            .app
            .borrow_mut()
            .document
            .open_tab(
                &state.ui.window,
                &state.ui.space,
                PaneID::new("pane-next"),
                SidebarItemID::new("tab-next"),
                Some("Next".into()),
                Some("https://example.invalid/".into()),
                true,
            )
            .unwrap();
        let items = state
            .app
            .borrow_mut()
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap();
        for (index, tab) in items.iter().enumerate() {
            state
                .ui
                .browsers
                .insert(tab.id.clone(), BrowserId(index as i32 + 1));
        }
        request_close(&mut state, &mut Tx::default());
        assert_eq!(
            state
                .app
                .borrow_mut()
                .persistence
                .as_ref()
                .unwrap()
                .store
                .load()
                .unwrap()
                .unwrap()
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .len(),
            2
        );
        let accepted = state.ui.close_flow.pending().unwrap().clone();
        commit_closed_tab(&mut state, &accepted);
        poll(&mut state, &mut Tx::default());
        // Accepted native closures do not destroy the pre-quit disk checkpoint.
        assert_eq!(
            state
                .app
                .borrow_mut()
                .persistence
                .as_ref()
                .unwrap()
                .store
                .load()
                .unwrap()
                .unwrap()
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .len(),
            2
        );
        advance_close(&mut state);
        let stayed = state.ui.close_flow.pending().unwrap().clone();
        assert!(state.ui.close_flow.cancel(&stayed));
        assert!(flush(&mut state));
        let restored = state
            .app
            .borrow_mut()
            .persistence
            .as_ref()
            .unwrap()
            .store
            .load()
            .unwrap()
            .unwrap();
        let tabs = restored.tabs(&state.ui.window, &state.ui.space).unwrap();
        assert_eq!(tabs.len(), 1);
        assert_eq!(tabs[0].id, stayed);
        drop(state);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn profile_restore_uses_the_saved_active_space() {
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
        let mut tx = Tx::default();
        profiles::configure(&mut configured).unwrap();
        profiles::add_profile(&mut configured, "Work", &mut tx).unwrap();
        let work_space = configured.ui.space.as_str().to_owned();
        let mut value = configured.app.borrow_mut().document.to_value().unwrap();
        value["document"]["windows"][0]["activeSpaceID"] =
            serde_json::json!({"rawValue": work_space.clone()});
        let restored = WorkspaceDocument::from_value(value).unwrap();
        let store = WorkspaceFileStore::acquire(&file).unwrap();
        store.save(&restored).unwrap();

        let mut startup = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut startup).unwrap();
        attach(&mut startup, store, Some(restored)).unwrap();
        assert_eq!(startup.ui.space.as_str(), work_space);
        assert_eq!(
            startup
                .app
                .borrow_mut()
                .document
                .current_url(&startup.ui.window),
            Some("https://example.test/")
        );
        drop(startup);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn restore_recreates_a_tab_when_the_active_space_is_empty() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-empty-active-space-{}-{}",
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
            "https://restored.example/".into(),
        );
        profiles::configure(&mut state).unwrap();
        let mut value = state.app.borrow().document.to_value().unwrap();
        let space = &mut value["document"]["windows"][0]["spaces"][0];
        space["topApps"] = serde_json::json!([]);
        space["pinned"] = serde_json::json!([]);
        space["unpinned"] = serde_json::json!([]);
        space["folders"] = serde_json::json!([]);
        space["content"] = serde_json::json!([]);
        space["activePaneID"] = serde_json::Value::Null;
        let restored = WorkspaceDocument::from_value(value).unwrap();
        let store = WorkspaceFileStore::acquire(&file).unwrap();

        attach(&mut state, store, Some(restored)).unwrap();
        let tabs = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap();
        assert_eq!(tabs.len(), 1);
        assert_eq!(tabs[0].url.as_deref(), Some("https://restored.example/"));
        drop(state);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn a_history_only_change_is_flushed_without_touching_the_workspace() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-history-flush-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let workspace_file = path.join("workspace-v7.json");
        let history_file = path.join("history.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut state).unwrap();
        let store = WorkspaceFileStore::acquire(&workspace_file).unwrap();
        attach(&mut state, store, None).unwrap();
        let history_store = crab_state::HistoryFileStore::acquire(&history_file).unwrap();
        attach_history(&mut state, history_store).unwrap();

        // A visit alone must reach disk: the workspace did not change.
        state
            .app
            .borrow_mut()
            .history
            .record("https://visited.example/", "Visited", None, 1.0);
        assert!(flush(&mut state));
        let written = std::fs::read_to_string(&history_file).unwrap();
        assert!(written.contains("https://visited.example/"));
        drop(state);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn a_bookmark_only_change_is_flushed_without_touching_the_workspace() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-bookmark-flush-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let workspace_file = path.join("workspace-v7.json");
        let bookmarks_file = path.join("bookmarks.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut state).unwrap();
        let store = WorkspaceFileStore::acquire(&workspace_file).unwrap();
        attach(&mut state, store, None).unwrap();
        let bookmarks_store = crab_state::BookmarksFileStore::acquire(&bookmarks_file).unwrap();
        attach_bookmarks(&mut state, bookmarks_store).unwrap();

        state
            .app
            .borrow_mut()
            .bookmarks
            .add("https://saved.example/", "Saved", None, 1.0);
        assert!(flush(&mut state));
        let written = std::fs::read_to_string(&bookmarks_file).unwrap();
        assert!(written.contains("https://saved.example/"));
        drop(state);
        std::fs::remove_dir_all(path).unwrap();
    }

    #[test]
    fn poll_writes_a_bookmark_change_without_waiting_for_another_event() {
        let path = std::env::temp_dir().join(format!(
            "crab-rune-bookmark-poll-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let workspace_file = path.join("workspace-v7.json");
        let bookmarks_file = path.join("bookmarks.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut state).unwrap();
        let store = WorkspaceFileStore::acquire(&workspace_file).unwrap();
        attach(&mut state, store, None).unwrap();
        let bookmarks_store = crab_state::BookmarksFileStore::acquire(&bookmarks_file).unwrap();
        attach_bookmarks(&mut state, bookmarks_store).unwrap();

        state
            .app
            .borrow_mut()
            .bookmarks
            .add("https://saved.example/", "Saved", None, 1.0);
        // One poll must be enough: an idle window may get no later wake.
        poll(&mut state, &mut Tx::default());
        assert!(bookmarks_file.exists());
        assert!(
            std::fs::read_to_string(&bookmarks_file)
                .unwrap()
                .contains("https://saved.example/")
        );
        drop(state);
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
        profiles::configure_product(&mut original, true, false).unwrap();
        let private_space = original
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        let original_private_profile = original
            .app
            .borrow_mut()
            .profile_ui
            .private_profile_id
            .clone()
            .unwrap();
        let original_private_tab = original
            .app
            .borrow_mut()
            .document
            .tabs(&original.ui.window, &private_space)
            .unwrap()[0]
            .id
            .clone();
        original
            .app
            .borrow_mut()
            .document
            .open_tab(
                &original.ui.window,
                &SpaceID::new("sp_rust_personal"),
                PaneID::new("00000000-0000-4000-8000-000000000011"),
                SidebarItemID::new("00000000-0000-4000-8000-000000000012"),
                Some("A extra tab".into()),
                Some("https://a-extra.example/".into()),
                true,
            )
            .unwrap();
        original.ui.draft.replace_text("private draft secret");
        let mut document_value = original.app.borrow_mut().document.to_value().unwrap();
        document_value["document"]["windows"][0]["activeSpaceID"] =
            serde_json::json!({"rawValue": private_space.as_str()});
        let spaces = document_value["document"]["windows"][0]["spaces"]
            .as_array_mut()
            .unwrap();
        let private = spaces
            .iter_mut()
            .find(|space| {
                space["profileID"]["rawValue"].as_str() == Some(original_private_profile.as_str())
            })
            .unwrap();
        private["unpinned"][0]["content"]["value"]["url"] =
            serde_json::json!("https://private-secret.example/private-path");
        original.app.borrow_mut().document = WorkspaceDocument::from_value(document_value).unwrap();

        let store = WorkspaceFileStore::acquire(&file).unwrap();
        store.save(&original.app.borrow_mut().document).unwrap();
        let disk = std::fs::read_to_string(&file).unwrap();
        assert!(!disk.contains("private-secret.example"));
        assert!(!disk.contains("private draft secret"));
        assert!(!disk.contains(original_private_profile.as_str()));
        assert!(!disk.contains(original_private_tab.as_str()));
        let restored = store.load().unwrap().unwrap();
        profiles::validate_product_persisted_document(&restored).unwrap();
        assert_eq!(
            restored.workspace().windows[0]
                .active_space_id_for_selection()
                .unwrap()
                .as_str(),
            "sp_rust_personal"
        );
        assert_eq!(
            restored
                .tabs(
                    &WindowID::new("ws_rust_profiles"),
                    &SpaceID::new("sp_rust_personal")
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
        profiles::configure_product(&mut startup, true, false).unwrap();
        attach(&mut startup, store, Some(restored)).unwrap();
        assert_eq!(startup.ui.space.as_str(), "sp_rust_personal");
        assert!(startup.ui.draft.text.is_empty());
        let fresh_private_space = startup
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        assert_ne!(fresh_private_space, private_space);
        let fresh_private_profile = startup
            .app
            .borrow()
            .profile_ui
            .private_profile_id
            .clone()
            .unwrap();
        assert_ne!(fresh_private_profile, original_private_profile);
        let private_tabs = startup
            .app
            .borrow_mut()
            .document
            .tabs(&startup.ui.window, &fresh_private_space)
            .unwrap();
        assert_eq!(private_tabs.len(), 1);
        assert_ne!(private_tabs[0].id, original_private_tab);
        assert_eq!(private_tabs[0].url.as_deref(), Some("about:blank"));
        assert_eq!(
            startup
                .app
                .borrow_mut()
                .document
                .tabs(&startup.ui.window, &SpaceID::new("sp_rust_personal"))
                .unwrap()
                .len(),
            2
        );
        assert_eq!(status(&startup), "Saved locally");
        startup.ui.space = fresh_private_space;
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
        let private_space = original
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        let private_profile = original
            .app
            .borrow_mut()
            .profile_ui
            .private_profile_id
            .clone()
            .unwrap();
        let agent_space = original
            .app
            .borrow_mut()
            .profile_ui
            .agent_space_id
            .clone()
            .unwrap();
        let agent_profile = original
            .app
            .borrow_mut()
            .profile_ui
            .agent_profile_id
            .clone()
            .unwrap();
        let retained_agent_item = original
            .app
            .borrow_mut()
            .document
            .tabs(&original.ui.window, &agent_space)
            .unwrap()[0]
            .id
            .clone();
        let mut value = original.app.borrow_mut().document.to_value().unwrap();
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
        original.app.borrow_mut().document = WorkspaceDocument::from_value(value).unwrap();
        original.ui.space = private_space.clone();
        original.ui.draft.replace_text("private draft secret");

        let store = WorkspaceFileStore::acquire(&file).unwrap();
        store.save(&original.app.borrow_mut().document).unwrap();
        let disk = std::fs::read_to_string(&file).unwrap();
        assert!(!disk.contains("private-secret.example"));
        assert!(!disk.contains("private draft secret"));
        assert!(!disk.contains(private_profile.as_str()));
        assert!(disk.contains(agent_profile.as_str()));
        assert!(disk.contains(retained_agent_item.as_str()));

        let restored = store.load().unwrap().unwrap();
        profiles::validate_product_persisted_document(&restored).unwrap();
        assert_eq!(restored.workspace().profiles.len(), 2);
        assert_eq!(
            restored
                .tabs(&original.ui.window, &agent_space)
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
            "sp_rust_personal"
        );

        let mut startup = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/start".into(),
        );
        profiles::configure_product(&mut startup, true, true).unwrap();
        attach(&mut startup, store, Some(restored)).unwrap();
        assert_eq!(startup.ui.space.as_str(), "sp_rust_personal");
        assert!(startup.ui.draft.text.is_empty());
        assert_eq!(
            startup
                .app
                .borrow_mut()
                .profile_ui
                .agent_profile_id
                .as_deref(),
            Some(agent_profile.as_str())
        );
        assert_ne!(
            startup
                .app
                .borrow_mut()
                .profile_ui
                .private_profile_id
                .as_deref(),
            Some(private_profile.as_str())
        );
        let agent_tabs = startup
            .app
            .borrow_mut()
            .document
            .tabs(&startup.ui.window, &agent_space)
            .unwrap();
        assert_eq!(agent_tabs.len(), 2);
        assert!(agent_tabs.iter().any(|tab| tab.id == retained_agent_item));
        assert!(agent_tabs.iter().any(|tab| {
            tab.id != retained_agent_item && tab.url.as_deref() == Some("about:blank")
        }));
        let fresh_private_space = startup
            .app
            .borrow_mut()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        assert_ne!(fresh_private_space, private_space);
        let private_tabs = startup
            .app
            .borrow_mut()
            .document
            .tabs(&startup.ui.window, &fresh_private_space)
            .unwrap();
        assert_eq!(private_tabs.len(), 1);
        assert_eq!(private_tabs[0].url.as_deref(), Some("about:blank"));
        assert_eq!(status(&startup), "Saved locally");
        drop(startup);
        drop(original);
        std::fs::remove_dir_all(path).unwrap();
    }
}
