//! A tab's own controls, in its row: rename in place, and the menu a secondary press
//! or the row's ellipsis opens.
//!
//! Renaming is Finder-like: the name becomes a field inside the row, Return or clicking
//! anywhere else keeps what was typed, and Escape puts the old name back. There is no
//! save button and no separate panel; the row is the whole surface.

use super::*;
use rune_kit::{ControlSize, IconButtonVariant, Menu, MenuItem, Placement};

/// Where the tab being renamed lives, so a stale rename cannot reach another space's tab.
#[derive(Clone, Debug, Eq, PartialEq)]
struct Target {
    window: WindowID,
    space: SpaceID,
    item: SidebarItemID,
}

struct Rename {
    target: Target,
    edit: TextEdit,
    /// Polls since the field last held focus, so the first frames after opening a
    /// rename do not read as a click away.
    quiet: u8,
}

/// The row whose menu is open, and the window point a secondary press gave it. `None`
/// anchors the menu under the row's ellipsis instead.
type OpenMenu = (SidebarItemID, Option<(f32, f32)>);

#[derive(Default)]
pub(super) struct TabMenu {
    rename: Option<Rename>,
    open: Option<OpenMenu>,
}

pub(super) fn is_renaming(state: &State) -> bool {
    state.ui.tab_menu.rename.is_some()
}

/// The field to build into `item`'s row, while that tab is the one being renamed.
pub(super) fn rename_edit<'a>(state: &'a State, item: &SidebarItemID) -> Option<&'a TextEdit> {
    state
        .ui
        .tab_menu
        .rename
        .as_ref()
        .filter(|rename| &rename.target.item == item)
        .map(|rename| &rename.edit)
}

/// The field the row edits. `SidebarRow::renaming` asks for it by this path.
pub(super) fn edit(state: &mut State) -> &mut TextEdit {
    // The row only builds the field while a rename is open.
    &mut state
        .ui
        .tab_menu
        .rename
        .as_mut()
        .expect("a rename is open")
        .edit
}

/// Starts renaming `item` in its row, with the whole name selected the way Finder does.
pub(super) fn begin_rename(state: &mut State, item: SidebarItemID) {
    let Some(tab) = state
        .app
        .borrow_mut()
        .document
        .tabs(&state.ui.window, &state.ui.space)
        .and_then(|tabs| tabs.into_iter().find(|tab| tab.id == item))
    else {
        state.ui.notice = "The selected tab is no longer available".into();
        return;
    };
    let title = display_tab_title(state, &item, &tab.title);
    let mut edit = TextEdit::default();
    edit.replace_text(title);
    // The whole name selected: typing replaces it, and the caret is where Return ends.
    edit.anchor = 0;
    edit.focused = true;
    // Focus moves into the row, so no other chrome field may hold it.
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    state.ui.dialog_prompt.focused = false;
    state.ui.find.query.focused = false;
    state.ui.chrome_focused = true;
    state.ui.tab_menu.open = None;
    state.ui.tab_menu.rename = Some(Rename {
        target: Target {
            window: state.ui.window.clone(),
            space: state.ui.space.clone(),
            item,
        },
        edit,
        quiet: 0,
    });
}

fn still_there(state: &State, target: &Target) -> bool {
    state.ui.window == target.window
        && state.ui.space == target.space
        && state
            .app
            .borrow_mut()
            .document
            .tabs(&target.window, &target.space)
            .is_some_and(|tabs| tabs.iter().any(|tab| tab.id == target.item))
}

/// Keeps the typed name. A blank one clears the custom title, so the page's own shows.
pub(super) fn commit_rename(state: &mut State, tx: &mut Tx) {
    let Some(rename) = state.ui.tab_menu.rename.take() else {
        return;
    };
    let title = rename.edit.text.clone();
    match state.app.borrow_mut().document.rename_tab(
        &rename.target.window,
        &rename.target.space,
        &rename.target.item,
        Some(&title),
    ) {
        Ok(_) => tx.wake_after(Duration::from_millis(1)),
        Err(error) => state.ui.notice = error.to_string(),
    }
}

