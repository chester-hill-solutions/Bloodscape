//! The Library: the person's history and saved pages for the current profile.
//!
//! Rows are read with the current space's profile, so a private or agent space
//! shows an explicit empty state rather than another identity's rows. Opening a
//! row navigates the active tab; Remove deletes one row; clearing history needs
//! a second confirming press.

use super::*;
use crab_state::EngineProfileID;

const QUERY_KEY: &str = "rust-library-query";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum Tab {
    History,
    Bookmarks,
    Downloads,
}

pub(super) struct LibraryState {
    open: bool,
    tab: Tab,
    query: TextEdit,
    confirm_clear: bool,
    focus_pending: bool,
}

impl Default for LibraryState {
    fn default() -> Self {
        Self {
            open: false,
            tab: Tab::History,
            query: TextEdit::default(),
            confirm_clear: false,
            focus_pending: false,
        }
    }
}

/// Leave the Library when another context surface takes the column.
pub(super) fn dismiss(state: &mut State) {
    state.ui.library.open = false;
    state.ui.library.query.focused = false;
    state.ui.library.focus_pending = false;
}

pub(super) fn is_open(state: &State) -> bool {
    state.ui.library.open
}

fn blocked(state: &State) -> bool {
    state.ui.close_flow.window_closing()
        || state.ui.review.is_some()
        || state.ui.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

pub(super) fn open(state: &mut State, _tx: &mut Tx) {
    if blocked(state) {
        return;
    }
    state.ui.library.open = true;
    state.ui.library.confirm_clear = false;
    state.ui.library.focus_pending = true;
    state.ui.library.query.focused = true;
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.chrome_focused = true;
    if let (Some(browser), Some(runtime)) =
        (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(browser, false);
    }
}

/// Which rail destination the Library is showing, as `[page, history, bookmarks, downloads]`.
pub(super) fn rail_selection(state: &State) -> [bool; 4] {
    if !state.ui.library.open {
        return [true, false, false, false];
    }
    match state.ui.library.tab {
        Tab::History => [false, true, false, false],
        Tab::Bookmarks => [false, false, true, false],
        Tab::Downloads => [false, false, false, true],
    }
}

fn show_tab(state: &mut State, tab: Tab, tx: &mut Tx) {
    state.ui.library.tab = tab;
    state.ui.library.confirm_clear = false;
    open(state, tx);
}

pub(super) fn open_history(state: &mut State, tx: &mut Tx) {
    show_tab(state, Tab::History, tx);
}

pub(super) fn open_bookmarks(state: &mut State, tx: &mut Tx) {
    show_tab(state, Tab::Bookmarks, tx);
}

pub(super) fn open_downloads(state: &mut State, tx: &mut Tx) {
    show_tab(state, Tab::Downloads, tx);
}

pub(super) fn close(state: &mut State, tx: &mut Tx) {
    if !state.ui.library.open {
        return;
    }
    state.ui.library.open = false;
    state.ui.library.query.focused = false;
    state.ui.library.focus_pending = false;
    state.ui.library.confirm_clear = false;
    state.ui.chrome_focused = false;
    if let Some(browser) = state.active_browser() {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            let _ = runtime.focus(browser, true);
        }
    }
    tx.blur();
}

/// The panel is rendered one frame after opening, so focus is asserted from the
/// following poll.
pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    if !state.ui.library.focus_pending {
        return false;
    }
    state.ui.library.focus_pending = false;
    tx.focus(QUERY_KEY, true);
    true
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !state.ui.library.open || state.ui.library.query.is_composing() {
        return false;
    }
    if event.key == Key::Escape {
        close(state, tx);
        return true;
    }
    false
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

struct Row {
    id: String,
    title: String,
    detail: String,
    url: String,
}

