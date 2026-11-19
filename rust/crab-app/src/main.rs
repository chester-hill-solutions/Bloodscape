//! First Swift-free Rune browser consumer. The workspace is the domain owner;
//! this module keeps only presentation edits and native browser resources.
mod agent;
mod agent_journey;
mod approvals;
mod auth_flows;
mod components;
mod config;
mod control;
mod dialogs;
mod find_ui;
mod harbour;
mod icons;
mod library;
mod lifecycle;
mod native_flows;
mod omnibox;
mod page_surface;
mod persistence;
mod profiles;
mod settings;
mod spaces;
mod tab_menu;
mod ui;
use lifecycle::CloseFlow;

use crab_browser_core::BrowserCore;
use crab_cef::runtime::{BrowserId, CefPaths, CefRuntime, PendingPageDialog, ProfileId, Rect};
use crab_state::{
    Bookmarks, BookmarksFileStore, Downloads, DownloadsFileStore, EngineProfileID, History,
    HistoryFileStore, PaneID, SidebarItemID, SpaceID, WindowID, WorkspaceDocument,
};
use rune::tok::type_;
use rune::{
    App, AppSpec, Chrome, Cx, El, Key, KeyEvent, TextEdit, Tx, col, el, row, text, text_input,
};
use std::cell::RefCell;
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::rc::Rc;
use std::time::Duration;

type Engine = Rc<RefCell<Option<CefRuntime>>>;
type Attachment = Rc<RefCell<AttachmentState>>;

#[derive(Debug, Default)]
enum AttachmentState {
    #[default]
    Pending,
    Ready,
    Failed(String),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
enum AddressValidationError {
    Empty,
    Invalid,
    UnsupportedScheme,
}

impl AddressValidationError {
    fn message(self) -> &'static str {
        match self {
            Self::Empty => "Enter an address.",
            Self::Invalid => "Enter a valid address.",
            Self::UnsupportedScheme => "This address type is unavailable in the preview.",
        }
    }
}

/// Everything the shell owns for exactly one window.
///
/// Two layers live in this process. The window layer is what changes when a
/// person looks at another window: which space and tab it is on, the native
/// views it shows, the geometry the pages are placed in, pointer drags and the
/// overlays drawn over its own points. [`State`] keeps the other layer — the
/// workspace document, the stores, the agent session, the CEF runtime — because
/// each of those has exactly one owner for the whole app.
///
/// Rune starts a separate state value per window, so a second window needs a
/// second `WindowUI` and a shared app half; this type is the unit that makes
/// that possible without re-reading a thousand call sites.
struct WindowUI {
    /// The document window and space this shell window is showing.
    window: WindowID,
    space: SpaceID,
    /// The native view each tab paints in, for this window only.
    browsers: BTreeMap<SidebarItemID, BrowserId>,
    /// The omnibox text, its validation, and the composer draft.
    address: TextEdit,
    address_validation_error: Option<AddressValidationError>,
    draft: TextEdit,
    /// Where the page area sits, in this window's points.
    viewport: Rect,
    /// Content width in logical points, from the shell's own layout. Drives the
    /// adaptive column budget.
    window_width: f32,
    /// The rectangle each pane's page was last laid out in.
    pane_rects: BTreeMap<SidebarItemID, Rect>,
    /// Absolute rectangles of the tab rows and pane headers, for pointer drops.
    tab_row_rects: BTreeMap<SidebarItemID, [f32; 4]>,
    pane_header_rects: BTreeMap<SidebarItemID, [f32; 4]>,
    /// The pane whose header menu is open, if any.
    pane_menu: Option<SidebarItemID>,
    /// The tab a pointer drag is carrying, and where it would land.
    drag_tab: Option<SidebarItemID>,
    drop_preview: Option<(SidebarItemID, crab_state::PaneDropPosition)>,
    /// The tab row a pointer drag would drop onto, and whether it lands below it.
    row_drop: Option<(SidebarItemID, bool)>,
    /// The size and window origin of the pane area, so pane geometry can be
    /// resolved in the view and overlays can be placed inside it.
    pane_area: (f32, f32),
    pane_origin: (f32, f32),
    /// The person collapsed the contextual sidebar on purpose.
    context_collapsed: bool,
    loading: bool,
    can_back: bool,
    can_forward: bool,
    chrome_focused: bool,
    notice: String,
    /// The last main-frame load failure, so a notice can be cleared when a reload succeeds.
    page_error: Option<String>,
    observed_titles: BTreeMap<SidebarItemID, String>,
    recorded_visits: BTreeMap<SidebarItemID, String>,
    /// This window's close queue and the handle Rune gave it.
    close_flow: CloseFlow,
    shell: Rc<RefCell<Option<rune::WindowHandle>>>,
    pending_dialogs: Vec<PendingPageDialog>,
    /// The modal drawn over this window, and the text field it opened.
    review: Option<dialogs::Review>,
    dialog_prompt: TextEdit,
    last_chrome_edit: dialogs::ReturnFocus,
    /// Decodes the bundled Crab mark; the `Image` keeps its cache entry alive.
    grab: Option<rune::Image>,
    /// The panels and overlays this window draws.
    tab_menu: tab_menu::TabMenu,
    spaces: spaces::SpacesUi,
    omnibox: omnibox::OmniboxState,
    find: find_ui::FindState,
    native_flows: native_flows::NativeFlows,
    auth_flows: auth_flows::AuthFlows,
    library: library::LibraryState,
    settings: settings::SettingsState,
    components: components::ComponentsState,
}

impl WindowUI {
    fn new(window: WindowID, space: SpaceID, url: &str) -> Self {
        let mut address = TextEdit::default();
        address.replace_text(url.to_owned());
        Self {
            window,
            space,
            browsers: BTreeMap::new(),
            address,
            address_validation_error: None,
            draft: TextEdit::default(),
            viewport: Rect {
                x: 220.0,
                y: 74.0,
                width: 772.0,
                height: 786.0,
            },
            window_width: 1_280.0,
            pane_rects: BTreeMap::new(),
            tab_row_rects: BTreeMap::new(),
            pane_header_rects: BTreeMap::new(),
            pane_menu: None,
            drag_tab: None,
            drop_preview: None,
            row_drop: None,
            pane_area: (0.0, 0.0),
            pane_origin: (0.0, 0.0),
            context_collapsed: false,
            loading: true,
            can_back: false,
            can_forward: false,
            chrome_focused: false,
            notice: String::new(),
            page_error: None,
            observed_titles: BTreeMap::new(),
            recorded_visits: BTreeMap::new(),
            close_flow: CloseFlow::default(),
            shell: Rc::new(RefCell::new(None)),
            pending_dialogs: Vec::new(),
            review: None,
            dialog_prompt: TextEdit::default(),
            last_chrome_edit: dialogs::ReturnFocus::Page,
            grab: None,
            tab_menu: tab_menu::TabMenu::default(),
            spaces: spaces::SpacesUi::default(),
            omnibox: omnibox::OmniboxState::default(),
            find: find_ui::FindState::default(),
            native_flows: native_flows::NativeFlows::default(),
            auth_flows: auth_flows::AuthFlows::default(),
            library: library::LibraryState::default(),
            settings: settings::SettingsState::default(),
            components: components::ComponentsState::default(),
        }
    }
}

/// The app half of the shell, plus the one window this state value belongs to.
///
/// The split is in the field paths, not just the type: a window-level field is
/// `state.ui.address`, an app-level one `state.document`. That keeps the two
/// layers honest at every call site, and keeps Rust's field-level borrows —
/// `&state.ui.browsers` and `&mut state.ui.observed_titles` are still disjoint
/// places, so a poll does not have to clone the map it is iterating.
struct State {
    document: WorkspaceDocument,
    persistence: Option<persistence::Persistence>,
    agent: Option<crab_agent::endpoint::ReadEndpoint>,
    agent_clients: usize,
    agent_activity: Vec<crab_agent::endpoint::AgentActivity>,
    agent_support: Option<PathBuf>,
    agent_mode: Option<config::AgentMode>,
    approvals: Vec<crab_agent::endpoint::ApprovalRequest>,
    journey: agent::JourneyState,
    profile_ui: profiles::ProfileUi,
    /// The person's visit log, with per-profile attribution. A tab records one
    /// entry per settled address, so repeated polls do not flood it.
    history: History,
    bookmarks: Bookmarks,
    downloads: Downloads,
    /// The window this state value shows. App-level and window-level fields are
    /// one type here; W2 gives each window its own `WindowUI`.
    ui: WindowUI,
    next_id: u64,
    engine: Engine,
    attached: Attachment,
    initial_url: String,
    /// `--core-journey`: run the shared journey once, print the receipt, close.
    core_journey: bool,
    journey_done: bool,
    shutdown: bool,
}

impl State {
    fn new(engine: Engine, attached: Attachment, url: String) -> Self {
        let window = WindowID::new("00000000-0000-4000-8000-000000000001");
        let space = SpaceID::new("00000000-0000-4000-8000-000000000002");
        let document = WorkspaceDocument::bootstrap_single_tab(
            EngineProfileID::new("00000000-0000-4000-8000-000000000003"),
            "Internal preview",
            "rust-browser-disposable",
            window.clone(),
            space.clone(),
            PaneID::new("00000000-0000-4000-8000-000000000004"),
            SidebarItemID::new("00000000-0000-4000-8000-000000000005"),
            "Tab 1",
            Some(url.clone()),
        );
        Self {
            document,
            persistence: None,
            agent: None,
            agent_clients: 0,
            agent_activity: Vec::new(),
            agent_support: None,
            agent_mode: None,
            approvals: Vec::new(),
            journey: agent::JourneyState::default(),
            profile_ui: profiles::ProfileUi::default(),
            history: History::default(),
            bookmarks: Bookmarks::default(),
            downloads: Downloads::default(),
            ui: WindowUI::new(window, space, &url),
            next_id: 6,
            engine,
            attached,
            initial_url: url,
            core_journey: false,
            journey_done: false,
            shutdown: false,
        }
    }

    fn active_id(&self) -> Option<SidebarItemID> {
        self.document
            .active_item(&self.ui.window)
            .map(|item| item.id.clone())
    }

    fn active_browser(&self) -> Option<BrowserId> {
        self.active_id()
            .and_then(|id| self.ui.browsers.get(&id).copied())
    }

    fn sync_browsers(&mut self) -> bool {
        if !matches!(*self.attached.borrow(), AttachmentState::Ready)
            || self.ui.close_flow.window_closing()
        {
            return false;
        }
        let tabs = self
            .document
            .tabs(&self.ui.window, &self.ui.space)
            .unwrap_or_default();
        let visible: std::collections::BTreeSet<SidebarItemID> =
            pane_items(self).into_iter().map(|(_, item)| item).collect();
        let engine = self.engine.clone();
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        if !runtime.context_ready() {
            return false;
        }
        let mut changed = false;
        // Retain native resources for other spaces and other panes, but never
        // leave them visible: only the shown panes paint a page.
        for (item, browser) in self.ui.browsers.iter() {
            if visible.contains(item) {
                continue;
            }
            if let Err(error) = runtime.set_visible(*browser, false) {
                self.ui.notice = error.to_string();
            }
        }
        for tab in tabs {
            let profile = match profiles::spec_for_item(self, &tab.id) {
                Ok(profile) => profile,
                Err(error) => {
                    self.ui.notice = error;
                    continue;
                }
            };
            let id = if let Some(id) = self.ui.browsers.get(&tab.id) {
                if runtime.browser_profile(*id).ok().as_ref() != Some(&profile) {
                    self.ui.notice = "This tab's profile no longer matches its browser.".into();
                    let _ = runtime.set_visible(*id, false);
                    continue;
                }
                *id
            } else {
                match runtime.create_browser_in_profile(
                    &profile,
                    self.ui.viewport,
                    tab.url.as_deref().unwrap_or("about:blank"),
                ) {
                    Ok(id) => {
                        eprintln!(
                            "RUST_BROWSER_CREATED item={} browser={id:?} profile={}",
                            tab.id.as_str(),
                            profile.id.as_str()
                        );
                        self.ui.browsers.insert(tab.id.clone(), id);
                        if tab.is_active && chrome_owns_focus(self) {
                            let _ = runtime.focus(id, false);
                        }
                        self.ui.notice.clear();
                        changed = true;
                        id
                    }
                    Err(error) => {
                        let message = match error {
                            crab_cef::runtime::CefError::ProfileContextNotReady(_) => {
                                "Opening profile…".to_owned()
                            }
                            error => error.to_string(),
                        };
                        changed |= self.ui.notice != message;
                        self.ui.notice = message;
                        continue;
                    }
                }
            };
            if let Err(error) = runtime.set_visible(
                id,
                visible.contains(&tab.id)
                    && !auth_flows::review_open(self)
                    && !approvals::pending(self),
            ) {
                let message = error.to_string();
                changed |= self.ui.notice != message;
                self.ui.notice = message;
            }
        }
        changed
    }
}