pub(super) fn cancel_rename(state: &mut State) {
    state.ui.tab_menu.rename = None;
}

/// The person moved on — another tab, the address bar, the page. Anything they typed
/// is what they meant, so this saves rather than discards.
pub(super) fn settle(state: &mut State, tx: &mut Tx) {
    if is_renaming(state) {
        commit_rename(state, tx);
    }
    state.ui.tab_menu.open = None;
    // A space or folder rename is not dialog-grade either: the move ends it.
    super::spaces::close_for_context_change(state);
}

pub(super) fn open_menu(state: &mut State, item: SidebarItemID, point: Option<(f32, f32)>) {
    state.ui.tab_menu.open = Some((item, point));
}

pub(super) fn close_menu(state: &mut State) {
    state.ui.tab_menu.open = None;
}

/// Saves a rename once its field loses focus — a click on the page, or on anything else
/// chrome that takes focus — and drops one whose tab left the space.
pub(super) fn poll(state: &mut State, tx: &mut Tx) -> bool {
    let Some((target, focused, composing, quiet)) =
        state.ui.tab_menu.rename.as_ref().map(|rename| {
            (
                rename.target.clone(),
                rename.edit.focused,
                rename.edit.is_composing(),
                rename.quiet,
            )
        })
    else {
        return false;
    };
    if !still_there(state, &target) {
        state.ui.tab_menu.rename = None;
        return true;
    }
    if focused || composing {
        if let Some(rename) = state.ui.tab_menu.rename.as_mut() {
            rename.quiet = 0;
        }
        return false;
    }
    // Four frames of grace, so a rename begun from the row's closed menu still reaches
    // its field before an unfocused frame reads as a click away.
    if quiet < 4 {
        if let Some(rename) = state.ui.tab_menu.rename.as_mut() {
            rename.quiet += 1;
        }
        return false;
    }
    commit_rename(state, tx);
    true
}

fn pinned(state: &State, item: &SidebarItemID) -> Option<bool> {
    let app = state.app.borrow();
    let space = app
        .document
        .workspace()
        .window(&state.ui.window)?
        .space(&state.ui.space)?;
    if space.pinned.iter().any(|tab| &tab.id == item) {
        Some(true)
    } else if space.unpinned.iter().any(|tab| &tab.id == item) {
        Some(false)
    } else {
        // In a folder: it does not reorder or pin on its own.
        None
    }
}

fn other_spaces(state: &State) -> Vec<(SpaceID, String)> {
    let app = state.app.borrow();
    let Some(window) = app.document.workspace().window(&state.ui.window) else {
        return Vec::new();
    };
    let Some(space) = window.space(&state.ui.space) else {
        return Vec::new();
    };
    let profile = space.profile_id.clone();
    window
        .spaces
        .iter()
        .filter(|candidate| candidate.id != space.id && candidate.profile_id == profile)
        .map(|candidate| (candidate.id.clone(), candidate.title.clone()))
        .collect()
}

/// Flip a tab between the pinned and unpinned lists, from the row's pin button.
pub(super) fn toggle_pin(state: &mut State, item: SidebarItemID) {
    let Some(current) = pinned(state, &item) else {
        return;
    };
    set_pinned(state, item, !current);
}

