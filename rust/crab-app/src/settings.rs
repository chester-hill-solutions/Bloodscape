//! The Settings sidebar: app-wide preferences, profile management and About.
//!
//! Settings is a context-column surface, like the Library. It carries only actions that exist in
//! the Rust build; nothing here is a preview-only switch.

use super::*;

#[derive(Default)]
pub(super) struct SettingsState {
    pub open: bool,
    search_template: TextEdit,
    /// The data action waiting for a second press, so a stray click cannot erase history.
    pub confirm: Option<u8>,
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
    library::dismiss(state);
}

pub(super) fn close(state: &mut State) {
    state.ui.settings.open = false;
    state.ui.settings.confirm = None;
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
        let shown = if confirm { "Confirm clear" } else { label };
        ui::SidebarRow::new(shown)
            .on_select(move |state: &mut State, _tx: &mut Tx| {
                if state.ui.settings.confirm == Some(index) {
                    if let Some(profile) = current_profile(state) {
                        match index {
                            0 => {
                                state.app.borrow_mut().history.remove_profile(&profile);
                            }
                            1 => {
                                state.app.borrow_mut().bookmarks.remove_profile(&profile);
                            }
                            _ => {
                                state.app.borrow_mut().downloads.remove_profile(&profile);
                            }
                        }
                    }
                    state.ui.settings.confirm = None;
                } else {
                    state.ui.settings.confirm = Some(index);
                }
            })
            .build(k)
    };
    let data_section = ui::SidebarSection::new("Browsing data")
        .row(clear_row(0, "Clear history").key("rust-settings-clear-history"))
        .row(clear_row(1, "Clear bookmarks").key("rust-settings-clear-bookmarks"))
        .row(clear_row(2, "Clear downloads").key("rust-settings-clear-downloads"));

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
                .key("rust-settings-search-template"),
        )
        .row(
            row()
                .w_full()
                .gap(6.0)
                .center_y()
                .child(
                    text(format!(
                        "Default zoom · {:.0}%",
                        settings_snapshot.default_zoom * 100.0
                    ))
                    .color(p.text),
                )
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
        .section(about_section)
        .build(k)
        .key("rust-context")
        .w(154.0)
        .min_w(154.0)
        .h_full()
        .fill(p.sidebar)
}

#[cfg(test)]
mod tests {
    use super::*;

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