fn rows(state: &State, profile: &EngineProfileID) -> Vec<Row> {
    let query = state.ui.library.query.text.trim();
    match state.ui.library.tab {
        Tab::History => state
            .app
            .borrow_mut()
            .history
            .search_in_profile(profile, query, 50)
            .into_iter()
            .map(|entry| Row {
                id: entry.id.clone(),
                title: if entry.title.trim().is_empty() {
                    entry.url.clone()
                } else {
                    entry.title.clone()
                },
                detail: entry.url.clone(),
                url: entry.url.clone(),
            })
            .collect(),
        Tab::Bookmarks => state
            .app
            .borrow_mut()
            .bookmarks
            .search_in_profile(profile, query, 50)
            .into_iter()
            .map(|bookmark| Row {
                id: bookmark.id.clone(),
                title: bookmark.display_title(),
                detail: bookmark.url.clone(),
                url: bookmark.url.clone(),
            })
            .collect(),
        Tab::Downloads => state
            .app
            .borrow_mut()
            .downloads
            .search_in_profile(profile, query, 50)
            .into_iter()
            .map(|download| Row {
                id: download.id.clone(),
                title: download.display_name(),
                detail: match download.state {
                    crab_state::DownloadState::Completed => "Completed".to_owned(),
                    crab_state::DownloadState::Failed => "Failed".to_owned(),
                    crab_state::DownloadState::Canceled => "Cancelled".to_owned(),
                },
                url: String::new(),
            })
            .collect(),
    }
}

fn open_url(state: &mut State, url: String, tx: &mut Tx) {
    close(state, tx);
    state.ui.address.replace_text(&url);
    super::navigate(state, tx);
}

fn remove_row(state: &mut State, row: &Row) {
    match state.ui.library.tab {
        Tab::History => {
            state.app.borrow_mut().history.remove_id(&row.id);
        }
        Tab::Bookmarks => {
            state.app.borrow_mut().bookmarks.remove_url(&row.url);
        }
        Tab::Downloads => {
            state.app.borrow_mut().downloads.remove_id(&row.id);
        }
    }
}