fn set_pinned(state: &mut State, item: SidebarItemID, pinned: bool) {
    let result = state.app.borrow_mut().document.set_tab_pinned(
        &state.ui.window,
        &state.ui.space,
        &item,
        pinned,
    );
    match result {
        Ok(_) => {
            state.sync_browsers();
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

fn close_item(state: &mut State, item: SidebarItemID, tx: &mut Tx) {
    if auth_flows::review_open(state) || !state.ui.close_flow.idle() {
        return;
    }
    if native_flows::guard_close(state, native_flows::CloseIntent::Tab(item.clone()), tx) {
        return;
    }
    close_tab_confirmed(state, &item, tx);
}

fn move_to_space(state: &mut State, item: SidebarItemID, destination: SpaceID, tx: &mut Tx) {
    let moved = state.app.borrow_mut().document.move_tab_to_space(
        &state.ui.window,
        &state.ui.space,
        &item,
        &destination,
    );
    match moved {
        Ok(_) => {
            if let Err(error) = profiles::select_space(state, destination, tx) {
                state.ui.notice = error;
                return;
            }
            select_tab(state, item, tx);
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

/// The menu's width, kept inside the sidebar: a native page view paints above
/// anything Rune draws over the page area, so a menu that reached past the chrome
/// would be half covered.
const MENU_WIDTH: f32 = 164.0;

/// The row's menu, hung on `trigger` (the row's ellipsis). Open only for the row the
/// person asked about; a secondary press opens it at the pointer instead, right-aligned
/// so it stays inside `chrome_width`.
pub(super) fn row_menu(
    state: &State,
    item: &SidebarItemID,
    trigger: El,
    chrome_width: f32,
    layer: &mut Vec<El>,
) -> El {
    let asking = state
        .ui
        .tab_menu
        .open
        .as_ref()
        .is_some_and(|(open_item, _)| open_item == item);
    let point = state
        .ui
        .tab_menu
        .open
        .as_ref()
        .filter(|(open_item, _)| open_item == item)
        .and_then(|(_, point)| *point);
    let is_pinned = pinned(state, item);
    let rename_item = item.clone();
    let pin_item = item.clone();
    let close_item_id = item.clone();
    let mut menu = Menu::new(format!("rust-tab-menu-{}", item.as_str()))
        .trigger(trigger)
        .open(asking)
        .placement(Placement::BottomEnd)
        .min_width(MENU_WIDTH)
        .on_close(close_menu)
        .item(
            MenuItem::new("Rename…").on_select(move |state: &mut State| {
                close_menu(state);
                begin_rename(state, rename_item.clone());
            }),
        )
        .item(
            MenuItem::new(match is_pinned {
                Some(true) => "Unpin",
                _ => "Pin",
            })
            .disabled(is_pinned.is_none())
            .on_select(move |state: &mut State| {
                close_menu(state);
                let Some(current) = pinned(state, &pin_item) else {
                    return;
                };
                set_pinned(state, pin_item.clone(), !current);
            }),
        );
    let destinations = other_spaces(state);
    if !destinations.is_empty() {
        menu = menu.separator();
        for (destination, title) in destinations {
            let moved = item.clone();
            menu = menu.item(MenuItem::new(format!("Move to {title}")).on_select_tx(
                move |state: &mut State, tx: &mut Tx| {
                    close_menu(state);
                    move_to_space(state, moved.clone(), destination.clone(), tx);
                },
            ));
        }
    }
    if let Some((x, y)) = point {
        let x = (x - MENU_WIDTH).clamp(0.0, (chrome_width - MENU_WIDTH).max(0.0));
        menu = menu.at(x, y);
    }
    menu.separator()
        .item(MenuItem::new("Close tab").danger(true).on_select_tx(
            move |state: &mut State, tx: &mut Tx| {
                close_menu(state);
                close_item(state, close_item_id.clone(), tx);
            },
        ))
        .build(harbour::kit(), layer)
}

/// The ellipsis at a row's end: opens the same menu the secondary press does.
pub(super) fn ellipsis(item: &SidebarItemID) -> El {
    let pressed = item.clone();
    rune_kit::IconButton::new(&icons::MORE)
        .variant(IconButtonVariant::GhostMuted)
        .control_size(ControlSize::Small)
        .label("Tab actions")
        .build(harbour::kit())
        .key(format!("rust-tab-more-{}", item.as_str()))
        .on_press_tx(move |state: &mut State, _tx: &mut Tx| {
            open_menu(state, pressed.clone(), None);
        })
}
