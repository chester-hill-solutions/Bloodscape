//! The Library: the person's history and saved pages for the current profile.
//!
//! Rows are read with the current space's profile, so a private or agent space
//! shows an explicit empty state rather than another identity's rows. Opening a
//! row navigates the active tab; Remove deletes one row; clearing history needs
//! a second confirming press.

use super::*;
use crab_state::EngineProfileID;

const QUERY_KEY: &str = "rust-library-query";
const ROW_HEIGHT: f32 = 46.0;
const LIST_HEIGHT: f32 = 208.0;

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

pub(super) fn is_open(state: &State) -> bool {
    state.library.open
}

fn blocked(state: &State) -> bool {
    state.close_flow.window_closing()
        || state.review.is_some()
        || state.find.open
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

pub(super) fn open(state: &mut State, _tx: &mut Tx) {
    if blocked(state) {
        return;
    }
    state.library.open = true;
    state.library.confirm_clear = false;
    state.library.focus_pending = true;
    state.library.query.focused = true;
    state.address.focused = false;
    state.draft.focused = false;
    state.chrome_focused = true;
    if let (Some(browser), Some(runtime)) =
        (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(browser, false);
    }
}

pub(super) fn close(state: &mut State, tx: &mut Tx) {
    if !state.library.open {
        return;
    }
    state.library.open = false;
    state.library.query.focused = false;
    state.library.focus_pending = false;
    state.library.confirm_clear = false;
    state.chrome_focused = false;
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
    if !state.library.focus_pending {
        return false;
    }
    state.library.focus_pending = false;
    tx.focus(QUERY_KEY, true);
    true
}

pub(super) fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if !state.library.open || state.library.query.is_composing() {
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
        .document
        .workspace()
        .window(&state.window)?
        .space(&state.space)
        .map(|space| space.profile_id.clone())
}

struct Row {
    id: String,
    title: String,
    detail: String,
    url: String,
}

fn rows(state: &State, profile: &EngineProfileID) -> Vec<Row> {
    let query = state.library.query.text.trim();
    match state.library.tab {
        Tab::History => state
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
    state.address.replace_text(&url);
    super::navigate(state, tx);
}

fn remove_row(state: &mut State, row: &Row) {
    match state.library.tab {
        Tab::History => {
            state.history.remove_id(&row.id);
        }
        Tab::Bookmarks => {
            state.bookmarks.remove_url(&row.url);
        }
        Tab::Downloads => {
            state.downloads.remove_id(&row.id);
        }
    }
}

pub(super) fn view(state: &State) -> El {
    if !state.library.open {
        return el().key("rust-library").h(0.0);
    }
    let p = harbour::palette();
    let profile = current_profile(state);
    let scope_note = profile
        .as_ref()
        .and_then(|id| {
            state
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
    let rows = profile
        .as_ref()
        .map(|profile| rows(state, profile))
        .unwrap_or_default();

    let tabs = [
        ("History", Tab::History),
        ("Bookmarks", Tab::Bookmarks),
        ("Downloads", Tab::Downloads),
    ]
    .into_iter()
    .map(|(label, tab)| {
        let selected = state.library.tab == tab;
        el().key(format!("rust-library-tab-{label}"))
            .role("tab")
            .label(label)
            .focusable(true)
            .h(28.0)
            .w(96.0)
            .radius(4.0)
            .fill(if selected { p.selected } else { p.control })
            .on_press_tx(move |state: &mut State, _tx| {
                state.library.tab = tab;
                state.library.confirm_clear = false;
            })
            .child(text(label).color(if selected { p.focus } else { p.text }))
    });

    let mut list = col()
        .key("rust-library-list")
        .w_full()
        .h(LIST_HEIGHT)
        .gap(2.0)
        .scroll(rune::ScrollSpec {
            stick_bottom: false,
        });
    if rows.is_empty() {
        list = list.child(
            text(if state.library.query.text.trim().is_empty() {
                "Nothing saved here yet."
            } else {
                "No matches in this profile."
            })
            .w_full()
            .wrap()
            .color(p.secondary),
        );
    }
    for entry in &rows {
        let url = entry.url.clone();
        let remove = Row {
            id: entry.id.clone(),
            title: entry.title.clone(),
            detail: entry.detail.clone(),
            url: entry.url.clone(),
        };
        list = list.child(
            row()
                .key(format!("rust-library-row-{}", entry.id))
                .w_full()
                .h(ROW_HEIGHT)
                .min_h(ROW_HEIGHT)
                .gap(6.0)
                .padding(4.0)
                .radius(4.0)
                .fill(p.control)
                .child(
                    el().role("button")
                        .label(format!("Open {}", entry.title))
                        .focusable(true)
                        .w(0.0)
                        .grow(1.0)
                        .min_w(0.0)
                        .h(ROW_HEIGHT - 8.0)
                        .on_press_tx(move |state: &mut State, tx: &mut Tx| {
                            if !url.is_empty() {
                                open_url(state, url.clone(), tx);
                            }
                        })
                        .child(
                            col()
                                .gap(1.0)
                                .child(
                                    text(entry.title.clone())
                                        .single_line()
                                        .truncate()
                                        .color(p.text),
                                )
                                .child(
                                    text(entry.detail.clone())
                                        .single_line()
                                        .truncate()
                                        .color(p.secondary),
                                ),
                        ),
                )
                .child(
                    el().key(format!("rust-library-remove-{}", entry.id))
                        .role("button")
                        .label(format!("Remove {}", entry.title))
                        .focusable(true)
                        .w(58.0)
                        .h(28.0)
                        .radius(4.0)
                        .border(1.0, p.line)
                        .on_press_tx(move |state: &mut State, _tx| remove_row(state, &remove))
                        .child(text("Remove").w_full().center().color(p.secondary)),
                ),
        );
    }

    let clear = if state.library.tab == Tab::History {
        if state.library.confirm_clear {
            el().key("rust-library-clear-confirm")
                .role("button")
                .label("Confirm clearing this profile's history")
                .focusable(true)
                .w(180.0)
                .h(30.0)
                .radius(5.0)
                .border(1.0, p.error)
                .on_press_tx(|state: &mut State, _tx| {
                    if let Some(profile) = current_profile(state) {
                        state.history.remove_profile(&profile);
                    }
                    state.library.confirm_clear = false;
                })
                .child(text("Clear history").w_full().center().color(p.error))
        } else {
            el().key("rust-library-clear")
                .role("button")
                .label("Clear this profile's history")
                .focusable(true)
                .w(180.0)
                .h(30.0)
                .radius(5.0)
                .border(1.0, p.line)
                .on_press_tx(|state: &mut State, _tx| {
                    state.library.confirm_clear = true;
                })
                .child(text("Clear history").w_full().center().color(p.secondary))
        }
    } else {
        el().key("rust-library-clear-none").w(0.0)
    };

    col()
        .key("rust-library")
        .role("region")
        .w_full()
        .h(LIST_HEIGHT + 96.0)
        .gap(6.0)
        .padding(8.0)
        .fill(p.page)
        .child(
            row()
                .w_full()
                .gap(6.0)
                .center_y()
                .children(tabs)
                .child(el().w(0.0).grow(1.0))
                .child(text(scope_note).color(p.secondary)),
        )
        .child(
            text_input(&state.library.query, type_::BODY)
                .key(QUERY_KEY)
                .label("Search library")
                .single_line()
                .w_full()
                .h(32.0)
                .padding(6.0)
                .border(1.0, p.line)
                .radius(5.0)
                .fill(p.control)
                .placeholder("Search history and bookmarks", p.secondary)
                .on_edit(|state: &mut State| &mut state.library.query)
                .on_input_key(key),
        )
        .child(list)
        .child(
            row()
                .w_full()
                .gap(6.0)
                .child(clear)
                .child(el().w(0.0).grow(1.0))
                .child(
                    el().key("rust-library-close")
                        .role("button")
                        .label("Close library")
                        .focusable(true)
                        .w(80.0)
                        .h(30.0)
                        .radius(5.0)
                        .on_press_tx(|state: &mut State, tx: &mut Tx| close(state, tx))
                        .child(text("Close").w_full().center().color(p.secondary)),
                ),
        )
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
            .history
            .record("https://mine.example/", "Mine", Some(&mine), 1.0);
        state
            .history
            .record("https://theirs.example/", "Theirs", Some(&theirs), 2.0);

        open(&mut state, &mut tx);
        let rows = rows(&state, &theirs);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].url, "https://theirs.example/");
    }

    #[test]
    fn bookmarks_tab_lists_saved_pages_for_the_profile() {
        let mut state = fresh();
        let profile = current_profile(&state).unwrap();
        state
            .bookmarks
            .add("https://saved.example/", "Saved", Some(&profile), 1.0);
        open(&mut state, &mut Tx::default());
        state.library.tab = Tab::Bookmarks;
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