/// The Library as a sidebar section: switches, search, entries and the clear action.
///
/// This replaces the old panel that sat above the page. The page stays put; the person keeps the
/// same column and the list scrolls in it.
pub(super) fn sidebar(state: &State) -> El {
    let k = harbour::kit();
    let p = harbour::palette();
    let profile = current_profile(state);
    let scope_note = profile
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
        .map(|profile| {
            if profile.is_incognito {
                "Private — visits are not saved".to_owned()
            } else if profile.is_agent_profile {
                "Agent profile — nothing is kept here".to_owned()
            } else {
                format!("Profile · {}", profile.name)
            }
        })
        .unwrap_or_else(|| "No profile".to_owned());
    let entries = profile
        .as_ref()
        .map(|profile| rows(state, profile))
        .unwrap_or_default();

    let header = col()
        .w_full()
        .gap(6.0)
        .child(
            row()
                .w_full()
                .gap(6.0)
                .center_y()
                .child(text("Library").font(k.ty.ui_medium).color(p.text))
                .child(el().w(0.0).grow(1.0))
                .child(
                    rune_kit::IconButton::new(&icons::CLOSE)
                        .variant(rune_kit::IconButtonVariant::GhostMuted)
                        .control_size(rune_kit::ControlSize::Regular)
                        .label("Close library")
                        .on_press_tx(|state: &mut State, tx: &mut Tx| close(state, tx))
                        .build(k)
                        .key("rust-library-close"),
                ),
        )
        .child(text(scope_note).color(p.secondary).w_full().wrap())
        .child(
            rune_kit::TextInput::new(&state.ui.library.query)
                .label("Search library")
                .placeholder("Search")
                .width(None)
                .on_edit(|state: &mut State| &mut state.ui.library.query)
                .on_key(key)
                .build(k)
                .key(QUERY_KEY),
        );

    let section_title = match state.ui.library.tab {
        Tab::History => "History",
        Tab::Bookmarks => "Bookmarks",
        Tab::Downloads => "Downloads",
    };
    let mut entries_section = ui::SidebarSection::new(section_title).count(entries.len());
    if entries.is_empty() {
        entries_section = entries_section.row(
            text(if state.ui.library.query.text.trim().is_empty() {
                "Nothing saved here yet."
            } else {
                "No matches in this profile."
            })
            .color(p.secondary)
            .w_full()
            .wrap(),
        );
    } else {
        for entry in entries {
            let id = entry.id.clone();
            let url = entry.url.clone();
            let remove = Row {
                id: entry.id.clone(),
                title: entry.title.clone(),
                detail: entry.detail.clone(),
                url: entry.url.clone(),
            };
            let row = ui::SidebarRow::new(entry.title)
                .subtitle(entry.detail)
                .on_select(move |state: &mut State, tx: &mut Tx| {
                    if !url.is_empty() {
                        open_url(state, url.clone(), tx);
                    }
                })
                .on_close(move |state: &mut State, _tx: &mut Tx| remove_row(state, &remove))
                .build(k)
                .key(format!("rust-library-row-{}", id));
            entries_section = entries_section.row(row);
        }
    }

    let clear = if state.ui.library.tab == Tab::History {
        let confirm = state.ui.library.confirm_clear;
        ui::Button::new(if confirm {
            "Confirm clear"
        } else {
            "Clear history"
        })
        .variant(if confirm {
            ui::ButtonVariant::Destructive
        } else {
            ui::ButtonVariant::Ghost
        })
        .size(ui::ButtonSize::Sm)
        .width(138.0)
        .build()
        .key("rust-library-clear")
        .on_press_tx(|state: &mut State, _tx: &mut Tx| {
            if state.ui.library.confirm_clear {
                if let Some(profile) = current_profile(state) {
                    state.app.borrow_mut().history.remove_profile(&profile);
                }
                state.ui.library.confirm_clear = false;
            } else {
                state.ui.library.confirm_clear = true;
            }
        })
    } else {
        el().h(0.0)
    };

    ui::Sidebar::new()
        .label("Library")
        .inset(8.0)
        .header(header)
        .section(entries_section)
        .footer(clear)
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

    fn fresh() -> State {
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure(&mut state).unwrap();
        state
    }

    #[test]
    fn rows_are_scoped_to_the_current_space_profile() {
        let mut state = fresh();
        let mine = current_profile(&state).unwrap();
        let mut tx = Tx::default();
        profiles::add_profile(&mut state, "Work", &mut tx).unwrap();
        let theirs = current_profile(&state).unwrap();
        state
            .app
            .borrow_mut()
            .history
            .record("https://mine.example/", "Mine", Some(&mine), 1.0);
        state.app.borrow_mut().history.record(
            "https://theirs.example/",
            "Theirs",
            Some(&theirs),
            2.0,
        );

        open(&mut state, &mut tx);
        let rows = rows(&state, &theirs);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].url, "https://theirs.example/");
    }

    #[test]
    fn bookmarks_tab_lists_saved_pages_for_the_profile() {
        let mut state = fresh();
        let profile = current_profile(&state).unwrap();
        state.app.borrow_mut().bookmarks.add(
            "https://saved.example/",
            "Saved",
            Some(&profile),
            1.0,
        );
        open(&mut state, &mut Tx::default());
        state.ui.library.tab = Tab::Bookmarks;
        let rows = rows(&state, &profile);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].title, "Saved");
        assert_eq!(rows[0].detail, "https://saved.example/");
    }

    #[test]
    fn escape_closes_the_library() {
        let mut state = fresh();
        let mut tx = Tx::default();
        open(&mut state, &mut tx);
        assert!(is_open(&state));
        let escape = KeyEvent {
            key: Key::Escape,
            mods: Default::default(),
        };
        assert!(key(&mut state, &escape, &mut tx));
        assert!(!is_open(&state));
    }
}
