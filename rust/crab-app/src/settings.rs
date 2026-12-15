//! The Settings sidebar: app-wide preferences, profile management and About.
//!
//! Settings is a context-column surface, like the Library. It carries only actions that exist in
//! the Rust build; nothing here is a preview-only switch.

use super::*;

const SEARCH_KEY: &str = "rust-settings-search-template";

#[derive(Default)]
pub(super) struct SettingsState {
    pub open: bool,
    search_template: TextEdit,
    /// The data action waiting for a second press, so a stray click cannot erase history.
    pub confirm: Option<u8>,
    focus_pending: bool,
    /// MCP clients found on this machine, refreshed on open or Rescan.
    mcp_clients: Vec<mcp_clients::McpClient>,
    mcp_fields: Vec<TextEdit>,
    mcp_selected: Option<usize>,
    mcp_open: bool,
    /// The selected client is waiting for the person's second press.
    mcp_confirm: bool,
    /// The last write this run made, so the UI can undo exactly that one.
    mcp_last: Option<mcp_clients::Registration>,
}

/// The second-press label keeps the noun, so "Confirm clear history" cannot be
/// mistaken for one of the other two clear actions.
fn confirm_label(label: &str) -> String {
    format!("Confirm {}", label.to_lowercase())
}

pub(super) fn is_open(state: &State) -> bool {
    state.ui.settings.open
}

pub(super) fn open(state: &mut State) {
    state.ui.settings.open = true;
    state.ui.settings.confirm = None;
    state
        .ui
        .settings
        .search_template
        .replace_text(state.app.borrow().settings.search_template.clone());
    state.ui.settings.search_template.focused = true;
    state.ui.settings.focus_pending = true;
    state.ui.settings.mcp_confirm = false;
    rescan_mcp_clients(state);
    library::dismiss(state);
}

fn refresh_mcp_clients_at(state: &mut State, home: &std::path::Path, bridge: &std::path::Path) {
    let support = state.app.borrow().agent_support.clone();
    let clients = mcp_clients::scan(home, bridge, support.as_deref());
    state.ui.settings.mcp_fields = clients
        .iter()
        .map(|client| {
            let mut field = TextEdit::default();
            field.replace_text(client.schema.clone());
            field
        })
        .collect();
    state.ui.settings.mcp_selected = (!clients.is_empty()).then_some(0);
    state.ui.settings.mcp_clients = clients;
}

/// Re-read the fixed client allowlist; this only reads files.
pub(super) fn rescan_mcp_clients(state: &mut State) {
    let home = mcp_clients::home_dir();
    let bridge = mcp_clients::bridge_path();
    refresh_mcp_clients_at(state, &home, &bridge);
}

/// Write the selected client's entry after the person's second press.
fn register_selected(state: &mut State) {
    let Some(index) = state.ui.settings.mcp_selected else {
        return;
    };
    let bridge = mcp_clients::bridge_path();
    let support = state.app.borrow().agent_support.clone();
    let result = {
        let Some(client) = state.ui.settings.mcp_clients.get(index) else {
            return;
        };
        mcp_clients::register(client, &bridge, support.as_deref())
    };
    state.ui.settings.mcp_confirm = false;
    match result {
        Ok(registration) => {
            state.ui.notice = format!(
                "Registered CrabScape in {} · backup {}",
                registration.client,
                registration.backup.display()
            );
            state.ui.settings.mcp_last = Some(registration);
            rescan_mcp_clients(state);
        }
        Err(error) => state.ui.notice = error,
    }
}

/// Restore the backup this run made, if the client config still matches it.
fn undo_registration(state: &mut State) {
    let Some(registration) = state.ui.settings.mcp_last.take() else {
        return;
    };
    match mcp_clients::undo(&registration) {
        Ok(()) => {
            state.ui.notice = format!("Removed CrabScape from {}", registration.client);
            rescan_mcp_clients(state);
        }
        Err(error) => {
            state.ui.settings.mcp_last = Some(registration);
            state.ui.notice = error;
        }
    }
}

/// The panel is rendered one frame after opening, so focus is asserted from the
/// following poll.
pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    if !state.ui.settings.focus_pending {
        return false;
    }
    state.ui.settings.focus_pending = false;
    tx.focus(SEARCH_KEY, true);
    true
}