fn initial_state() -> State {
    State::new(
        Rc::new(RefCell::new(None)),
        Rc::new(RefCell::new(AttachmentState::Pending)),
        "about:blank".into(),
    )
}

/// Records one visit for the active tab's own profile. Agent and private
/// profiles are never recorded, and a repeated poll of the same settled address
/// is not a second visit.
fn record_settled_visit(state: &mut State, url: &str) {
    if !History::is_recordable(url) {
        return;
    }
    let Some(item) = state.active_id() else {
        return;
    };
    if state
        .ui
        .recorded_visits
        .get(&item)
        .is_some_and(|recorded| recorded == url)
    {
        return;
    }
    let workspace = state.document.workspace();
    let Some((_, space_id)) = workspace.item_location(&item) else {
        return;
    };
    let Some(space) = workspace
        .window(&state.ui.window)
        .and_then(|window| window.space(space_id))
    else {
        return;
    };
    let profile_id = space.profile_id.clone();
    let Some(profile) = workspace
        .profiles
        .iter()
        .filter_map(|value| crab_state::Profile::from_value(value).ok())
        .find(|profile| profile.id == profile_id)
    else {
        return;
    };
    if profile.is_agent_profile || profile.is_incognito {
        return;
    }
    let title = state
        .ui
        .observed_titles
        .get(&item)
        .cloned()
        .unwrap_or_default();
    if state
        .history
        .record(url, &title, Some(&profile_id), seconds_since_2001())
    {
        state.ui.recorded_visits.insert(item, url.to_owned());
    }
}

/// Saves the active page, or removes it when it is already saved. The profile
/// is the tab's own space, so a bookmark never appears under another identity.
fn toggle_bookmark(state: &mut State) {
    let Some(item) = state.active_id() else {
        state.ui.notice = "This page cannot be bookmarked.".into();
        return;
    };
    let Some(url) = state
        .document
        .current_url(&state.ui.window)
        .map(str::to_owned)
    else {
        state.ui.notice = "This page cannot be bookmarked.".into();
        return;
    };
    if !Bookmarks::is_bookmarkable(&url) {
        state.ui.notice = "This page cannot be bookmarked.".into();
        return;
    }
    if state.bookmarks.contains(&url) {
        state.bookmarks.remove_url(&url);
        state.ui.notice = "Bookmark removed".into();
        return;
    }
    let workspace = state.document.workspace();
    let profile_id = workspace
        .item_location(&item)
        .and_then(|(_, space)| workspace.window(&state.ui.window)?.space(space))
        .map(|space| space.profile_id.clone());
    let Some(profile_id) = profile_id else {
        state.ui.notice = "This page cannot be bookmarked.".into();
        return;
    };
    let title = state
        .ui
        .observed_titles
        .get(&item)
        .cloned()
        .unwrap_or_default();
    if state
        .bookmarks
        .add(&url, &title, Some(&profile_id), seconds_since_2001())
    {
        state.ui.notice = "Bookmark saved".into();
    } else {
        state.ui.notice = "This page cannot be bookmarked.".into();
    }
}

fn seconds_since_2001() -> f64 {
    const REFERENCE_OFFSET: f64 = 978_307_200.0;
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_secs_f64() - REFERENCE_OFFSET)
        .unwrap_or_default()
}

fn chrome_owns_focus(state: &State) -> bool {
    state.ui.address.focused
        || state.ui.draft.focused
        || state.ui.dialog_prompt.focused
        || state.ui.find.query.focused
        || tab_menu::is_renaming(state)
        || library::is_open(state)
        || profiles::switcher_open(state)
        || native_flows::review_open(state)
        || auth_flows::review_open(state)
}

fn resolve_tab_title(
    custom_title: Option<&str>,
    observed_title: Option<&str>,
    fallback: &str,
) -> String {
    if let Some(title) = custom_title.filter(|title| !title.trim().is_empty()) {
        return title.to_owned();
    }
    if let Some(title) = observed_title.filter(|title| !title.trim().is_empty()) {
        return if title == "about:blank" {
            "New Tab".into()
        } else {
            title.to_owned()
        };
    }
    if fallback == "about:blank" {
        "New Tab".into()
    } else {
        fallback.to_owned()
    }
}

fn display_tab_title(state: &State, item: &SidebarItemID, fallback: &str) -> String {
    let custom = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.item(item))
        .and_then(|item| item.custom_title.as_deref())
        .filter(|title| !title.trim().is_empty());
    let observed = state
        .ui
        .observed_titles
        .get(item)
        .map(String::as_str)
        .filter(|title| !title.trim().is_empty());
    resolve_tab_title(custom, observed, fallback)
}

fn clear_address_validation_error(state: &mut State) {
    if let Some(error) = state.ui.address_validation_error.take() {
        if state.ui.notice == error.message() {
            state.ui.notice.clear();
        }
    }
}

fn window_has_tabs(state: &State) -> bool {
    state
        .document
        .workspace()
        .window(&state.ui.window)
        .is_some_and(|window| {
            window.spaces.iter().any(|space| {
                state
                    .document
                    .tabs(&state.ui.window, &space.id)
                    .is_some_and(|tabs| !tabs.is_empty())
            })
        })
}

fn request_close(state: &mut State, tx: &mut Tx) {
    tab_menu::settle(state, tx);
    omnibox::dismiss(state, tx);
    auth_flows::cancel_review(state, tx);
    if native_flows::guard_close(state, native_flows::CloseIntent::Window, tx) {
        return;
    }
    request_close_confirmed(state, tx);
}

