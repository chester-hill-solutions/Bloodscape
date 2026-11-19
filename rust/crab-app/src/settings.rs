//! The Settings sidebar: profile management, per-profile data clearing and About.
//!
//! Settings is a context-column surface, like the Library. It carries only actions that exist in
//! the Rust build; nothing here is a preview-only switch.

use super::*;

#[derive(Default)]
pub(super) struct SettingsState {
    pub open: bool,
    /// The data action waiting for a second press, so a stray click cannot erase history.
    pub confirm: Option<u8>,
}

pub(super) fn is_open(state: &State) -> bool {
    state.ui.settings.open
}

pub(super) fn open(state: &mut State) {
    state.ui.settings.open = true;
    state.ui.settings.confirm = None;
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

fn current_profile(state: &State) -> Option<EngineProfileID> {
    state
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
                                state.history.remove_profile(&profile);
                            }
                            1 => {
                                state.bookmarks.remove_profile(&profile);
                            }
                            _ => {
                                state.downloads.remove_profile(&profile);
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