pub(super) fn close(state: &mut State) {
    state.ui.settings.open = false;
    state.ui.settings.confirm = None;
    state.ui.settings.focus_pending = false;
    state.ui.settings.search_template.focused = false;
}

/// Escape leaves Settings, as it leaves the Library and the profile switcher.
pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !state.ui.settings.open || state.ui.settings.search_template.is_composing() {
        return false;
    }
    if event.key == Key::Escape {
        // Escape backs out of a pending clear before it leaves Settings.
        if state.ui.settings.confirm.take().is_some() {
            return true;
        }
        close(state);
        tx.blur();
        if let (Some(browser), Some(runtime)) =
            (state.active_browser(), state.engine.borrow_mut().as_mut())
        {
            let _ = runtime.focus(browser, true);
        }
        return true;
    }
    false
}

pub(super) fn toggle(state: &mut State, _tx: &mut Tx) {
    if is_open(state) {
        close(state);
    } else {
        open(state);
    }
}

fn save_settings(state: &mut State) {
    persistence::flush(state);
    if let Some(error) = persistence::settings_error(state) {
        state.ui.notice = format!("Settings could not be saved: {error}");
    } else if state.ui.notice.starts_with("Settings could not be saved:")
        || state.ui.notice.starts_with("Invalid search template:")
    {
        state.ui.notice.clear();
    }
}

fn search_template_changed(state: &mut State, _tx: &mut Tx) {
    let template = state.ui.settings.search_template.text.clone();
    let result = state
        .app
        .borrow_mut()
        .settings
        .set_search_template(template);
    match result {
        Ok(()) => save_settings(state),
        Err(error) => state.ui.notice = format!("Invalid search template: {error}"),
    }
}

fn change_zoom(state: &mut State, delta: f64) {
    let current = state.app.borrow().settings.default_zoom;
    let result = state
        .app
        .borrow_mut()
        .settings
        .set_default_zoom(current + delta);
    match result {
        Ok(()) => save_settings(state),
        Err(error) => state.ui.notice = error.to_string(),
    }
}

fn zoom_down(state: &mut State, _tx: &mut Tx) {
    change_zoom(state, -0.1);
}

fn zoom_up(state: &mut State, _tx: &mut Tx) {
    change_zoom(state, 0.1);
}

fn current_profile(state: &State) -> Option<EngineProfileID> {
    state
        .app
        .borrow_mut()
        .document
        .workspace()
        .window(&state.ui.window)?
        .space(&state.ui.space)
        .map(|space| space.profile_id.clone())
}

fn short_path(path: &std::path::Path) -> String {
    path.file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default()
}