fn request_close_confirmed(state: &mut State, tx: &mut Tx) {
    if !state.ui.close_flow.window_closing() {
        if !persistence::flush(state) {
            tx.wake_after(Duration::from_millis(1));
            return;
        }
        let active = state.active_id();
        let mut items = state
            .document
            .workspace()
            .window(&state.ui.window)
            .map(|window| {
                window
                    .spaces
                    .iter()
                    .flat_map(|space| {
                        state
                            .document
                            .tabs(&state.ui.window, &space.id)
                            .unwrap_or_default()
                    })
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        // The whole window closes, including concealed profile spaces.
        items.sort_by_key(|tab| Some(&tab.id) != active.as_ref());
        state
            .ui
            .close_flow
            .request_window(items.into_iter().map(|tab| tab.id));
        eprintln!("RUST_BROWSER_CLOSE_REQUESTED");
        advance_close(state);
    }
    tx.wake_after(Duration::from_millis(1));
}

fn native_close(state: &mut State, tx: &mut Tx) {
    if state.shutdown {
        return;
    }
    request_close(state, tx);
    // Rune hides ordinary windows before on_close. Keep this retained host
    // visible while native pages await deliberate Review/Stay/Leave.
    if let Some(window) = state.ui.shell.borrow().as_ref() {
        window.show();
    }
}

fn commit_closed_tab(state: &mut State, item: &SidebarItemID) {
    let active_closed = state.active_id().as_ref() == Some(item);
    state.ui.browsers.remove(item);
    state.ui.observed_titles.remove(item);
    state.ui.recorded_visits.remove(item);
    state.ui.close_flow.closed(item);
    if let Some((window, space)) = state
        .document
        .workspace()
        .item_location(item)
        .map(|(window, space)| (window.clone(), space.clone()))
    {
        if let Err(error) = state.document.close_tab(&window, &space, item, false, 0.0) {
            state.ui.notice = error.to_string();
        }
    }
    // The close queue can move to a peer while navigation is disabled. Keep
    // its address truthful without replacing an in-progress address draft.
    let current = state
        .document
        .current_url(&state.ui.window)
        .unwrap_or("about:blank")
        .to_owned();
    if (active_closed || !state.ui.address.focused) && state.ui.address.text != current {
        clear_address_validation_error(state);
        state.ui.address.replace_text(current);
    }
}

/// Borrow the windowed engine as `BrowserCore`, with the shell's tabs attached.
///
/// The shell still owns creation (it is profile-aware) and window chrome
/// (resize, focus, find, dialogs); the browsing verbs it shares with the
/// headless engine go through this seam instead of the runtime directly.
fn with_browser_core<R>(
    state: &State,
    run: impl FnOnce(&mut crab_cef_core::CefBrowser<'_>) -> R,
) -> Option<R> {
    let mut slot = state.engine.borrow_mut();
    let runtime = slot.as_mut()?;
    let mut core = crab_cef_core::CefBrowser::new(runtime, state.ui.viewport);
    for (item, browser) in &state.ui.browsers {
        core.attach(item.as_str().to_owned(), *browser);
    }
    Some(run(&mut core))
}

/// The tab id the shell uses for `browser`.
fn item_for_browser(state: &State, browser: BrowserId) -> Option<String> {
    state
        .ui
        .browsers
        .iter()
        .find_map(|(item, id)| (*id == browser).then(|| item.as_str().to_owned()))
}

fn core_request(tool: &str, arguments: serde_json::Value) -> crab_browser_core::Request {
    crab_browser_core::Request {
        tool: tool.to_owned(),
        arguments: match arguments {
            serde_json::Value::Object(map) => map,
            _ => serde_json::Map::new(),
        },
    }
}

fn advance_close(state: &mut State) {
    while let Some(item) = state.ui.close_flow.next() {
        if !state.ui.browsers.contains_key(&item) {
            commit_closed_tab(state, &item);
            continue;
        }
        let tab = item.as_str().to_owned();
        if let Some(result) = with_browser_core(state, |core| core.close_tab(&tab)) {
            if let Err(error) = result {
                state.ui.notice = error.message;
                state.ui.close_flow.cancel(&item);
            }
        }
        break;
    }
}

fn select_tab(state: &mut State, item: SidebarItemID, tx: &mut Tx) {
    state.ui.pane_menu = None;
    if auth_flows::review_open(state) {
        return;
    }
    if state.ui.close_flow.window_closing() {
        return;
    }
    tab_menu::settle(state, tx);
    omnibox::dismiss(state, tx);
    match state
        .document
        .select_item(&state.ui.window, &state.ui.space, &item)
    {
        Ok(_) => {
            clear_address_validation_error(state);
            state.ui.address.replace_text(
                state
                    .document
                    .current_url(&state.ui.window)
                    .unwrap_or("about:blank"),
            );
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.chrome_focused = false;
            tx.blur();
            state.sync_browsers();
            if let (Some(id), Some(runtime)) =
                (state.active_browser(), state.engine.borrow_mut().as_mut())
            {
                let _ = runtime.focus(id, true);
            }
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
    tx.wake_after(Duration::from_millis(1));
}

fn new_tab(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    if state.ui.close_flow.window_closing() {
        return;
    }
    if state.next_id > 999_999_999_997 {
        state.ui.notice = "Workspace ID sequence is exhausted".into();
        return;
    }
    let item = SidebarItemID::new(format!("00000000-0000-4000-8000-{:012}", state.next_id));
    state.next_id += 1;
    let pane = PaneID::new(format!("00000000-0000-4000-8000-{:012}", state.next_id));
    state.next_id += 1;
    match state.document.open_tab(
        &state.ui.window,
        &state.ui.space,
        pane,
        item.clone(),
        None,
        Some("about:blank".into()),
        true,
    ) {
        Ok(()) => {
            select_tab(state, item, tx);
            focus_location(state, tx);
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

/// Split the active pane and focus the new tab beside it.
fn split_active_pane(state: &mut State, tx: &mut Tx) {
    split_active_pane_along(state, tx, crab_state::PaneArrangement::Row);
}

/// Split the active pane, stacking the new pane below when `axis` is a column.
fn split_active_pane_along(state: &mut State, tx: &mut Tx, axis: crab_state::PaneArrangement) {
    if auth_flows::review_open(state) || state.ui.close_flow.window_closing() {
        return;
    }
    let Some(source) = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.effective_active_pane_id())
        .cloned()
    else {
        state.ui.notice = "There is no pane to split".into();
        return;
    };
    if state.next_id > 999_999_999_997 {
        state.ui.notice = "Workspace ID sequence is exhausted".into();
        return;
    }
    let item = SidebarItemID::new(format!("00000000-0000-4000-8000-{:012}", state.next_id));
    state.next_id += 1;
    let pane = PaneID::new(format!("00000000-0000-4000-8000-{:012}", state.next_id));
    state.next_id += 1;
    match state.document.split_pane(
        &state.ui.window,
        &state.ui.space,
        &source,
        pane,
        item.clone(),
        None,
        Some("about:blank".into()),
        axis,
        false,
    ) {
        Ok(()) => {
            select_tab(state, item, tx);
            focus_location(state, tx);
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

/// Which half of a header a pointer is over: left/right for a row group,
/// above/below for a stacked one.
fn drop_side(rect: [f32; 4], point: (f32, f32), column: bool) -> crab_state::PaneDropPosition {
    if column {
        if point.1 < rect[1] + rect[3] / 2.0 {
            crab_state::PaneDropPosition::Top
        } else {
            crab_state::PaneDropPosition::Bottom
        }
    } else if point.0 < rect[0] + rect[2] / 2.0 {
        crab_state::PaneDropPosition::Left
    } else {
        crab_state::PaneDropPosition::Right
    }
}

/// Where a pointer at `point` would drop the tab being dragged.
///
/// The pane header is the target: it is Rune-drawn, so it sees the pointer even
/// though the page below it is a native view. The header's own group axis picks
/// which halves mean left/right and which mean above/below.
fn drop_target(
    state: &State,
    point: (f32, f32),
) -> Option<(SidebarItemID, crab_state::PaneDropPosition)> {
    let layout = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.effective_pane_layout())?;
    for (item, rect) in &state.ui.pane_header_rects {
        let inside = point.0 >= rect[0]
            && point.0 <= rect[0] + rect[2]
            && point.1 >= rect[1]
            && point.1 <= rect[1] + rect[3];
        if !inside {
            continue;
        }
        let pane = state
            .document
            .workspace()
            .window(&state.ui.window)
            .and_then(|window| window.space(&state.ui.space))
            .and_then(|space| space.content.iter().find(|pane| &pane.item_id == item))
            .map(|pane| pane.id.clone())?;
        let column = layout.group_arrangement(&pane) == Some(crab_state::PaneArrangement::Column);
        return Some((item.clone(), drop_side(*rect, point, column)));
    }
    None
}

/// The tab row a pointer drag is over, and whether the pointer is past its middle.
/// Rows inside folders do not register, so a drop there lands nowhere.
fn drop_target_tab(state: &State, point: (f32, f32)) -> Option<(SidebarItemID, bool)> {
    for (item, rect) in &state.ui.tab_row_rects {
        let inside = point.0 >= rect[0]
            && point.0 <= rect[0] + rect[2]
            && point.1 >= rect[1]
            && point.1 <= rect[1] + rect[3];
        if inside {
            return Some((item.clone(), point.1 > rect[1] + rect[3] / 2.0));
        }
    }
    None
}

/// Close the tab a row or its menu names, through the same guards ⌘W uses.
fn close_tab_item(state: &mut State, item: SidebarItemID, tx: &mut Tx) {
    if auth_flows::review_open(state) || !state.ui.close_flow.idle() {
        return;
    }
    tab_menu::settle(state, tx);
    omnibox::dismiss(state, tx);
    if native_flows::guard_close(state, native_flows::CloseIntent::Tab(item.clone()), tx) {
        return;
    }
    close_tab_confirmed(state, &item, tx);
}

/// Swap the active tab's pane with its left (-1) or right (+1) neighbour.
fn move_tab_sideways(state: &mut State, tx: &mut Tx, delta: isize) {
    if auth_flows::review_open(state) || state.ui.close_flow.window_closing() {
        return;
    }
    let Some(item) = state.active_id() else {
        return;
    };
    match state
        .document
        .move_pane_by(&state.ui.window, &state.ui.space, &item, delta)
    {
        Ok(()) => {
            state.sync_browsers();
            tx.wake_after(Duration::from_millis(1));
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

/// Give every pane an equal share of the page area.
fn equalize_panes(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) || state.ui.close_flow.window_closing() {
        return;
    }
    match state
        .document
        .equalize_panes(&state.ui.window, &state.ui.space)
    {
        Ok(()) => {
            state.sync_browsers();
            tx.wake_after(Duration::from_millis(1));
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

/// Rotate the active pane's group onto the other axis.
fn rotate_panes(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) || state.ui.close_flow.window_closing() {
        return;
    }
    let Some(pane) = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.effective_active_pane_id())
        .cloned()
    else {
        state.ui.notice = "There is no pane to rotate".into();
        return;
    };
    match state
        .document
        .toggle_pane_orientation(&state.ui.window, &state.ui.space, &pane)
    {
        Ok(()) => {
            state.sync_browsers();
            tx.wake_after(std::time::Duration::from_millis(1));
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

fn close_tab(state: &mut State, tx: &mut Tx) {
    let Some(item) = state.active_id() else {
        return;
    };
    close_tab_item(state, item, tx);
}

fn close_tab_confirmed(state: &mut State, item: &SidebarItemID, tx: &mut Tx) {
    if !state.ui.close_flow.idle() {
        return;
    }
    if !state.ui.close_flow.request_tab(item.clone()) {
        return;
    }
    if !state.ui.browsers.contains_key(item) {
        commit_closed_tab(state, item);
        return;
    }
    let tab = item.as_str().to_owned();
    if let Some(result) = with_browser_core(state, |core| core.close_tab(&tab)) {
        if let Err(error) = result {
            state.ui.notice = error.message;
            state.ui.close_flow.cancel(item);
        }
    }
    tx.wake_after(Duration::from_millis(1));
}

fn submitted_url(input: &str) -> Result<String, AddressValidationError> {
    let input = input.trim();
    if input.is_empty() {
        return Err(AddressValidationError::Empty);
    }
    let resolved = crab_state::resolve_address(input).ok_or(AddressValidationError::Invalid)?;
    let scheme = resolved.url.split(':').next().unwrap_or("");
    if matches!(scheme, "http" | "https" | "file") || resolved.url == "about:blank" {
        Ok(resolved.url)
    } else {
        Err(AddressValidationError::UnsupportedScheme)
    }
}

/// A new load starts: clear the previous page's failure and its notice. If this load fails too,
/// the snapshot sets them again.
fn reset_page_error(state: &mut State) {
    state.ui.page_error = None;
    state.ui.notice.clear();
}

fn navigate(state: &mut State, tx: &mut Tx) {
    reset_page_error(state);
    if auth_flows::review_open(state) {
        return;
    }
    let url = match submitted_url(&state.ui.address.text) {
        Ok(url) => {
            clear_address_validation_error(state);
            url
        }
        Err(error) => {
            state.ui.address_validation_error = Some(error);
            state.ui.notice = error.message().into();
            return;
        }
    };
    if state.ui.close_flow.window_closing() {
        return;
    }
    omnibox::dismiss(state, tx);
    if let Some(id) = state.active_browser() {
        let tab = item_for_browser(state, id);
        let outcome = tab.as_deref().and_then(|tab| {
            with_browser_core(state, |core| {
                core.execute(&core_request(
                    "navigate",
                    serde_json::json!({"tab_id": tab, "url": url}),
                ))
            })
        });
        if let Some(result) = outcome {
            match result {
                Ok(_) => {
                    state.ui.notice.clear();
                    state.ui.address.focused = false;
                    state.ui.chrome_focused = false;
                    tx.blur();
                    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                        let _ = runtime.focus(id, true);
                    }
                }
                Err(error) => state.ui.notice = error.message,
            }
        }
    }
    tx.wake_after(Duration::from_millis(1));
}

fn focus_location(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    tab_menu::settle(state, tx);
    state.ui.draft.focused = false;
    state.ui.address.focused = true;
    state
        .ui
        .address
        .set_selection(0, state.ui.address.text.len());
    if let (Some(id), Some(runtime)) = (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(id, false);
    }
    state.ui.chrome_focused = true;
    tx.focus("rust-address", false);
    omnibox::open(state);
}

fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if state.ui.components.open {
        if event.is_command('q') {
            request_close(state, tx);
            return true;
        }
        if event.key == Key::Escape {
            components::close(state);
            return true;
        }
        return false;
    }
    if auth_flows::key(state, event, tx) {
        return true;
    }
    if auth_flows::review_open(state) {
        if event.is_command('q') {
            request_close(state, tx);
            return true;
        }
        return false;
    }
    if native_flows::key(state, event, tx) {
        return true;
    }
    if library::key(state, event, tx) {
        return true;
    }
    if profiles::key(state, event, tx) {
        return true;
    }
    if event.key == Key::Escape {
        if state.ui.pane_menu.take().is_some() {
            return true;
        }
        if dialogs::escape(state, tx) {
            return true;
        }
    }
    if event.is_command('q') {
        request_close(state, tx);
        return true;
    }
    if state.ui.close_flow.window_closing() {
        return false;
    }
    if approvals::pending(state) {
        if event.key == Key::Escape {
            approvals::deny(state);
            return true;
        }
        if event.key == Key::Enter {
            approvals::allow_once(state);
            return true;
        }
    }
    if event.is_command('f') {
        if !native_flows::review_open(state) && !auth_flows::review_open(state) {
            find_ui::open(state, tx);
        }
        return true;
    }
    if find_ui::key(state, event, tx) {
        return true;
    }
    if event.is_command('l') {
        focus_location(state, tx);
        return true;
    }
    if event.is_command('t') {
        new_tab(state, tx);
        return true;
    }
    if event.is_command('w') {
        close_tab(state, tx);
        return true;
    }
    if event.is_command('d') {
        toggle_bookmark(state);
        return true;
    }
    if event.is_command('y') {
        library::open(state, tx);
        return true;
    }
    if event.key == Key::Escape && state.ui.address.focused {
        state.ui.address.replace_text(
            state
                .document
                .current_url(&state.ui.window)
                .unwrap_or("about:blank"),
        );
        clear_address_validation_error(state);
        state.ui.address.focused = false;
        state.ui.chrome_focused = false;
        tx.blur();
        if let (Some(id), Some(runtime)) =
            (state.active_browser(), state.engine.borrow_mut().as_mut())
        {
            let _ = runtime.focus(id, true);
        }
        return true;
    }
    false
}

fn poll(state: &mut State, _: f64, tx: &mut Tx) -> bool {
    if state.shutdown {
        return false;
    }
    if state.core_journey && !state.journey_done {
        core_journey(state, tx);
    }
    use crab_cef::macos_application::{ApplicationCommand, take_application_command};
    let mut changed = false;
    if crab_cef::macos_application::take_quit_request() {
        request_close(state, tx);
    }
    while let Some(command) = take_application_command() {
        if state.ui.close_flow.window_closing() {
            continue;
        }
        if auth_flows::review_open(state) && !matches!(command, ApplicationCommand::Quit) {
            continue;
        }
        match command {
            ApplicationCommand::FocusLocation => focus_location(state, tx),
            ApplicationCommand::FocusFind => {
                if !native_flows::review_open(state) && !auth_flows::review_open(state) {
                    find_ui::open(state, tx);
                }
            }
            ApplicationCommand::NewTab => new_tab(state, tx),
            ApplicationCommand::CloseTab => close_tab(state, tx),
            ApplicationCommand::Quit => request_close(state, tx),
            ApplicationCommand::ChangeProfile | ApplicationCommand::NewProfile => {
                profiles::open_switcher(state, tx);
            }
            ApplicationCommand::Reload => {
                if let (Some(id), Some(runtime)) =
                    (state.active_browser(), state.engine.borrow_mut().as_mut())
                {
                    if let Err(error) = runtime.reload(id) {
                        state.ui.notice = error.to_string();
                    }
                }
            }
        }
        changed = true;
    }
    if state.ui.draft.focused {
        state.ui.last_chrome_edit = dialogs::ReturnFocus::Draft;
    } else if state.ui.address.focused {
        state.ui.last_chrome_edit = dialogs::ReturnFocus::Address;
    }
    let engine = state.engine.clone();
    let (closed, cancelled, pending) = {
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        if let Err(error) = runtime.pump() {
            state.ui.notice = error.to_string();
        }
        let closed = state
            .ui
            .browsers
            .iter()
            .filter_map(|(item, id)| {
                runtime
                    .browser_state(*id)
                    .ok()
                    .filter(|snapshot| snapshot.closed)
                    .map(|_| item.clone())
            })
            .collect::<Vec<_>>();
        let cancelled = runtime.take_cancelled_close_requests().unwrap_or_default();
        (
            closed,
            cancelled,
            runtime
                .pending_dialogs()
                .unwrap_or_default()
                .into_iter()
                .filter(|request| {
                    state.ui.close_flow.window_closing()
                        || profiles::spec_for_space(state, &state.ui.space)
                            .ok()
                            .is_some_and(|profile| {
                                runtime.browser_profile(request.browser_id).ok().as_ref()
                                    == Some(&profile)
                            })
                })
                .collect(),
        )
    };
    for id in cancelled {
        if let Some(item) = state
            .ui
            .browsers
            .iter()
            .find_map(|(item, browser)| (*browser == id).then(|| item.clone()))
        {
            changed |= state.ui.close_flow.cancel(&item);
        }
    }
    for item in closed {
        commit_closed_tab(state, &item);
        changed = true;
    }
    changed |= dialogs::refresh(state, pending, tx);
    advance_close(state);
    if !state.ui.close_flow.window_closing()
        && state.ui.close_flow.idle()
        && !window_has_tabs(state)
    {
        request_close(state, tx);
    }
    changed |= sync_page_focus(state);
    changed |= state.sync_browsers();
    changed |= profiles::poll(state, tx);
    changed |= library::poll(state, tx);
    changed |= persistence::poll(state, tx);
    changed |= find_ui::poll(state, tx);
    changed |= auth_flows::refresh(state, tx);
    changed |= native_flows::refresh(state, tx);
    changed |= tab_menu::poll(state, tx);
    if state.ui.close_flow.window_closing() && state.ui.close_flow.drained() {
        agent::stop(state);
    }
    let mut slot = engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return false;
    };
    if state.ui.close_flow.window_closing() {
        if !state.ui.close_flow.drained() {
            tx.wake_after(runtime.next_work_delay().min(Duration::from_millis(50)));
            return changed;
        }
        match runtime.try_shutdown() {
            Ok(true) => {
                state.agent.take();
                state.shutdown = true;
                eprintln!("RUST_BROWSER_QUIT_AUDIT initialized=0 owned_browsers=0");
                tx.quit();
            }
            Ok(false) => tx.wake_after(runtime.next_work_delay().min(Duration::from_millis(50))),
            Err(error) => state.ui.notice = error.to_string(),
        }
        return true;
    }
    for (item, id) in &state.ui.browsers {
        if let Ok(snapshot) = runtime.browser_state(*id) {
            if snapshot.title.trim().is_empty() {
                changed |= state.ui.observed_titles.remove(item).is_some();
            } else if state.ui.observed_titles.get(item) != Some(&snapshot.title) {
                state
                    .ui
                    .observed_titles
                    .insert(item.clone(), snapshot.title.clone());
                changed = true;
            }
            if !snapshot.url.is_empty() {
                changed |= state
                    .document
                    .update_tab_url(item, Some(snapshot.url.clone()))
                    .unwrap_or(false);
            }
        }
    }
    if let Some(id) = state.active_browser() {
        if let Ok(snapshot) = runtime.browser_state(id) {
            changed |= state.ui.loading != snapshot.loading
                || state.ui.can_back != snapshot.can_go_back
                || state.ui.can_forward != snapshot.can_go_forward;
            state.ui.loading = snapshot.loading;
            state.ui.can_back = snapshot.can_go_back;
            state.ui.can_forward = snapshot.can_go_forward;
            if state.ui.page_error != snapshot.error {
                state.ui.page_error = snapshot.error.clone();
                changed = true;
            }
            if let Some(error) = &snapshot.error {
                if state.ui.notice != *error {
                    state.ui.notice = error.clone();
                    changed = true;
                }
            }
            if !snapshot.loading {
                record_settled_visit(state, &snapshot.url);
            }
        }
        // Native page clicks return focus from Rune edits to Chromium. Otherwise
        // a stale edit focus flag could steal it on the next scheduled pump.
        let native_page_focused = runtime.native_page_focused(id).ok().flatten() == Some(true);
        if native_page_focused {
            state.ui.last_chrome_edit = dialogs::ReturnFocus::Page;
        }
        if native_page_focused && state.ui.chrome_focused {
            tab_menu::settle(state, tx);
            omnibox::dismiss(state, tx);
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.find.query.focused = false;
            find_ui::page_focused(state);
            tx.blur();
            changed = true;
        }
        let chrome_focused = state.ui.address.focused
            || state.ui.draft.focused
            || tab_menu::is_renaming(state)
            || profiles::switcher_open(state)
            || state.ui.dialog_prompt.focused
            || state.ui.find.query.focused
            || native_flows::review_open(state)
            || auth_flows::review_open(state);
        if chrome_focused && !state.ui.chrome_focused {
            let _ = runtime.focus(id, false);
        }
        state.ui.chrome_focused = chrome_focused;
    }
    let url = state
        .document
        .current_url(&state.ui.window)
        .unwrap_or("about:blank")
        .to_owned();
    if !state.ui.address.focused && state.ui.address.text != url {
        clear_address_validation_error(state);
        state.ui.address.replace_text(url);
        changed = true;
    }
    tx.wake_after(runtime.next_work_delay().min(Duration::from_millis(250)));
    drop(slot);
    changed |= agent::poll(state);
    changed
}

fn purge_unused_profile_caches(state: &State) {
    let Ok(profiles) = state.document.profiles() else {
        return;
    };
    let live = profiles
        .iter()
        .filter_map(|profile| ProfileId::new(profile.id.as_str()).ok())
        .collect::<Vec<_>>();
    let mut slot = state.engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return;
    };
    match runtime.purge_unused_profile_caches(&live) {
        Ok(removed) if !removed.is_empty() => {
            eprintln!("RUST_PROFILE_CACHE_PURGED count={}", removed.len());
        }
        Ok(_) => {}
        Err(error) => eprintln!("RUST_PROFILE_CACHE_PURGE_FAILED {error}"),
    }
}

/// Run the shared `BrowserCore` journey through the CEF adapter, print it and close.
///
/// The windowed engine owns its tab, so the journey adopts the displayed tab
/// instead of opening one; everything after that is the same script the
/// headless engine runs.
fn core_journey(state: &mut State, tx: &mut Tx) {
    if !matches!(*state.attached.borrow(), AttachmentState::Ready) {
        return;
    }
    let Some(browser) = state.active_browser() else {
        return;
    };
    state.journey_done = true;
    let url = crab_browser_core::journey::fixture_url();
    let bounds = state.ui.viewport;
    let engine = state.engine.clone();
    let receipt = {
        let mut slot = engine.borrow_mut();
        let Some(mut runtime) = slot.take() else {
            return;
        };
        let receipt = {
            let mut core = crab_cef_core::CefBrowser::adopt(&mut runtime, browser, bounds);
            crab_browser_core::journey::run(&mut core, &url, true)
        };
        *slot = Some(runtime);
        receipt
    };
    println!("{}", serde_json::to_string(&receipt).unwrap());
    eprintln!(
        "RUST_BROWSER_CORE_JOURNEY ok={}",
        receipt.get("ok").and_then(serde_json::Value::as_bool) == Some(true)
    );
    request_close(state, tx);
}

fn setup(state: &mut State, waker: rune::Waker) {
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        runtime.set_waker(waker.clone());
    }
    state.ui.grab = Some(rune::ImageCache::new(waker).load(components::GRAB_PNG));
}

/// The split with `split_id` for the active space, plus the fraction it holds now.
fn pane_split(state: &State, split_id: &str) -> Option<(f64, crab_state::PaneSplitGeometry)> {
    let layout = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.effective_pane_layout())?;
    let geometry = crab_state::PaneGeometry::new(
        &layout,
        (state.ui.pane_area.0 as f64, state.ui.pane_area.1 as f64),
    );
    let split = geometry
        .splits
        .into_iter()
        .find(|split| split.id == split_id)?;
    let fraction = if split.span > 0.0 {
        split.leading_length / split.span
    } else {
        0.5
    };
    Some((fraction, split))
}

/// Follow a click into a pane's page.
///
/// CEF's view becomes AppKit's first responder when a person clicks the page,
/// which is the only signal the shell gets for "this pane is the one I am
/// using". Polling it keeps the active tab, the address and the pane border in
/// step without stealing focus back from the page. Rune draws its own text
/// fields, so "chrome owns focus" is not a reliable guard: a page that is
/// actually first responder wins.
fn sync_page_focus(state: &mut State) -> bool {
    if state.ui.close_flow.window_closing() {
        return false;
    }
    let panes = pane_items(state);
    if panes.len() < 2 {
        return false;
    }
    let active = state.active_id();
    let mut focused = None;
    {
        let mut slot = state.engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        for (_, item) in &panes {
            if Some(item) == active.as_ref() {
                continue;
            }
            let Some(browser) = state.ui.browsers.get(item).copied() else {
                continue;
            };
            if runtime.native_page_focused(browser).ok().flatten() == Some(true) {
                focused = Some(item.clone());
                break;
            }
        }
    }
    let Some(item) = focused else {
        return false;
    };
    if state
        .document
        .select_item(&state.ui.window, &state.ui.space, &item)
        .is_err()
    {
        return false;
    }
    state.ui.address.replace_text(
        state
            .document
            .current_url(&state.ui.window)
            .unwrap_or("about:blank"),
    );
    state.ui.address.focused = false;
    state.ui.draft.focused = false;
    true
}

/// The active space's panes and the tabs they show, in tree order.
fn pane_items(state: &State) -> Vec<(PaneID, SidebarItemID)> {
    let Some(space) = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
    else {
        return Vec::new();
    };
    space
        .content
        .iter()
        .map(|pane| (pane.id.clone(), pane.item_id.clone()))
        .collect()
}

/// Rail and agent column are fixed; the page keeps at least this much room.
const RAIL_WIDTH: f32 = 44.0;
/// The tab column's width in logical points.
const TAB_COLUMN_WIDTH: f32 = 168.0;
const CHAT_WIDTH: f32 = 296.0;
const PAGE_MIN_WIDTH: f32 = 600.0;

/// Whether the contextual sidebar is drawn.
///
/// A surface that lives inside the sidebar (settings, library, the profile
/// switcher) always reveals it. Otherwise the person's collapse wins, and below
/// the page budget the sidebar collapses on its own rather than squeezing the
/// page under [`PAGE_MIN_WIDTH`].
fn context_visible(width: f32, context_width: f32, collapsed: bool, forced: bool) -> bool {
    if forced {
        return true;
    }
    !collapsed && width - RAIL_WIDTH - CHAT_WIDTH - context_width >= PAGE_MIN_WIDTH
}

/// A split pane's own header: its title, a way to focus it, and a close action.
///
/// Only split layouts show this; a single pane keeps the top toolbar instead.
fn pane_header(state: &State, item: &SidebarItemID, focused: bool) -> El {
    let p = harbour::palette();
    let title = state
        .document
        .tabs(&state.ui.window, &state.ui.space)
        .and_then(|tabs| tabs.into_iter().find(|tab| &tab.id == item))
        .map(|tab| display_tab_title(state, item, &tab.title))
        .unwrap_or_else(|| "Tab".into());
    let select = item.clone();
    let close = item.clone();
    let menu = item.clone();
    let drop_rect = item.clone();
    row()
        .w_full()
        .h(24.0)
        .px(6.0)
        .gap(4.0)
        .center_y()
        .on_layout(move |state: &mut State, rect| {
            state.ui.pane_header_rects.insert(drop_rect.clone(), rect);
        })
        .fill(if focused {
            p.selected.alpha(0.55)
        } else {
            p.control.alpha(0.30)
        })
        .hit()
        .on_press_tx(move |state: &mut State, tx: &mut Tx| select_tab(state, select.clone(), tx))
        .child(
            text(title)
                .font(type_::LABEL)
                .color(if focused { p.text } else { p.secondary })
                .w(0.0)
                .grow(1.0)
                .single_line(),
        )
        .child(
            if state
                .ui
                .drop_preview
                .as_ref()
                .is_some_and(|(target, _)| target == item)
            {
                el().w(6.0)
                    .h_full()
                    .radius(3.0)
                    .fill(harbour::palette().focus.alpha(0.8))
            } else {
                el().w(0.0)
            },
        )
        .child(
            rune_kit::IconButton::new(&icons::MORE)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Small)
                .label("Pane actions")
                .on_press_tx(move |state: &mut State, _tx: &mut Tx| {
                    state.ui.pane_menu = if state.ui.pane_menu.as_ref() == Some(&menu) {
                        None
                    } else {
                        Some(menu.clone())
                    };
                })
                .build(harbour::kit()),
        )
        .child(
            rune_kit::IconButton::new(&icons::CLOSE)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Small)
                .label("Close pane")
                .on_press_tx(move |state: &mut State, tx: &mut Tx| {
                    close_tab_confirmed(state, &close, tx)
                })
                .build(harbour::kit()),
        )
}

/// The page area: one slot for a single pane, or the split layout.
fn pane_area(state: &State) -> El {
    let panes = pane_items(state);
    let active = state.active_id();
    if panes.len() <= 1 {
        return match panes.first().map(|(_, item)| item.clone()).or(active) {
            Some(item) => page_surface::pane_slot(item, true),
            None => el().w_full().h(0.0).grow(1.0),
        };
    }
    let layout = state
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.effective_pane_layout());
    let Some(layout) = layout else {
        return el().w_full().h(0.0).grow(1.0);
    };
    let geometry = crab_state::PaneGeometry::new(
        &layout,
        (state.ui.pane_area.0 as f64, state.ui.pane_area.1 as f64),
    );
    let mut canvas = el()
        .w_full()
        .h(0.0)
        .grow(1.0)
        .fill(harbour::palette().page)
        .on_layout(|state: &mut State, rect| {
            let size = (rect[2], rect[3]);
            if size.0.is_finite() && size.1.is_finite() && size.0 > 0.0 && size.1 > 0.0 {
                state.ui.pane_area = size;
            }
            if rect[0].is_finite() && rect[1].is_finite() {
                state.ui.pane_origin = (rect[0], rect[1]);
            }
        });
    let line = harbour::palette().line;
    for (pane, frame) in &geometry.frames {
        let Some(item) = panes
            .iter()
            .find(|(id, _)| id == pane)
            .map(|(_, item)| item.clone())
        else {
            continue;
        };
        let focused = active.as_ref() == Some(&item);
        canvas = canvas.child(
            col()
                .absolute(frame.x as f32, frame.y as f32)
                .w(frame.width as f32)
                .h(frame.height as f32)
                .fill(harbour::palette().page)
                .border(
                    1.0,
                    if focused {
                        harbour::palette().focus.alpha(0.5)
                    } else {
                        line
                    },
                )
                .child(pane_header(state, &item, focused))
                .child(page_surface::pane_slot(item, focused)),
        );
    }
    for split in &geometry.splits {
        let id = split.id.clone();
        let horizontal = split.arrangement == crab_state::PaneArrangement::Row;
        canvas = canvas.child(
            el().absolute(split.frame.x as f32, split.frame.y as f32)
                .w(split.frame.width as f32)
                .h(split.frame.height as f32)
                .fill(harbour::palette().line)
                .hit()
                .cursor(if horizontal {
                    rune::Cursor::ResizeColumn
                } else {
                    rune::Cursor::ResizeRow
                })
                .on_drag(
                    move |state: &mut State, drag: &mut rune::Drag, tx: &mut Tx| {
                        let Some((start, split)) = pane_split(state, &id) else {
                            return;
                        };
                        match drag.phase {
                            rune::Phase::Down => drag.data = start as f32,
                            rune::Phase::Move => {
                                let translation = if horizontal {
                                    drag.dx as f64
                                } else {
                                    drag.dy as f64
                                };
                                let Some(fraction) =
                                    split.fraction_from_start(drag.data as f64, translation)
                                else {
                                    return;
                                };
                                if state
                                    .document
                                    .resize_pane_split(
                                        &state.ui.window,
                                        &state.ui.space,
                                        &id,
                                        fraction,
                                    )
                                    .is_ok()
                                {
                                    tx.wake_after(Duration::from_millis(1));
                                }
                            }
                            rune::Phase::Up => {}
                        }
                    },
                ),
        );
    }
    canvas
}

fn view(state: &State, _: &mut Cx<State>) -> El {
    if state.ui.components.open {
        page_surface::park(state);
        return components::page(state);
    }
    // Menus and popovers mount here, above everything the window draws.
    let mut layer: Vec<El> = Vec::new();
    let p = harbour::palette();
    let available = matches!(*state.attached.borrow(), AttachmentState::Ready)
        && state.active_browser().is_some()
        && !state.ui.close_flow.window_closing()
        && !auth_flows::review_open(state);
    let rail_selection = if settings::is_open(state) {
        [false; 4]
    } else {
        library::rail_selection(state)
    };
    let rail_item = |icon: &'static rune::Icon, label: &'static str, selected: bool| {
        ui::RailItem::new(icon, label).selected(selected).build()
    };
    let switcher_open = profiles::switcher_open(state);
    // The tab column carries the row's own controls (pin, menu, close), so it is a
    // little wider than the rail's other lists: the title has to read.
    let context_width = if switcher_open {
        300.0
    } else {
        TAB_COLUMN_WIDTH
    };
    let show_context = context_visible(
        state.ui.window_width,
        context_width,
        state.ui.context_collapsed,
        switcher_open || settings::is_open(state) || library::is_open(state),
    );
    let rail = col()
        .key("rust-rail")
        .w(44.0)
        .min_w(44.0)
        .h_full()
        .gap(4.0)
        .padding(6.0)
        .fill(rune::Color::WHITE.alpha(0.035))
        .child(el().h(38.0))
        .child(
            el().h(24.0)
                .w_full()
                .center()
                .child(components::grab(state, 22.0)),
        )
        .child(el().h(8.0))
        .child(
            rail_item(&icons::DOC, "Page", rail_selection[0])
                .key("rust-rail-page")
                .on_press_tx(|state: &mut State, tx: &mut Tx| {
                    if settings::is_open(state) {
                        settings::close(state);
                    } else if library::is_open(state) {
                        library::close(state, tx);
                    }
                }),
        )
        .child(
            rail_item(&icons::CLOCK, "History", rail_selection[1])
                .key("rust-rail-history")
                .on_press_tx(|state: &mut State, tx: &mut Tx| {
                    settings::close(state);
                    library::open_history(state, tx);
                }),
        )
        .child(
            rail_item(&icons::BOOK, "Bookmarks", rail_selection[2])
                .key("rust-rail-bookmarks")
                .on_press_tx(|state: &mut State, tx: &mut Tx| {
                    settings::close(state);
                    library::open_bookmarks(state, tx);
                }),
        )
        .child(
            rail_item(&icons::DOWNLOAD, "Downloads", rail_selection[3])
                .key("rust-rail-downloads")
                .on_press_tx(|state: &mut State, tx: &mut Tx| {
                    settings::close(state);
                    library::open_downloads(state, tx);
                }),
        )
        .child(el().h(0.0).grow(1.0))
        .child(
            rail_item(&icons::PANEL, "Sidebar", show_context)
                .key("rust-rail-sidebar")
                .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                    state.ui.context_collapsed = !state.ui.context_collapsed;
                }),
        )
        .child(
            rail_item(&icons::SETTINGS, "Settings", settings::is_open(state))
                .key("rust-rail-settings")
                .on_press_tx(settings::toggle),
        )
        .child(el().h(6.0));
    let tabs = state
        .document
        .tabs(&state.ui.window, &state.ui.space)
        .unwrap_or_default();
    let tab_rows = spaces::entries(state)
        .into_iter()
        .filter_map(|entry| match entry {
            spaces::SpaceEntry::Folder { id, title, count } => {
                Some(spaces::folder_row(state, &id, &title, count))
            }
            spaces::SpaceEntry::Tab { id, depth } => {
                let tab = tabs.iter().find(|tab| tab.id == id)?;
                let item = tab.id.clone();
                let title = display_tab_title(state, &item, &tab.title);
                let needs_response = state.ui.browsers.get(&item).is_some_and(|browser| {
                    state
                        .ui
                        .pending_dialogs
                        .iter()
                        .any(|request| request.browser_id == *browser)
                        || native_flows::needs_response(state, *browser)
                        || auth_flows::needs_response(state, *browser)
                });
                let mut label = title.clone();
                if tab.is_pinned {
                    label.push_str(" · Pinned");
                }
                if needs_response {
                    label.push_str(" · Needs response");
                }
                let active = tab.is_active;
                let letter = title
                    .chars()
                    .next()
                    .map(|c| c.to_uppercase().to_string())
                    .unwrap_or_else(|| "•".into());
                let avatar = el()
                    .w(18.0)
                    .h(18.0)
                    .radius(4.0)
                    .center()
                    .fill(if active {
                        rune::Color::WHITE.alpha(0.2)
                    } else {
                        p.rail
                    })
                    .child(text(letter).color(if active {
                        rune::Color::WHITE
                    } else {
                        p.secondary
                    }));
                // The pin shares the avatar's slot and appears under the pointer, so it
                // costs the title nothing. The ellipsis is always there, and a secondary
                // press anywhere on the row opens the same menu.
                let pin_item = item.clone();
                let pin = rune_kit::IconButton::new(&icons::PIN)
                    .variant(rune_kit::IconButtonVariant::GhostMuted)
                    .control_size(rune_kit::ControlSize::Mini)
                    .label(if tab.is_pinned { "Unpin" } else { "Pin" })
                    .build(harbour::kit())
                    .key(format!("rust-tab-pin-{}", item.as_str()))
                    .absolute(1.0, 1.0)
                    .group_opacity(0.0, 1.0)
                    .on_press_tx(move |state: &mut State, _tx: &mut Tx| {
                        tab_menu::toggle_pin(state, pin_item.clone());
                    });
                // The avatar gives way to the pin under the pointer: one slot, so the
                // title keeps its width.
                let lead = el()
                    .w(18.0)
                    .h(18.0)
                    .child(avatar.absolute(0.0, 0.0).group_opacity(1.0, 0.0))
                    .child(pin);
                let more = tab_menu::row_menu(
                    state,
                    &item,
                    tab_menu::ellipsis(&item),
                    RAIL_WIDTH + context_width,
                    &mut layer,
                );
                let select_item = item.clone();
                let rename_item = item.clone();
                let close_item = item.clone();
                let close_status_item = item.clone();
                let drag_item = item.clone();
                let drop_item = item.clone();
                let menu_item = item.clone();
                let mut row = ui::SidebarRow::new(title)
                    .avatar(lead)
                    .selected(active)
                    .depth(depth)
                    .trailing(more)
                    .on_select(move |state: &mut State, tx: &mut Tx| {
                        select_tab(state, select_item.clone(), tx)
                    })
                    .on_double_click(move |state: &mut State, _tx: &mut Tx| {
                        tab_menu::begin_rename(state, rename_item.clone());
                    })
                    .on_close(move |state: &mut State, tx: &mut Tx| {
                        close_tab_item(state, close_item.clone(), tx)
                    });
                // Every row carries its close button, as a browser tab does, rather than
                // hiding it in a footer corner.
                let close = rune_kit::IconButton::new(&icons::CLOSE)
                    .variant(rune_kit::IconButtonVariant::GhostMuted)
                    .control_size(rune_kit::ControlSize::Mini)
                    .label("Close tab")
                    .build(harbour::kit())
                    .key(format!("rust-tab-close-{}", item.as_str()))
                    .on_press_tx(move |state: &mut State, tx: &mut Tx| {
                        close_tab_item(state, close_status_item.clone(), tx)
                    });
                row = row.status(rune_kit::shell::RowStatus::Other(close));
                if let Some(edit) = tab_menu::rename_edit(state, &item) {
                    row = row.renaming(
                        edit,
                        tab_menu::edit,
                        tab_menu::commit_rename,
                        |state: &mut State, _tx: &mut Tx| tab_menu::cancel_rename(state),
                    );
                }
                let highlight = state
                    .ui
                    .row_drop
                    .as_ref()
                    .is_some_and(|(drop_item, _)| drop_item == &item);
                let row = row
                    .build(harbour::kit())
                    .key(format!("rust-tab-{}", tab.id.as_str()))
                    .label(label)
                    .on_layout(move |state: &mut State, rect| {
                        state.ui.tab_row_rects.insert(drop_item.clone(), rect);
                    })
                    .on_secondary_press(move |state: &mut State, press, _tx: &mut Tx| {
                        tab_menu::open_menu(state, menu_item.clone(), Some((press.x, press.y)));
                    })
                    .on_drag(
                        move |state: &mut State, drag: &mut rune::Drag, tx: &mut Tx| {
                            let origin = state
                                .ui
                                .tab_row_rects
                                .get(&drag_item)
                                .copied()
                                .unwrap_or([0.0, 0.0, 0.0, 0.0]);
                            let point = (origin[0] + drag.x, origin[1] + drag.y);
                            match drag.phase {
                                rune::Phase::Down => {
                                    state.ui.drag_tab = Some(drag_item.clone());
                                    state.ui.drop_preview = None;
                                    state.ui.row_drop = None;
                                }
                                rune::Phase::Move => {
                                    state.ui.drop_preview = drop_target(state, point);
                                    state.ui.row_drop = if state.ui.drop_preview.is_some() {
                                        None
                                    } else {
                                        drop_target_tab(state, point)
                                    };
                                }
                                rune::Phase::Up => {
                                    let source = state.ui.drag_tab.take();
                                    let pane = state.ui.drop_preview.take();
                                    let target_row = state.ui.row_drop.take();
                                    if drag.cancelled() {
                                        return;
                                    }
                                    let Some(source) = source else {
                                        return;
                                    };
                                    if let Some((target, position)) = pane {
                                        if source == target {
                                            return;
                                        }
                                        match state.document.move_pane_beside(
                                            &state.ui.window,
                                            &state.ui.space,
                                            &source,
                                            &target,
                                            position,
                                        ) {
                                            Ok(()) => {
                                                state.sync_browsers();
                                                tx.wake_after(Duration::from_millis(1));
                                            }
                                            Err(error) => state.ui.notice = error.to_string(),
                                        }
                                        return;
                                    }
                                    let Some((target, after)) = target_row else {
                                        return;
                                    };
                                    if source == target {
                                        return;
                                    }
                                    match state.document.move_tab_to(
                                        &state.ui.window,
                                        &state.ui.space,
                                        &source,
                                        &target,
                                        after,
                                    ) {
                                        Ok(true) => tx.wake_after(Duration::from_millis(1)),
                                        Ok(false) => {}
                                        Err(error) => state.ui.notice = error.to_string(),
                                    }
                                }
                            }
                        },
                    );
                Some(if highlight {
                    row.fill(p.blue.alpha(0.22))
                } else if active {
                    row.fill(p.blue)
                } else {
                    row
                })
            }
        })
        .collect::<Vec<_>>();
    // One action under the tabs: everything a tab's own row carries (rename, pin,
    // close, move) and every pane action lives where the thing it acts on lives.
    let mut new_tab_row = ui::SidebarRow::new("New tab").icon(&icons::PLUS);
    if !state.ui.close_flow.window_closing() && !auth_flows::review_open(state) {
        new_tab_row = new_tab_row.on_select(new_tab);
    }
    let footer = col().w_full().items_start().gap(2.0).child(
        new_tab_row
            .build(harbour::kit())
            .key("rust-new-tab")
            .w_full(),
    );
    let pane_actions = if let Some(item) = &state.ui.pane_menu {
        let title = state
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .and_then(|tabs| tabs.into_iter().find(|tab| &tab.id == item))
            .map(|tab| display_tab_title(state, item, &tab.title))
            .unwrap_or_else(|| "Tab".into());
        Some(
            ui::SidebarSection::new(format!("Pane · {title}")).rows(vec![
                ui::SidebarRow::new("Split right")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        state.ui.pane_menu = None;
                        split_active_pane(state, tx);
                    })
                    .build(harbour::kit()),
                ui::SidebarRow::new("Split down")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        state.ui.pane_menu = None;
                        split_active_pane_along(state, tx, crab_state::PaneArrangement::Column);
                    })
                    .build(harbour::kit()),
                ui::SidebarRow::new("Rotate group")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        rotate_panes(state, tx);
                        state.ui.pane_menu = None;
                    })
                    .build(harbour::kit()),
                ui::SidebarRow::new("Move left")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        move_tab_sideways(state, tx, -1);
                        state.ui.pane_menu = None;
                    })
                    .build(harbour::kit()),
                ui::SidebarRow::new("Move right")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        move_tab_sideways(state, tx, 1);
                        state.ui.pane_menu = None;
                    })
                    .build(harbour::kit()),
                ui::SidebarRow::new("Equalize panes")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        equalize_panes(state, tx);
                        state.ui.pane_menu = None;
                    })
                    .build(harbour::kit()),
                ui::SidebarRow::new("Close pane")
                    .on_select(|state: &mut State, tx: &mut Tx| {
                        if let Some(item) = state.ui.pane_menu.take() {
                            close_tab_confirmed(state, &item, tx);
                        }
                    })
                    .build(harbour::kit()),
            ]),
        )
    } else {
        None
    };
    let tabs_sidebar = {
        let mut sidebar = ui::Sidebar::new()
            .label("Tabs")
            .inset(8.0)
            .header(profiles::bar(state))
            .section(spaces::space_section(state))
            .section(ui::SidebarSection::new("Tabs").rows(tab_rows));
        if let Some(section) = pane_actions {
            sidebar = sidebar.section(section);
        }
        sidebar
            .footer(footer)
            .build(harbour::kit())
            .key("rust-context")
            .w(TAB_COLUMN_WIDTH)
            .min_w(TAB_COLUMN_WIDTH)
            .h_full()
            .fill(rune::Color::WHITE.alpha(0.045))
    };
    let context = if switcher_open {
        profiles::sidebar(state)
    } else if settings::is_open(state) {
        settings::sidebar(state)
    } else if library::is_open(state) {
        library::sidebar(state)
    } else {
        tabs_sidebar
    }
    .w(context_width)
    .min_w(context_width);
    let address = rune_kit::TextInput::new(&state.ui.address)
        .label("Address")
        .large()
        .disabled(!available)
        .placeholder("Enter a URL")
        .on_edit(|s: &mut State| &mut s.ui.address)
        .on_change(omnibox::changed)
        .on_submit(navigate)
        .on_key(|state, event, tx| omnibox::key(state, event, tx) || key(state, event, tx))
        .build(harbour::kit())
        .key("rust-address")
        .w(0.0)
        .grow(1.0)
        .min_w(0.0);
    let toolbar = ui::Toolbar::new()
        .child(
            rune_kit::IconButton::new(&icons::CHEVRON_LEFT)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Regular)
                .label("Back")
                .disabled(!(state.ui.can_back && available))
                .on_press(|s: &mut State| {
                    reset_page_error(s);
                    if let Some(id) = s.active_browser() {
                        if let Some(tab) = item_for_browser(s, id) {
                            if let Some(result) = with_browser_core(s, |core| core.back(&tab)) {
                                if let Err(error) = result {
                                    s.ui.notice = error.message;
                                }
                            }
                        }
                    }
                })
                .build(harbour::kit())
                .key("rust-back"),
        )
        .child(
            rune_kit::IconButton::new(&icons::CHEVRON_RIGHT)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Regular)
                .label("Forward")
                .disabled(!(state.ui.can_forward && available))
                .on_press(|s: &mut State| {
                    reset_page_error(s);
                    if let Some(id) = s.active_browser() {
                        if let Some(tab) = item_for_browser(s, id) {
                            if let Some(result) = with_browser_core(s, |core| core.forward(&tab)) {
                                if let Err(error) = result {
                                    s.ui.notice = error.message;
                                }
                            }
                        }
                    }
                })
                .build(harbour::kit())
                .key("rust-forward"),
        )
        .child(
            rune_kit::IconButton::new(&icons::RELOAD)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Regular)
                .label("Reload")
                .disabled(!available)
                .on_press(|s: &mut State| {
                    reset_page_error(s);
                    if let Some(id) = s.active_browser() {
                        if let Some(tab) = item_for_browser(s, id) {
                            if let Some(result) = with_browser_core(s, |core| core.reload(&tab)) {
                                if let Err(error) = result {
                                    s.ui.notice = error.message;
                                }
                            }
                        }
                    }
                })
                .build(harbour::kit())
                .key("rust-reload"),
        )
        .child(address)
        .child({
            let page = state.document.current_url(&state.ui.window);
            let bookmarked = page.is_some_and(|url| state.bookmarks.contains(url));
            let bookmarkable = page.is_some_and(Bookmarks::is_bookmarkable);
            rune_kit::IconButton::new(&icons::STAR)
                .variant(rune_kit::IconButtonVariant::Ghost)
                .control_size(rune_kit::ControlSize::Regular)
                .label(if bookmarked {
                    "Remove bookmark"
                } else {
                    "Save bookmark"
                })
                .disabled(!(available && bookmarkable))
                .on_press_tx(|state: &mut State, _tx| toggle_bookmark(state))
                .build(harbour::kit())
                .key("rust-bookmark")
        })
        .child(
            ui::Button::new("Snip")
                .icon(&icons::CLAW)
                .variant(ui::ButtonVariant::Ghost)
                .size(ui::ButtonSize::Xs)
                .enabled(false)
                .width(70.0)
                .build()
                .key("rust-snip"),
        )
        .build()
        .key("rust-toolbar")
        .min_w(0.0);
    let status = if state.ui.close_flow.window_closing() {
        if state.ui.pending_dialogs.is_empty() {
            "Closing".to_owned()
        } else {
            "Close waiting for a page response".to_owned()
        }
    } else if auth_flows::review_open(state) {
        "Review sign-in".to_owned()
    } else if approvals::pending(state) {
        "Agent approval required".to_owned()
    } else if let AttachmentState::Failed(error) = &*state.attached.borrow() {
        format!("Browser unavailable · {error}")
    } else if !state.ui.notice.is_empty() {
        state.ui.notice.clone()
    } else if profiles::is_private_active(state) && state.active_id().is_none() {
        "Private session ended · Open a new tab to start again".to_owned()
    } else if !available {
        "Starting browser".to_owned()
    } else if state.ui.loading {
        "Loading".to_owned()
    } else {
        "Ready".to_owned()
    };
    let status_error = state.ui.page_error.is_some()
        || approvals::pending(state)
        || matches!(*state.attached.borrow(), AttachmentState::Failed(_))
        || status.starts_with("ERR_");
    let page = col()
        .key("rust-page")
        .w(0.0)
        .grow(1.0)
        .min_w(0.0)
        .h_full()
        .fill(p.page)
        .child(toolbar)
        .child(omnibox::view(state))
        .child(find_ui::view(state))
        .child(if status == "Ready" {
            el().h(0.0)
        } else {
            row()
                .key("rust-status")
                .h(26.0)
                .gap(6.0)
                .center_y()
                .child(if state.ui.loading && available {
                    rune_kit::Spinner::new()
                        .size(14.0)
                        .color(p.text)
                        .build(harbour::kit())
                } else {
                    el().w(0.0)
                })
                .child(text(status).role("status").color(if status_error {
                    p.error
                } else if state.ui.loading && available {
                    p.text
                } else {
                    p.secondary
                }))
        })
        .child(if approvals::pending(state) {
            approvals::view(state)
        } else {
            pane_area(state)
        });
    let draft = rune_kit::TextArea::new(&state.ui.draft)
        .label("Message draft")
        .width(None)
        .placeholder("Write a message…")
        .rows(4)
        .max_height(160.0)
        .disabled(auth_flows::review_open(state))
        .on_edit(|s: &mut State| &mut s.ui.draft)
        .build(harbour::kit())
        .key("rust-draft")
        .h(104.0);
    let connected = state.agent_clients > 0;
    let chat_label = if connected {
        "Connected"
    } else if state.agent.is_some() {
        "Ready"
    } else {
        "No agent"
    };
    let chat = col()
        .key("rust-chat")
        .w(296.0)
        .min_w(296.0)
        .h_full()
        .gap(0.0)
        .fill(rune::Color::WHITE.alpha(0.035))
        .child(
            row()
                .w_full()
                .h(42.0)
                .px(12.0)
                .gap(7.0)
                .center_y()
                .child(text("Codex").font(type_::TITLE).color(p.text))
                .child(el().w(6.0).h(6.0).radius(3.0).fill(if connected {
                    harbour::kit().c.success.fg
                } else {
                    p.line
                }))
                .child(
                    text(chat_label)
                        .role("status")
                        .label(agent::status(state))
                        .color(p.secondary)
                        .single_line()
                        .truncate()
                        .w(0.0)
                        .grow(1.0)
                        .min_w(0.0),
                )
                .child(
                    ui::Button::new(if state.agent.is_some() {
                        "Pause"
                    } else {
                        "Resume"
                    })
                    .variant(ui::ButtonVariant::Ghost)
                    .size(ui::ButtonSize::Xs)
                    .width(56.0)
                    .enabled(state.agent_support.is_some())
                    .build()
                    .key("rust-agent-toggle")
                    .label(if state.agent.is_some() {
                        "Pause the connected agent"
                    } else {
                        "Resume the agent endpoint"
                    })
                    .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                        if state.agent.is_some() {
                            agent::pause(state);
                        } else {
                            agent::resume(state);
                        }
                    }),
                )
                .child(if state.agent.is_some() {
                    ui::Button::new("End")
                        .variant(ui::ButtonVariant::Ghost)
                        .size(ui::ButtonSize::Xs)
                        .width(38.0)
                        .build()
                        .key("rust-agent-end")
                        .label("End the agent session and revoke its authority")
                        .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                            agent::end_session(state);
                        })
                } else {
                    el().w(0.0)
                }),
        )
        .child(el().h(1.0).w_full().fill(p.line))
        .child(
            col()
                .key("rust-thread")
                .w_full()
                .h(0.0)
                .grow(1.0)
                .min_h(0.0)
                .padding(12.0)
                .gap(10.0)
                .scroll(rune::ScrollSpec {
                    stick_bottom: false,
                })
                .child(if state.agent_activity.is_empty() {
                    ui::Empty::new(if connected {
                        "No activity yet"
                    } else {
                        "No agent connected"
                    })
                    .description(if connected {
                        "Tool calls from the connected agent appear here."
                    } else {
                        "Connect an agent to ask about this page."
                    })
                    .build()
                } else {
                    col().w_full().gap(6.0).children(
                        state.agent_activity.iter().take(20).enumerate().map(
                            |(index, activity)| {
                                let clock = activity.at.get(11..16).unwrap_or("--:--").to_owned();
                                let (tone, label) = match activity.outcome {
                                    "allowed" => (ui::StatusTone::Ok, "allowed"),
                                    "denied" => (ui::StatusTone::Warn, "denied"),
                                    _ => (ui::StatusTone::Danger, "failed"),
                                };
                                row()
                                    .key(format!("rust-activity-{index}"))
                                    .w_full()
                                    .h(24.0)
                                    .gap(8.0)
                                    .center_y()
                                    .child(text(clock).color(p.secondary).w(34.0))
                                    .child(ui::StatusBadge::new(label).tone(tone).build())
                                    .child(
                                        text(activity.tool.clone())
                                            .color(p.text)
                                            .w(0.0)
                                            .grow(1.0)
                                            .min_w(0.0)
                                            .single_line()
                                            .truncate(),
                                    )
                            },
                        ),
                    )
                }),
        )
        .child(el().h(1.0).w_full().fill(p.line))
        .child(
            col()
                .w_full()
                .padding(12.0)
                .gap(8.0)
                .child(draft)
                .child(
                    row()
                        .w_full()
                        .gap(8.0)
                        .center_y()
                        .child(el().w(0.0).grow(1.0))
                        .child(
                            rune_kit::IconButton::new(&icons::SEND)
                                .variant(rune_kit::IconButtonVariant::Submit)
                                .control_size(rune_kit::ControlSize::Large)
                                .label("Send")
                                .disabled(true)
                                .build(harbour::kit())
                                .key("rust-send"),
                        ),
                )
                .child(auth_flows::panel(state))
                .child(native_flows::panel(state))
                .child(
                    if native_flows::review_open(state) || auth_flows::review_open(state) {
                        el().h(0.0)
                    } else {
                        dialogs::panel(state)
                    },
                ),
        );
    let wall = el()
        .absolute(0.0, 0.0)
        .w_full()
        .h_full()
        .gradient(p.wall_top, p.wall_bottom);
    let base = col()
        .key("rust-harbour")
        .w_full()
        .h_full()
        .on_layout(|state: &mut State, rect| {
            let width = rect[2];
            if width.is_finite() && width > 0.0 {
                state.ui.window_width = width;
            }
        })
        .child(wall)
        .child(
            row()
                .w_full()
                .h(0.0)
                .grow(1.0)
                .gap(0.0)
                .child(rail)
                .child(if show_context { context } else { el().w(0.0) })
                .child(page)
                .child(chat),
        );
    rune_kit::root(base, layer)
}