pub(super) fn sidebar(state: &State) -> El {
    let k = harbour::kit();
    let p = harbour::palette();
    let profile = current_profile(state);
    let name = profile
        .as_ref()
        .and_then(|id| {
            state
                .app
                .borrow_mut()
                .document
                .profiles()
                .ok()?
                .into_iter()
                .find(|profile| &profile.id == id)
        })
        .map(|profile| profile.name)
        .unwrap_or_else(|| "No profile".into());

    let header = col().w_full().gap(6.0).child(
        row()
            .w_full()
            .gap(6.0)
            .center_y()
            .child(text("Settings").font(k.ty.ui_medium).color(p.text))
            .child(el().w(0.0).grow(1.0))
            .child(
                rune_kit::IconButton::new(&icons::CLOSE)
                    .variant(rune_kit::IconButtonVariant::GhostMuted)
                    .control_size(rune_kit::ControlSize::Regular)
                    .label("Close settings")
                    .on_press_tx(|state: &mut State, _tx: &mut Tx| close(state))
                    .build(k)
                    .key("rust-settings-close"),
            ),
    );

    let profile_section = ui::SidebarSection::new("Profile")
        .row(
            ui::SidebarRow::new(name)
                .select_only()
                .build(k)
                .key("rust-settings-profile"),
        )
        .row(
            ui::SidebarRow::new("Manage profiles")
                .icon(&icons::PANEL)
                .on_select(|state: &mut State, tx: &mut Tx| {
                    close(state);
                    profiles::open_switcher(state, tx);
                })
                .build(k)
                .key("rust-settings-profiles"),
        )
        .row(
            ui::SidebarRow::new("Private space")
                .icon(&icons::PLUS)
                .on_select(|state: &mut State, tx: &mut Tx| {
                    close(state);
                    profiles::open_private_space(state, tx);
                })
                .build(k)
                .key("rust-settings-private"),
        );

    let clear_row = |index: u8, label: &'static str| {
        let confirm = state.ui.settings.confirm == Some(index);
        let shown = if confirm {
            confirm_label(label)
        } else {
            label.to_owned()
        };
        ui::SidebarRow::new(shown)
            .on_select(move |state: &mut State, _tx: &mut Tx| {
                if state.ui.settings.confirm == Some(index) {
                    if let Some(profile) = current_profile(state) {
                        state.ui.notice = match index {
                            0 => {
                                state.app.borrow_mut().history.remove_profile(&profile);
                                "History cleared"
                            }
                            1 => {
                                state.app.borrow_mut().bookmarks.remove_profile(&profile);
                                "Bookmarks cleared"
                            }
                            _ => {
                                state.app.borrow_mut().downloads.remove_profile(&profile);
                                "Download records cleared"
                            }
                        }
                        .into();
                    }
                    state.ui.settings.confirm = None;
                } else {
                    state.ui.settings.confirm = Some(index);
                }
            })
            .build(k)
    };
    let mut data_section = ui::SidebarSection::new("Browsing data")
        .row(clear_row(0, "Clear history").key("rust-settings-clear-history"))
        .row(clear_row(1, "Clear bookmarks").key("rust-settings-clear-bookmarks"))
        .row(clear_row(2, "Clear downloads").key("rust-settings-clear-downloads"));
    if state.ui.settings.confirm.is_some() {
        data_section = data_section.row(
            ui::SidebarRow::new("Cancel")
                .on_select(|state: &mut State, _tx: &mut Tx| state.ui.settings.confirm = None)
                .build(k)
                .key("rust-settings-cancel"),
        );
    }

    let mut clients_section = ui::SidebarSection::new("Agent clients")
        .count(state.ui.settings.mcp_clients.len())
        .collapsed(!state.ui.settings.mcp_open)
        .on_toggle(|state: &mut State, _tx: &mut Tx| {
            state.ui.settings.mcp_open = !state.ui.settings.mcp_open;
        })
        .action(
            rune_kit::IconButton::new(&icons::RELOAD)
                .variant(rune_kit::IconButtonVariant::GhostMuted)
                .control_size(rune_kit::ControlSize::Small)
                .label("Rescan MCP clients")
                .on_press_tx(|state: &mut State, _tx: &mut Tx| rescan_mcp_clients(state))
                .build(k)
                .key("rust-settings-mcp-rescan"),
        );
    if state.ui.settings.mcp_open {
        if state.ui.settings.mcp_clients.is_empty() {
            clients_section = clients_section.row(
                text("No MCP clients found.")
                    .color(p.secondary)
                    .w_full()
                    .wrap(),
            );
        }
        for (index, client) in state.ui.settings.mcp_clients.iter().enumerate() {
            clients_section = clients_section.row(
                ui::SidebarRow::new(client.client)
                    .detail(short_path(&client.path))
                    .badge(if client.registered {
                        "Registered"
                    } else {
                        "Add"
                    })
                    .selected(state.ui.settings.mcp_selected == Some(index))
                    .on_select(move |state: &mut State, _tx: &mut Tx| {
                        state.ui.settings.mcp_selected = Some(index);
                        state.ui.settings.mcp_confirm = false;
                    })
                    .build(k)
                    .key(format!("rust-settings-mcp-{index}")),
            );
        }
        if let Some(index) = state.ui.settings.mcp_selected {
            if let Some(client) = state.ui.settings.mcp_clients.get(index) {
                clients_section = clients_section
                    .row(
                        text(client.path.display().to_string())
                            .color(p.secondary)
                            .w_full()
                            .wrap(),
                    )
                    .row(
                        text(if client.registered {
                            "CrabScape is already listed."
                        } else {
                            "CrabScape is not listed yet."
                        })
                        .color(p.text)
                        .w_full()
                        .wrap(),
                    );
                if client.registered {
                    if state
                        .ui
                        .settings
                        .mcp_last
                        .as_ref()
                        .is_some_and(|last| last.path == client.path)
                    {
                        clients_section = clients_section.row(
                            ui::Button::new("Undo registration")
                                .variant(ui::ButtonVariant::Ghost)
                                .size(ui::ButtonSize::Xs)
                                .build()
                                .w_full()
                                .key("rust-settings-mcp-undo")
                                .label("Remove the CrabScape entry and restore the backup")
                                .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                                    undo_registration(state)
                                }),
                        );
                    }
                } else if state.ui.settings.mcp_confirm {
                    clients_section = clients_section
                        .row(
                            text("This writes only the MCP entry; the old file is backed up.")
                                .color(p.secondary)
                                .w_full()
                                .wrap(),
                        )
                        .row(
                            ui::Button::new("Confirm register")
                                .variant(ui::ButtonVariant::Default)
                                .size(ui::ButtonSize::Xs)
                                .build()
                                .w_full()
                                .key("rust-settings-mcp-confirm")
                                .label("Write the CrabScape entry")
                                .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                                    register_selected(state)
                                }),
                        )
                        .row(
                            ui::Button::new("Cancel")
                                .variant(ui::ButtonVariant::Ghost)
                                .size(ui::ButtonSize::Xs)
                                .build()
                                .w_full()
                                .key("rust-settings-mcp-cancel")
                                .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                                    state.ui.settings.mcp_confirm = false;
                                }),
                        );
                } else {
                    clients_section = clients_section.row(
                        ui::Button::new("Register…")
                            .variant(ui::ButtonVariant::Outline)
                            .size(ui::ButtonSize::Xs)
                            .build()
                            .w_full()
                            .key("rust-settings-mcp-register")
                            .label("Preview and register CrabScape in this client")
                            .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                                state.ui.settings.mcp_confirm = true;
                            }),
                    );
                }
            }
            if let Some(field) = state.ui.settings.mcp_fields.get(index) {
                clients_section = clients_section.row(
                    rune_kit::TextArea::new(field)
                        .label("Entry to copy")
                        .width(None)
                        .rows(3)
                        .max_height(96.0)
                        .on_edit(move |state: &mut State| &mut state.ui.settings.mcp_fields[index])
                        .build(k)
                        .key(format!("rust-settings-mcp-entry-{index}")),
                );
            }
        }
    }

    let settings_snapshot = state.app.borrow().settings.clone();
    let preferences_section = ui::SidebarSection::new("Preferences")
        .row(
            rune_kit::TextInput::new(&state.ui.settings.search_template)
                .label("Search template")
                .placeholder("https://example.com/?q=%s")
                .width(None)
                .on_edit(|state: &mut State| &mut state.ui.settings.search_template)
                .on_change(search_template_changed)
                .build(k)
                .key(SEARCH_KEY),
        )
        .row(
            // Two lines: the label and the buttons each get the full column, so the
            // row never clips at the context width.
            col()
                .w_full()
                .gap(4.0)
                .child(
                    text(format!(
                        "Default zoom · {:.0}%",
                        settings_snapshot.default_zoom * 100.0
                    ))
                    .color(p.text),
                )
                .child(
                    row()
                        .w_full()
                        .gap(6.0)
                        .center_y()
                        .child(el().w(0.0).grow(1.0))
                        .child(
                            ui::Button::new("−")
                                .variant(ui::ButtonVariant::Ghost)
                                .size(ui::ButtonSize::Xs)
                                .width(28.0)
                                .build()
                                .key("rust-settings-zoom-down")
                                .label("Decrease default zoom")
                                .on_press_tx(zoom_down),
                        )
                        .child(
                            ui::Button::new("+")
                                .variant(ui::ButtonVariant::Ghost)
                                .size(ui::ButtonSize::Xs)
                                .width(28.0)
                                .build()
                                .key("rust-settings-zoom-up")
                                .label("Increase default zoom")
                                .on_press_tx(zoom_up),
                        ),
                ),
        );

    let about_section = ui::SidebarSection::new("About")
        .row(
            ui::SidebarRow::new("Component kit")
                .icon(&icons::PANEL)
                .on_select(|state: &mut State, _tx: &mut Tx| components::open(state))
                .build(k)
                .key("rust-settings-components"),
        )
        .row(
            text(config::version_text())
                .color(p.secondary)
                .w_full()
                .wrap(),
        );

    ui::Sidebar::new()
        .label("Settings")
        .inset(8.0)
        .header(header)
        .section(preferences_section)
        .section(profile_section)
        .section(data_section)
        .section(clients_section)
        .section(about_section)
        .build(k)
        .key("rust-context")
        .w(CONTEXT_WIDTH)
        .min_w(CONTEXT_WIDTH)
        .h_full()
        .fill(p.sidebar)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bare_state() -> State {
        State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        )
    }

    #[test]
    fn opening_settings_lists_mcp_clients_and_their_entries() {
        let root = std::env::temp_dir().join(format!(
            "crab-settings-mcp-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(root.join(".cursor")).unwrap();
        std::fs::write(
            root.join(".cursor/mcp.json"),
            r#"{"mcpServers":{"crabscape":{"command":"crab-mcp"}}}"#,
        )
        .unwrap();
        let mut state = bare_state();
        refresh_mcp_clients_at(&mut state, &root, std::path::Path::new("/App/crab-mcp"));
        assert_eq!(state.ui.settings.mcp_clients.len(), 1);
        assert!(state.ui.settings.mcp_clients[0].registered);
        assert!(state.ui.settings.mcp_fields[0].text.contains("mcpServers"));
        assert_eq!(state.ui.settings.mcp_selected, Some(0));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn escape_cancels_a_clear_then_closes_settings() {
        let mut state = bare_state();
        open(&mut state);
        state.ui.settings.search_template.focused = true;
        state.ui.settings.confirm = Some(0);
        let escape = KeyEvent {
            key: Key::Escape,
            mods: Default::default(),
        };
        assert!(key(&mut state, &escape, &mut Tx::default()));
        assert!(is_open(&state));
        assert!(state.ui.settings.confirm.is_none());

        assert!(key(&mut state, &escape, &mut Tx::default()));
        assert!(!is_open(&state));
        assert!(!state.ui.settings.search_template.focused);

        open(&mut state);
        let tab = KeyEvent {
            key: Key::Tab,
            mods: Default::default(),
        };
        assert!(!key(&mut state, &tab, &mut Tx::default()));
        assert!(is_open(&state));
    }

    #[test]
    fn opening_settings_arms_the_search_field_once() {
        let mut state = bare_state();
        open(&mut state);
        assert!(state.ui.settings.focus_pending);
        assert!(poll(&mut state, &mut Tx::default()));
        assert!(!state.ui.settings.focus_pending);
        assert!(!poll(&mut state, &mut Tx::default()));
    }

    #[test]
    fn the_confirm_label_keeps_the_noun() {
        assert_eq!(confirm_label("Clear history"), "Confirm clear history");
        assert_eq!(confirm_label("Clear bookmarks"), "Confirm clear bookmarks");
        assert_eq!(confirm_label("Clear downloads"), "Confirm clear downloads");
    }

    #[test]
    fn editing_search_template_and_zoom_persists_both_preferences() {
        let root = std::env::temp_dir().join(format!(
            "crab-rune-settings-edit-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        let settings_path = root.join("settings.json");
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "about:blank".into(),
        );
        persistence::attach(
            &mut state,
            crab_state::WorkspaceFileStore::acquire(root.join("workspace-v7.json")).unwrap(),
            None,
        )
        .unwrap();
        persistence::attach_settings(
            &mut state,
            crab_state::SettingsFileStore::acquire(&settings_path).unwrap(),
        );

        state
            .ui
            .settings
            .search_template
            .replace_text("https://search.example/?q=%s");
        search_template_changed(&mut state, &mut Tx::default());
        change_zoom(&mut state, 0.4);

        let loaded = crab_state::SettingsFileStore::acquire(&settings_path)
            .unwrap()
            .load()
            .unwrap();
        assert_eq!(loaded.search_template, "https://search.example/?q=%s");
        assert!((loaded.default_zoom - 1.4).abs() < f64::EPSILON);
        std::fs::remove_dir_all(root).unwrap();
    }
}