fn redirect_log() {
    use std::os::fd::AsRawFd;
    unsafe extern "C" {
        fn dup2(old: i32, new: i32) -> i32;
    }
    if let Some(path) = std::env::var_os("CRAB_RUST_LOG") {
        if let Ok(file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
        {
            // The OS duplicates the descriptor; File may be dropped immediately.
            unsafe {
                dup2(file.as_raw_fd(), 1);
                dup2(file.as_raw_fd(), 2);
            }
        }
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    redirect_log();
    let config = match config::Command::parse_from(std::env::args_os())? {
        config::Command::Run(config) => config,
        config::Command::Help => {
            print!("{}", config::HELP);
            return Ok(());
        }
        config::Command::Version => {
            println!("{}", config::version_text());
            return Ok(());
        }
    };
    if config.fake_media {
        // CEF and the native permission disclosure share this explicit startup flag.
        // It is set before the agent listener or CEF can start worker threads.
        unsafe { std::env::set_var("CRAB_RUST_FAKE_MEDIA", "1") };
    }
    let startup = std::time::Instant::now();
    eprintln!("RUST_BROWSER_MAIN_START pid={}", std::process::id());
    let support = config.support_dir.clone();
    std::fs::create_dir_all(&support)?;
    let cache = support.join("cef-cache");
    std::fs::create_dir_all(&cache)?;
    // Refuse unsupported/corrupt or concurrently owned storage before starting CEF.
    let engine = Rc::new(RefCell::new(None));
    let attached = Rc::new(RefCell::new(AttachmentState::Pending));
    let mut startup_state = State::new(engine.clone(), attached.clone(), config.start_url.clone());
    // Profiles are the product topology, not a launch preview. Private and
    // agent identities stay explicit launch choices; `--profiles` is retained
    // for existing packaging scripts and is now a no-op.
    profiles::configure_product(
        &mut startup_state,
        config.private_profiles,
        config.agent_mode.is_some(),
    )?;
    let mut store = crab_state::WorkspaceFileStore::acquire(support.join("workspace-v7.json"))?;
    // A corrupt workspace file must not keep the app from launching: quarantine
    // it (preserved next to itself) and start fresh, telling the person.
    let restored = match store.load() {
        Ok(restored) => restored,
        Err(crab_state::StoreError::InvalidDocument(_)) => match store.quarantine_corrupt() {
            Ok(quarantined) => {
                let quarantined = quarantined.display().to_string();
                eprintln!("RUST_WORKSPACE_QUARANTINED file={quarantined}");
                startup_state.ui.notice = format!(
                    "Your workspace file was corrupt and has been preserved as {quarantined}. Starting with a fresh session."
                );
                None
            }
            Err(quarantine_error) => return Err(quarantine_error.to_string().into()),
        },
        Err(error) => return Err(error.to_string().into()),
    };
    persistence::attach(&mut startup_state, store, restored)?;
    let history_store = HistoryFileStore::acquire(support.join("history.json"))
        .map_err(|error| error.to_string())?;
    persistence::attach_history(&mut startup_state, history_store)?;
    let bookmarks_store = BookmarksFileStore::acquire(support.join("bookmarks.json"))
        .map_err(|error| error.to_string())?;
    persistence::attach_bookmarks(&mut startup_state, bookmarks_store)?;
    let downloads_store = DownloadsFileStore::acquire(support.join("downloads.json"))
        .map_err(|error| error.to_string())?;
    persistence::attach_downloads(&mut startup_state, downloads_store)?;
    startup_state.ui.components.open = config.components;
    startup_state.core_journey = config.core_journey;
    if let Some(agent_mode) = config.agent_mode {
        agent::configure(&mut startup_state, &support, agent_mode)?;
    }
    crab_cef::macos_application::install_cef_application()?;
    let runtime = CefRuntime::initialize(CefPaths {
        resources: config.framework.join("Resources"),
        framework: config.framework,
        helper: config.helper,
        cache,
        safe_storage: config.safe_storage,
    })?;
    eprintln!(
        "RUST_BROWSER_CEF_READY elapsed_ms={}",
        startup.elapsed().as_millis()
    );
    *engine.borrow_mut() = Some(runtime);
    // The workspace has loaded, so any profile directory it does not name is
    // unreachable data from a deleted or replaced profile. This is the reliable
    // point to reclaim it: the previous run's Chromium has closed its files.
    purge_unused_profile_caches(&startup_state);
    let mut spec = AppSpec::new("CrabScape", (1280.0, 860.0), initial_state, view);
    spec.min_size = Some((960.0, 640.0));
    spec.poll = Some(poll);
    spec.setup = Some(setup);
    spec.on_key = Some(key);
    let window_engine = engine.clone();
    let shell = Rc::new(RefCell::new(None));
    let init_shell = shell.clone();
    let app = App::new(spec)
        .init(move || {
            startup_state.ui.shell = init_shell;
            startup_state
        })
        .on_window(move |window| {
            *shell.borrow_mut() = Some(window.clone());
            match crab_cef::macos_application::install_cef_application() {
                Ok(contract) => {
                    eprintln!(
                        "RUST_BROWSER_RUNE_APPLICATION class={} cef_protocol={}",
                        contract.class_name, contract.conforms_to_cef_app_protocol
                    );
                    if !crab_cef::macos_application::install_profile_menu() {
                        eprintln!("RUST_PROFILE_MENU_UNAVAILABLE");
                    }
                }
                Err(error) => {
                    *attached.borrow_mut() = AttachmentState::Failed(error.to_string());
                    return;
                }
            }
            let result = window.with_raw_handle(|handle| {
                let raw_window_handle::RawWindowHandle::AppKit(handle) = handle.as_raw() else {
                    panic!("expected AppKit view");
                };
                let mut slot = window_engine.borrow_mut();
                let runtime = slot.as_mut().expect("runtime initialized before Rune");
                // attach_parent synchronously retains the Objective-C view before
                // Rune's raw-handle borrow ends; no borrowed pointer is stored.
                unsafe { runtime.attach_parent(handle.ns_view) }
            });
            match result {
                Ok(Ok(())) => *attached.borrow_mut() = AttachmentState::Ready,
                other => {
                    let error = format!("{other:?}");
                    eprintln!("RUST_BROWSER_ATTACH_FAILED {error}");
                    *attached.borrow_mut() = AttachmentState::Failed(error);
                }
            }
        })
        .chrome(Chrome {
            full_size_content: false,
            ..Chrome::DEFAULT
        })
        .on_close(native_close)
        .keep_running();
    if config.agent_ui {
        match control::start(&support, app.handle()) {
            Ok(path) => eprintln!("RUST_BROWSER_AGENT_UI socket={}", path.display()),
            Err(error) => eprintln!("RUST_BROWSER_AGENT_UI_FAILED {error}"),
        }
    }
    app.run();
    if let Some(runtime) = engine.borrow_mut().as_mut() {
        if !runtime.try_shutdown()? {
            return Err("Rune exited before CEF browsers closed".into());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_header_half_names_the_drop_side() {
        let rect = [100.0, 40.0, 400.0, 24.0];
        assert_eq!(
            drop_side(rect, (150.0, 52.0), false),
            crab_state::PaneDropPosition::Left
        );
        assert_eq!(
            drop_side(rect, (450.0, 52.0), false),
            crab_state::PaneDropPosition::Right
        );
        assert_eq!(
            drop_side(rect, (300.0, 41.0), true),
            crab_state::PaneDropPosition::Top
        );
        assert_eq!(
            drop_side(rect, (300.0, 60.0), true),
            crab_state::PaneDropPosition::Bottom
        );
    }

    #[test]
    fn the_context_sidebar_yields_before_the_page_does() {
        // 44 + 168 + 296 = 508 of chrome; 1,280 leaves 772 for the page.
        assert!(context_visible(1_280.0, TAB_COLUMN_WIDTH, false, false));
        // The budget is 508 + 600 = 1,108, so the sidebar goes just under it.
        assert!(context_visible(1_120.0, TAB_COLUMN_WIDTH, false, false));
        assert!(!context_visible(1_100.0, TAB_COLUMN_WIDTH, false, false));
        // The profile switcher is wider, so it needs more room.
        assert!(!context_visible(1_200.0, 300.0, false, false));
        assert!(context_visible(1_400.0, 300.0, false, false));
    }

    #[test]
    fn a_person_collapse_wins_but_a_sidebar_surface_reveals_it() {
        assert!(!context_visible(1_600.0, TAB_COLUMN_WIDTH, true, false));
        assert!(context_visible(1_600.0, TAB_COLUMN_WIDTH, true, true));
        assert!(context_visible(900.0, TAB_COLUMN_WIDTH, false, true));
    }

    #[test]
    fn resolving_an_expired_approval_drops_it_and_explains_why() {
        let mut state = initial_state();
        state.approvals.push(crab_agent::endpoint::ApprovalRequest {
            id: 7,
            tool: "click".into(),
            capability: "act:page".into(),
            origin: Some("https://bank.example".into()),
            title: None,
            reason: "Sensitive site.".into(),
            created_at: "2026-11-18T00:00:00Z".into(),
            expires_in_seconds: 120,
        });
        approvals::resolve(&mut state, crab_agent::endpoint::ApprovalDecision::Deny);
        assert!(state.approvals.is_empty());
        assert!(state.ui.notice.contains("expired"), "{}", state.ui.notice);
    }

    #[test]
    fn agent_pause_and_resume_republish_the_same_endpoint() {
        let mut state = initial_state();
        profiles::configure_product(&mut state, false, true).unwrap();
        let root = std::env::temp_dir().join(format!(
            "crab-agentux-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&root).unwrap();
        agent::configure(&mut state, &root, config::AgentMode::ReadOnly).unwrap();
        assert!(root.join("rust-agent-read.json").exists());
        agent::pause(&mut state);
        assert!(state.agent.is_none());
        assert!(!root.join("rust-agent-read.json").exists());
        agent::resume(&mut state);
        assert!(state.agent.is_some());
        assert!(root.join("rust-agent-read.json").exists());
        agent::end_session(&mut state);
        assert!(state.agent.is_none());
        assert!(state.agent_mode.is_none());
        assert!(!root.join("rust-agent-read.json").exists());
        agent::resume(&mut state);
        assert!(state.agent.is_none(), "End must not be undone by Resume");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn closed_tab_is_removed_from_its_actual_profile_space() {
        let mut state = initial_state();
        let mut tx = Tx::default();
        profiles::configure(&mut state).unwrap();
        let personal_space = state.ui.space.clone();
        let personal_tab = state.active_id().unwrap();
        profiles::add_profile(&mut state, "Work", &mut tx).unwrap();
        let work_space = state.ui.space.clone();
        let work_tab = state.active_id().unwrap();
        assert_ne!(work_space, personal_space);
        assert_ne!(work_tab, personal_tab);

        state.ui.browsers.insert(work_tab.clone(), BrowserId(9));
        commit_closed_tab(&mut state, &work_tab);
        assert!(
            state
                .document
                .tabs(&state.ui.window, &work_space)
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            state
                .document
                .tabs(&state.ui.window, &personal_space)
                .unwrap()
                .len(),
            1,
            "closing one profile's last tab must retain peers"
        );
        assert!(window_has_tabs(&state));
        assert!(!state.ui.browsers.contains_key(&work_tab));
    }

    #[test]
    fn window_quit_drains_tabs_from_every_profile_space() {
        let mut state = initial_state();
        let mut tx = Tx::default();
        profiles::configure(&mut state).unwrap();
        profiles::add_profile(&mut state, "Work", &mut tx).unwrap();
        state.ui.notice.clear();
        request_close_confirmed(&mut state, &mut tx);
        assert!(state.ui.close_flow.drained());
        assert!(!window_has_tabs(&state));
        assert!(
            state.ui.notice.is_empty(),
            "off-space close must not produce a space mismatch"
        );
        assert_eq!(state.document.workspace().profiles.len(), 2);
    }

    #[test]
    fn bookmark_toggle_saves_and_removes_for_the_active_profile() {
        let mut state = initial_state();
        state.initial_url = "https://example.test/".into();
        profiles::configure(&mut state).unwrap();
        state
            .ui
            .observed_titles
            .insert(state.active_id().unwrap(), "Example".into());
        toggle_bookmark(&mut state);
        assert_eq!(state.bookmarks.len(), 1);
        let saved = state.bookmarks.entries()[0].clone();
        assert_eq!(saved.url, "https://example.test/");
        assert_eq!(saved.title, "Example");
        let profile_id = state.document.workspace().profiles[0]["id"]["rawValue"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_eq!(saved.profile_id.unwrap().as_str(), profile_id);

        toggle_bookmark(&mut state);
        assert!(state.bookmarks.is_empty());
        assert_eq!(state.ui.notice, "Bookmark removed");
    }

    #[test]
    fn address_submission_preserves_supported_urls_and_refuses_executable_schemes() {
        assert_eq!(
            submitted_url(" https://example.com/path "),
            Ok("https://example.com/path".into())
        );
        assert_eq!(
            submitted_url("example.com"),
            Ok("https://example.com/".into())
        );
        assert!(submitted_url("javascript:alert(1)").is_err());
        assert!(submitted_url("data:text/html,hello").is_err());
        assert!(submitted_url(" ").is_err());
    }

    #[test]
    fn escape_clears_cancelled_validation_notice_but_keeps_other_notice() {
        let event = KeyEvent {
            key: Key::Escape,
            mods: Default::default(),
        };
        let mut tx = Tx::default();
        let mut state = initial_state();
        state.ui.address.replace_text("javascript:alert(1)");
        state.ui.address.focused = true;
        navigate(&mut state, &mut tx);
        assert_eq!(
            state.ui.notice,
            AddressValidationError::UnsupportedScheme.message()
        );
        assert!(key(&mut state, &event, &mut tx));
        assert!(state.ui.notice.is_empty());
        assert_eq!(state.ui.address.text, "about:blank");
        assert!(state.ui.address_validation_error.is_none());

        state.ui.address.focused = true;
        state.ui.address_validation_error = Some(AddressValidationError::UnsupportedScheme);
        state.ui.notice = "A separate native operation failed".into();
        assert!(key(&mut state, &event, &mut tx));
        assert_eq!(state.ui.notice, "A separate native operation failed");
        assert!(state.ui.address_validation_error.is_none());
    }

    #[test]
    fn selecting_a_tab_clears_only_the_abandoned_address_error() {
        let mut state = initial_state();
        let first = state.active_id().unwrap();
        let second = SidebarItemID::new("00000000-0000-4000-8000-000000000007");
        state
            .document
            .open_tab(
                &state.ui.window,
                &state.ui.space,
                PaneID::new("00000000-0000-4000-8000-000000000008"),
                second.clone(),
                None,
                Some("https://second.example/".into()),
                false,
            )
            .unwrap();
        let mut tx = Tx::default();
        state.ui.address.replace_text("javascript:alert(1)");
        state.ui.address.focused = true;
        navigate(&mut state, &mut tx);

        select_tab(&mut state, second, &mut tx);
        assert_eq!(state.ui.address.text, "https://second.example/");
        assert!(state.ui.notice.is_empty());
        assert!(state.ui.address_validation_error.is_none());

        state.ui.address_validation_error = Some(AddressValidationError::UnsupportedScheme);
        state.ui.notice = "A separate native operation failed".into();
        select_tab(&mut state, first, &mut tx);
        assert_eq!(state.ui.address.text, "about:blank");
        assert_eq!(state.ui.notice, "A separate native operation failed");
        assert!(state.ui.address_validation_error.is_none());
    }

    #[test]
    fn new_tab_is_untitled_blank_and_focuses_address() {
        let mut state = initial_state();
        let mut tx = Tx::default();
        new_tab(&mut state, &mut tx);

        let item_id = state.active_id().unwrap();
        let item = state
            .document
            .workspace()
            .window(&state.ui.window)
            .and_then(|window| window.space(&state.ui.space))
            .and_then(|space| space.item(&item_id))
            .unwrap();
        assert_eq!(item.url(), Some("about:blank"));
        assert!(item.custom_title.is_none());
        assert!(state.ui.address.focused);
        assert_eq!(state.ui.address.text, "about:blank");
    }

    #[test]
    fn tab_title_prefers_explicit_name_then_live_page_title() {
        let mut state = initial_state();
        let item = state.active_id().unwrap();
        state
            .ui
            .observed_titles
            .insert(item.clone(), "Live page title".into());
        assert_eq!(display_tab_title(&state, &item, "fallback"), "Tab 1");

        state
            .document
            .rename_tab(&state.ui.window, &state.ui.space, &item, None)
            .unwrap();
        assert_eq!(
            display_tab_title(&state, &item, "fallback"),
            "Live page title"
        );

        state
            .ui
            .observed_titles
            .insert(item.clone(), "about:blank".into());
        assert_eq!(display_tab_title(&state, &item, "about:blank"), "New Tab");
    }
}
