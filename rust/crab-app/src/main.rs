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
mod mcp_clients;
mod native_flows;
mod omnibox;
mod osr_a11y;
mod osr_actions;
mod osr_ime;
mod osr_input;
mod osr_surface;
mod page_surface;
mod persistence;
mod profiles;
mod settings;
mod spaces;
mod tab_menu;
mod ui;
use lifecycle::CloseFlow;

use crab_browser_core::BrowserCore;
use crab_cef::runtime::{
    BrowserId, CefPaths, CefRuntime, HostWindowId, PendingPageDialog, ProfileId, Rect,
};
use crab_state::{
    Bookmarks, BookmarksFileStore, Downloads, DownloadsFileStore, EngineProfileID, History,
    HistoryFileStore, PaneID, Settings, SidebarItemID, SpaceID, WindowID, WorkspaceDocument,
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
            Self::UnsupportedScheme => {
                "Only http, https, file and about:blank addresses open here."
            }
        }
    }
}

fn resolve_address_with_template(
    input: &str,
    search_template: &str,
) -> Option<crab_state::ResolvedAddress> {
    let mut resolved = crab_state::resolve_address(input)?;
    if resolved.kind == crab_state::AddressKind::Search {
        let query = input.trim();
        let mut encoded = String::with_capacity(query.len());
        for byte in query.bytes() {
            if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
                encoded.push(byte as char);
            } else {
                use std::fmt::Write;
                let _ = write!(encoded, "%{byte:02X}");
            }
        }
        resolved.url = search_template.replace("%s", &encoded);
    }
    Some(resolved)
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
/// that possible while [`AppState`] remains shared across Rune's window states.
struct WindowUI {
    host_window: HostWindowId,
    attached: Attachment,
    allow_close: bool,
    /// The document window and space this shell window is showing.
    window: WindowID,
    space: SpaceID,
    /// The native view each tab paints in, for this window only.
    browsers: BTreeMap<SidebarItemID, BrowserId>,
    /// The Rune surface each off-screen pane paints into. It has an entry only
    /// for a tab whose browser was created windowless.
    osr_surfaces: BTreeMap<SidebarItemID, osr_surface::OsrSurface>,
    /// The last viewport sent to each windowless browser, so an unchanged pane
    /// rectangle does not ask CEF to repaint for the size it already has.
    osr_viewports: BTreeMap<SidebarItemID, crab_cef::OsrViewport>,
    /// The pane whose windowless page owns keyboard focus, if any. Rune chrome
    /// taking focus clears it and releases CEF's page focus.
    osr_focus: Option<SidebarItemID>,
    /// The open IME composition for the focused windowless page and the caret
    /// rect CEF last reported for its candidate window.
    osr_ime: osr_ime::ImeState,
    /// The accessibility tree each windowless page grafts into its pane, and
    /// the actions the platform adapter sends back.
    osr_a11y: osr_a11y::OsrA11y,
    /// The last off-screen push error, so a later accepted frame can clear the
    /// notice it put in the toolbar.
    osr_notice: Option<String>,
    /// The waker Rune gave this window, so a surface created after `setup` can
    /// wake it when CEF paints.
    waker: Option<rune::Waker>,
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
    /// The notice text last seen, and when it appeared, so short-lived messages
    /// leave on their own instead of waiting for the next event.
    notice_seen: String,
    notice_since: f64,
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
    approvals: Vec<crab_agent::endpoint::ApprovalRequest>,
    pending_response_profiles: std::collections::BTreeSet<String>,
    native_flows: native_flows::NativeFlows,
    auth_flows: auth_flows::AuthFlows,
    library: library::LibraryState,
    settings: settings::SettingsState,
    components: components::ComponentsState,
    profile_switcher: profiles::Switcher,
}

impl WindowUI {
    fn new(
        window: WindowID,
        space: SpaceID,
        url: &str,
        host_window: HostWindowId,
        attached: Attachment,
    ) -> Self {
        let mut address = TextEdit::default();
        address.replace_text(url.to_owned());
        Self {
            host_window,
            attached,
            allow_close: false,
            window,
            space,
            browsers: BTreeMap::new(),
            osr_surfaces: BTreeMap::new(),
            osr_viewports: BTreeMap::new(),
            osr_focus: None,
            osr_ime: osr_ime::ImeState::default(),
            osr_a11y: osr_a11y::OsrA11y::new(),
            osr_notice: None,
            waker: None,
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
            notice_seen: String::new(),
            notice_since: 0.0,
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
            approvals: Vec::new(),
            pending_response_profiles: Default::default(),
            native_flows: native_flows::NativeFlows::default(),
            auth_flows: auth_flows::AuthFlows::default(),
            library: library::LibraryState::default(),
            settings: settings::SettingsState::default(),
            components: components::ComponentsState::default(),
            profile_switcher: profiles::Switcher::default(),
        }
    }
}

/// State shared by every Rune window.
struct AppState {
    document: WorkspaceDocument,
    persistence: Option<persistence::Persistence>,
    settings: Settings,
    agent: Option<crab_agent::endpoint::ReadEndpoint>,
    agent_clients: usize,
    agent_activity: Vec<crab_agent::endpoint::AgentActivity>,
    agent_support: Option<PathBuf>,
    agent_mode: Option<config::AgentMode>,
    journey: agent::JourneyState,
    profile_ui: profiles::ProfileUi,
    /// The person's visit log, with per-profile attribution. A tab records one
    /// entry per settled address, so repeated polls do not flood it.
    history: History,
    bookmarks: Bookmarks,
    downloads: Downloads,
    next_id: u64,
    next_host_window_id: u64,
    open_windows: usize,
    restored_windows_opened: bool,
    initial_url: String,
    shutdown: bool,
}

/// One Rune window's view of the shared app and its native resources.
struct State {
    app: Rc<RefCell<AppState>>,
    engine: Engine,
    ui: WindowUI,
}

impl State {
    fn new(engine: Engine, attached: Attachment, url: String) -> Self {
        let window = WindowID::new("00000000-0000-4000-8000-000000000001");
        let space = SpaceID::new("00000000-0000-4000-8000-000000000002");
        let document = WorkspaceDocument::bootstrap_single_tab(
            EngineProfileID::new("00000000-0000-4000-8000-000000000003"),
            "CrabScape",
            "rust-browser-disposable",
            window.clone(),
            space.clone(),
            PaneID::new("00000000-0000-4000-8000-000000000004"),
            SidebarItemID::new("00000000-0000-4000-8000-000000000005"),
            "Tab 1",
            Some(url.clone()),
        );
        let app = AppState {
            document,
            persistence: None,
            settings: Settings::default(),
            agent: None,
            agent_clients: 0,
            agent_activity: Vec::new(),
            agent_support: None,
            agent_mode: None,
            journey: agent::JourneyState::default(),
            profile_ui: profiles::ProfileUi::default(),
            history: History::default(),
            bookmarks: Bookmarks::default(),
            downloads: Downloads::default(),
            next_id: 6,
            next_host_window_id: 1,
            open_windows: 1,
            restored_windows_opened: false,
            initial_url: url.clone(),
            shutdown: false,
        };
        Self {
            app: Rc::new(RefCell::new(app)),
            engine,
            ui: WindowUI::new(window, space, &url, HostWindowId::PRIMARY, attached),
        }
    }

    fn active_id(&self) -> Option<SidebarItemID> {
        self.app
            .borrow()
            .document
            .active_item(&self.ui.window)
            .map(|item| item.id.clone())
    }

    fn sibling_window(
        &self,
        window: WindowID,
        space: SpaceID,
        url: String,
        host_window: HostWindowId,
        attached: Attachment,
    ) -> Self {
        Self {
            app: self.app.clone(),
            engine: self.engine.clone(),
            ui: WindowUI::new(window, space, &url, host_window, attached),
        }
    }

    fn active_browser(&self) -> Option<BrowserId> {
        self.active_id()
            .and_then(|id| self.ui.browsers.get(&id).copied())
    }

    fn sync_browsers(&mut self) -> bool {
        if !matches!(*self.ui.attached.borrow(), AttachmentState::Ready)
            || self.ui.close_flow.window_closing()
        {
            return false;
        }
        let tabs = self
            .app
            .borrow()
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
        // Off-screen panes paint through Rune surfaces: they have no native view
        // to show, hide or size, so the windowed calls below skip them.
        let osr = osr_surface::requested();
        let mut changed = false;
        // A pane that left the visible layout cannot keep CEF's page focus.
        if let Some(item) = self.ui.osr_focus.clone() {
            if !visible.contains(&item) {
                self.ui.osr_focus = None;
                if let Some(browser) = self.ui.browsers.get(&item).copied() {
                    let _ = runtime.osr_focus(browser, false);
                    osr_ime::release(runtime, &mut self.ui.osr_ime, browser);
                }
                changed = true;
            }
        }
        // Retain native resources for other spaces and other panes, but never
        // leave them visible: only the shown panes paint a page.
        for (item, browser) in self.ui.browsers.iter() {
            if visible.contains(item) || self.ui.osr_surfaces.contains_key(item) {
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
                let default_zoom = self.app.borrow().settings.default_zoom;
                let url = tab.url.as_deref().unwrap_or("about:blank");
                // The pane's first layout pass has not run when the first browser
                // is created, so an unlaid pane starts at the shell's viewport —
                // the rectangle the windowed path also sizes a new browser to.
                let (width, height) = self
                    .ui
                    .pane_rects
                    .get(&tab.id)
                    .map(|rect| (rect.width, rect.height))
                    .unwrap_or((self.ui.viewport.width, self.ui.viewport.height));
                let osr_viewport = if osr {
                    match osr_surface::viewport_for(width, height, window_device_scale(self)) {
                        Ok(viewport) => Some(viewport),
                        Err(error) => {
                            let message = format!("Off-screen viewport is invalid: {error}");
                            changed |= self.ui.notice != message;
                            self.ui.notice = message;
                            continue;
                        }
                    }
                } else {
                    None
                };
                let created = match osr_viewport {
                    Some(viewport) => runtime.create_windowless_browser(&profile, viewport, url),
                    None => runtime.create_browser_in_window(
                        self.ui.host_window,
                        &profile,
                        self.ui.viewport,
                        url,
                    ),
                };
                match created {
                    Ok(id) => {
                        eprintln!(
                            "RUST_BROWSER_CREATED item={} browser={id:?} profile={}",
                            tab.id.as_str(),
                            profile.id.as_str()
                        );
                        if let Some(viewport) = osr_viewport {
                            eprintln!(
                                "RUST_BROWSER_OSR_CREATED item={} browser={id:?} viewport={}x{}@{}",
                                tab.id.as_str(),
                                viewport.width,
                                viewport.height,
                                viewport.device_scale
                            );
                        }
                        if let Err(error) = runtime.set_zoom_factor(id, default_zoom) {
                            self.ui.notice = error.to_string();
                        }
                        self.ui.browsers.insert(tab.id.clone(), id);
                        if osr_viewport.is_some() {
                            let surface = osr_surface::OsrSurface::new();
                            if let Some(waker) = &self.ui.waker {
                                surface.set_waker(waker.clone());
                            }
                            self.ui.osr_surfaces.insert(tab.id.clone(), surface);
                        } else if tab.is_active && chrome_owns_focus(self) {
                            let _ = runtime.focus(id, false);
                        }
                        if self.ui.notice.is_empty() || self.ui.notice == "Opening profile…" {
                            self.ui.notice.clear();
                        }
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
            if self.ui.osr_surfaces.contains_key(&tab.id) {
                continue;
            }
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

/// Device pixels per Rune point for this window.
///
/// CEF's paint buffer is device pixels while the viewport and every pane
/// rectangle are points, so a windowless view needs the window's scale or it
/// paints a half-size page on a Retina display. A window that cannot report a
/// placement yet (or a Wayland host that hides it) assumes unretinaed points.
fn window_device_scale(state: &State) -> f64 {
    let scale = state
        .ui
        .shell
        .borrow()
        .as_ref()
        .and_then(|window| window.placement())
        .map(|placement| placement.scale as f64);
    osr_device_scale(scale)
}

/// Clamp a window scale to what `OsrViewport` accepts. A missing or non-finite
/// scale is a best-effort 1.0; a later scale change reaches CEF through
/// `resize_osr`, which re-reads the screen info when the scale differs.
fn osr_device_scale(scale: Option<f64>) -> f64 {
    match scale {
        Some(value) if value.is_finite() => value.clamp(0.1, 4.0),
        Some(_) => 1.0,
        None => {
            eprintln!("crab-app: window scale unavailable; OSR assumes 1.0");
            1.0
        }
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
    let profile_id = {
        let app = state.app.borrow();
        let workspace = app.document.workspace();
        let Some((_, space_id)) = workspace.item_location(&item) else {
            return;
        };
        let Some(space) = workspace
            .window(&state.ui.window)
            .and_then(|window| window.space(space_id))
        else {
            return;
        };
        space.profile_id.clone()
    };
    let Some(profile) = state
        .app
        .borrow()
        .document
        .profiles()
        .ok()
        .and_then(|profiles| {
            profiles
                .into_iter()
                .find(|profile| profile.id == profile_id)
        })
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
        .app
        .borrow_mut()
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
        .app
        .borrow()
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
    let already_bookmarked = state.app.borrow().bookmarks.contains(&url);
    if already_bookmarked {
        state.app.borrow_mut().bookmarks.remove_url(&url);
        state.ui.notice = "Bookmark removed".into();
        return;
    }
    let profile_id = {
        let app = state.app.borrow();
        let workspace = app.document.workspace();
        workspace
            .item_location(&item)
            .and_then(|(_, space)| workspace.window(&state.ui.window)?.space(space))
            .map(|space| space.profile_id.clone())
    };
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
        .app
        .borrow_mut()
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
        .app
        .borrow()
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.space(&state.ui.space))
        .and_then(|space| space.item(item))
        .and_then(|item| item.custom_title.as_deref())
        .filter(|title| !title.trim().is_empty())
        .map(str::to_owned);
    let observed = state
        .ui
        .observed_titles
        .get(item)
        .map(String::as_str)
        .filter(|title| !title.trim().is_empty());
    resolve_tab_title(custom.as_deref(), observed, fallback)
}

fn clear_address_validation_error(state: &mut State) {
    if let Some(error) = state.ui.address_validation_error.take() {
        if state.ui.notice == error.message() {
            state.ui.notice.clear();
        }
    }
}

fn window_has_tabs(state: &State) -> bool {
    window_tab_count(state) > 0
}

fn window_tab_count(state: &State) -> usize {
    let app = state.app.borrow();
    app.document
        .workspace()
        .window(&state.ui.window)
        .map(|window| {
            window
                .spaces
                .iter()
                .map(|space| {
                    app.document
                        .tabs(&state.ui.window, &space.id)
                        .map_or(0, |tabs| tabs.len())
                })
                .sum()
        })
        .unwrap_or_default()
}

fn request_close(state: &mut State, tx: &mut Tx) {
    let is_last_window = state.app.borrow().open_windows <= 1;
    if is_last_window {
        state.app.borrow_mut().shutdown = true;
    }
    tab_menu::settle(state, tx);
    omnibox::dismiss(state, tx);
    auth_flows::cancel_review(state, tx);
    if native_flows::guard_close(state, native_flows::CloseIntent::Window, tx) {
        return;
    }
    request_close_confirmed(state, tx);
}

fn request_app_quit(state: &mut State, tx: &mut Tx) {
    state.app.borrow_mut().shutdown = true;
    request_close(state, tx);
}

fn note_window_close(app: &mut AppState, outcome: crab_state::CloseWindowOutcome) -> bool {
    if outcome == crab_state::CloseWindowOutcome::LastWindow {
        app.shutdown = true;
    }
    app.shutdown
}

fn request_close_confirmed(state: &mut State, tx: &mut Tx) {
    if !state.ui.close_flow.window_closing() {
        if !persistence::flush(state) {
            tx.wake_after(Duration::from_millis(1));
            return;
        }
        let active = state.active_id();
        let mut items = {
            let app = state.app.borrow();
            app.document
                .workspace()
                .window(&state.ui.window)
                .map(|window| {
                    window
                        .spaces
                        .iter()
                        .flat_map(|space| {
                            app.document
                                .tabs(&state.ui.window, &space.id)
                                .unwrap_or_default()
                        })
                        .collect::<Vec<_>>()
                })
                .unwrap_or_default()
        };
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
    if state.ui.allow_close {
        state.ui.allow_close = false;
        return;
    }
    let is_last_window = state.app.borrow().open_windows <= 1;
    if is_last_window {
        state.app.borrow_mut().shutdown = true;
    }
    request_close(state, tx);
    // Rune hides ordinary windows before on_close. Keep this retained host
    // visible while native pages await deliberate Review/Stay/Leave.
    if let Some(window) = state.ui.shell.borrow().as_ref() {
        window.show();
    }
}

fn detach_window_parent(state: &mut State) -> bool {
    if !matches!(*state.ui.attached.borrow(), AttachmentState::Ready) {
        return true;
    }
    let result = state
        .engine
        .borrow_mut()
        .as_mut()
        .map(|runtime| runtime.detach_parent_for(state.ui.host_window))
        .ok_or_else(|| "CEF runtime is not available".to_owned())
        .and_then(|result| result.map_err(|error| error.to_string()));
    if let Err(error) = result {
        eprintln!(
            "RUST_BROWSER_DETACH_FAILED host={} error={error}",
            state.ui.host_window.0
        );
        state.ui.notice = error;
        return false;
    }
    *state.ui.attached.borrow_mut() = AttachmentState::Pending;
    true
}

fn attach_window_parent(state: &mut State) -> bool {
    if matches!(*state.ui.attached.borrow(), AttachmentState::Ready) {
        return true;
    }
    let Some(window) = state.ui.shell.borrow().as_ref().cloned() else {
        return false;
    };
    let result = window
        .with_raw_handle(|handle| {
            let raw_window_handle::RawWindowHandle::AppKit(handle) = handle.as_raw() else {
                return Err("expected an AppKit Rune window".to_owned());
            };
            let mut slot = state.engine.borrow_mut();
            let Some(runtime) = slot.as_mut() else {
                return Err("CEF runtime is not available".to_owned());
            };
            // The retained Rune host remains alive while keep_running hides it.
            unsafe { runtime.attach_parent_for(state.ui.host_window, handle.ns_view) }
                .map_err(|error| error.to_string())
        })
        .map_err(|error| error.to_string())
        .and_then(|result| result);
    match result {
        Ok(()) => {
            *state.ui.attached.borrow_mut() = AttachmentState::Ready;
            true
        }
        Err(error) => {
            state.ui.notice = error;
            false
        }
    }
}

/// Close the primary window's connection-owned agent browsers.
///
/// Agent tabs are always windowless and have no AppKit parent. The drain reads
/// CEF's browser state and asks each one to close, so teardown makes no
/// native-view assumption and only the primary window owns agent tabs.
fn drain_primary_agent_browsers(state: &mut State) -> bool {
    if state.ui.host_window != HostWindowId::PRIMARY {
        return true;
    }
    let tracked = state.app.borrow().journey.background_browsers.clone();
    if tracked.is_empty() {
        return true;
    }
    let (closed, close_requested) = {
        let mut slot = state.engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        let mut closed = Vec::new();
        let mut close_requested = Vec::new();
        for (browser, already_requested) in tracked {
            match runtime.browser_state(browser) {
                Ok(snapshot) if snapshot.closed => closed.push(browser),
                Err(_) => closed.push(browser),
                Ok(_) => {
                    if !already_requested && runtime.close(browser).is_ok() {
                        close_requested.push(browser);
                    }
                }
            }
        }
        (closed, close_requested)
    };
    {
        let mut app = state.app.borrow_mut();
        for browser in &closed {
            app.journey.background_browsers.remove(browser);
        }
        for browser in close_requested {
            app.journey.background_browsers.insert(browser, true);
        }
    }
    let completed_items = state
        .ui
        .browsers
        .iter()
        .filter_map(|(item, browser)| closed.contains(browser).then(|| item.clone()))
        .collect::<Vec<_>>();
    for item in completed_items {
        commit_closed_tab(state, &item);
    }
    state.app.borrow().journey.background_browsers.is_empty()
}

fn commit_closed_tab(state: &mut State, item: &SidebarItemID) {
    let active_closed = state.active_id().as_ref() == Some(item);
    if let Some(browser) = state.ui.browsers.remove(item) {
        state
            .app
            .borrow_mut()
            .journey
            .background_browsers
            .remove(&browser);
    }
    state.ui.osr_surfaces.remove(item);
    state.ui.osr_viewports.remove(item);
    if state.ui.osr_focus.as_ref() == Some(item) {
        state.ui.osr_focus = None;
        state.ui.osr_ime.clear();
    }
    state.ui.observed_titles.remove(item);
    state.ui.recorded_visits.remove(item);
    state.ui.close_flow.closed(item);
    let location = {
        let app = state.app.borrow();
        app.document
            .workspace()
            .item_location(item)
            .map(|(window, space)| (window.clone(), space.clone()))
    };
    if let Some((window, space)) = location {
        let closed = state.app.borrow_mut().document.close_tab(
            &window,
            &space,
            item,
            true,
            seconds_since_2001(),
        );
        if let Err(error) = closed {
            state.ui.notice = error.to_string();
        }
    }
    if !state.ui.close_flow.window_closing() {
        persistence::flush(state);
    }
    // The close queue can move to a peer while navigation is disabled. Keep
    // its address truthful without replacing an in-progress address draft.
    let current = state
        .app
        .borrow_mut()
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
    let selected =
        state
            .app
            .borrow_mut()
            .document
            .select_item(&state.ui.window, &state.ui.space, &item);
    match selected {
        Ok(_) => {
            clear_address_validation_error(state);
            let current_url = state
                .app
                .borrow()
                .document
                .current_url(&state.ui.window)
                .unwrap_or("about:blank")
                .to_owned();
            state.ui.address.replace_text(current_url);
            state.ui.address.focused = false;
            state.ui.draft.focused = false;
            state.ui.chrome_focused = false;
            let osr_browser = if state.ui.osr_surfaces.contains_key(&item) {
                state.ui.browsers.get(&item).copied()
            } else {
                None
            };
            if let Some(browser) = osr_browser {
                // A windowless page takes Rune focus through its pane element;
                // blurring would send keys to the window handler instead.
                page_surface::focus_page(state, &item, browser, tx);
            } else {
                tx.blur();
                state.sync_browsers();
                if let (Some(id), Some(runtime)) =
                    (state.active_browser(), state.engine.borrow_mut().as_mut())
                {
                    let _ = runtime.focus(id, true);
                }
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
    if state.app.borrow_mut().next_id > 999_999_999_997 {
        state.ui.notice = "Workspace ID sequence is exhausted".into();
        return;
    }
    let item = SidebarItemID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let pane = PaneID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let opened = state.app.borrow_mut().document.open_tab(
        &state.ui.window,
        &state.ui.space,
        pane,
        item.clone(),
        None,
        Some("about:blank".into()),
        true,
    );
    match opened {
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
        .app
        .borrow_mut()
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
    if state.app.borrow_mut().next_id > 999_999_999_997 {
        state.ui.notice = "Workspace ID sequence is exhausted".into();
        return;
    }
    let item = SidebarItemID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let pane = PaneID::new(format!(
        "00000000-0000-4000-8000-{:012}",
        state.app.borrow_mut().next_id
    ));
    state.app.borrow_mut().next_id += 1;
    let split = state.app.borrow_mut().document.split_pane(
        &state.ui.window,
        &state.ui.space,
        &source,
        pane,
        item.clone(),
        None,
        Some("about:blank".into()),
        axis,
        false,
    );
    match split {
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
        .app
        .borrow_mut()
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
            .app
            .borrow_mut()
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
    let moved = state.app.borrow_mut().document.move_pane_by(
        &state.ui.window,
        &state.ui.space,
        &item,
        delta,
    );
    match moved {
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
    let equalized = state
        .app
        .borrow_mut()
        .document
        .equalize_panes(&state.ui.window, &state.ui.space);
    match equalized {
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
        .app
        .borrow_mut()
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
    let toggled = state.app.borrow_mut().document.toggle_pane_orientation(
        &state.ui.window,
        &state.ui.space,
        &pane,
    );
    match toggled {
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

fn close_active_tab_shortcut(state: &mut State, tx: &mut Tx) {
    if window_tab_count(state) <= 1 {
        request_close(state, tx);
    } else {
        close_tab(state, tx);
    }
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

fn restore_last_closed_tab(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) || state.ui.close_flow.window_closing() {
        return;
    }
    let destination = {
        let app = state.app.borrow();
        let archive = match app.document.to_value() {
            Ok(value) => value,
            Err(error) => {
                state.ui.notice = error.to_string();
                return;
            }
        };
        let Some(entry) = archive
            .get("document")
            .and_then(|document| document.get("archive"))
            .and_then(serde_json::Value::as_array)
            .and_then(|archive| archive.last())
        else {
            state.ui.notice = "No recently closed tabs.".into();
            return;
        };
        let Some(profile_id) = entry
            .get("profileID")
            .and_then(|profile| profile.get("rawValue"))
            .and_then(serde_json::Value::as_str)
        else {
            state.ui.notice = "The closed tab's profile attribution is invalid.".into();
            return;
        };
        let workspace = app.document.workspace();
        let origin = entry
            .get("windowID")
            .and_then(|id| id.get("rawValue"))
            .and_then(serde_json::Value::as_str)
            .zip(
                entry
                    .get("spaceID")
                    .and_then(|id| id.get("rawValue"))
                    .and_then(serde_json::Value::as_str),
            )
            .and_then(|(window_id, space_id)| {
                let window = workspace
                    .windows
                    .iter()
                    .find(|window| window.id.as_str() == window_id)?;
                let space = window
                    .spaces
                    .iter()
                    .find(|space| space.id.as_str() == space_id)?;
                (space.profile_id.as_str() == profile_id)
                    .then(|| (window.id.clone(), space.id.clone()))
            });
        let matches = workspace
            .windows
            .iter()
            .flat_map(|window| {
                window.spaces.iter().filter_map(move |space| {
                    (space.profile_id.as_str() == profile_id)
                        .then(|| (window.id.clone(), space.id.clone()))
                })
            })
            .collect::<Vec<_>>();
        let target = origin.or_else(|| {
            matches
                .iter()
                .find(|(window, space)| window == &state.ui.window && space == &state.ui.space)
                .or_else(|| {
                    matches
                        .iter()
                        .find(|(window, _)| window == &state.ui.window)
                })
                .or_else(|| matches.first())
                .cloned()
        });
        target.map(|(window, space)| {
            let pane = entry
                .get("paneID")
                .and_then(|id| id.get("rawValue"))
                .and_then(serde_json::Value::as_str)
                .map(PaneID::new);
            (window, space, pane)
        })
    };
    let Some((window, space, archived_pane)) = destination else {
        state.ui.notice = "The closed tab's profile is no longer available.".into();
        return;
    };
    let restored = {
        let mut app = state.app.borrow_mut();
        let pane_id = match archived_pane.clone() {
            Some(pane_id) => pane_id,
            None => match fresh_document_id(&mut app) {
                Ok(id) => PaneID::new(id),
                Err(error) => {
                    state.ui.notice = error;
                    return;
                }
            },
        };
        let restored = app
            .document
            .restore_last_closed_tab(&window, &space, pane_id);
        let restored = match restored {
            Err(crab_state::StateError::DuplicateID) if archived_pane.is_some() => {
                let pane_id = match fresh_document_id(&mut app) {
                    Ok(id) => PaneID::new(id),
                    Err(error) => {
                        state.ui.notice = error;
                        return;
                    }
                };
                app.document
                    .restore_last_closed_tab(&window, &space, pane_id)
            }
            result => result,
        };
        restored.and_then(|item| {
            app.document.select_space(&window, &space)?;
            Ok(item)
        })
    };
    match restored {
        Ok(item) => {
            if window == state.ui.window {
                state.ui.space = space;
                select_tab(state, item, tx);
            } else {
                state.ui.notice = "Tab restored in its profile's window.".into();
            }
            persistence::flush(state);
            tx.wake_after(Duration::from_millis(1));
        }
        Err(crab_state::StateError::EmptyArchive) => {
            state.ui.notice = "No recently closed tabs.".into();
        }
        Err(error) => state.ui.notice = error.to_string(),
    }
}

fn submitted_url(input: &str, search_template: &str) -> Result<String, AddressValidationError> {
    let input = input.trim();
    if input.is_empty() {
        return Err(AddressValidationError::Empty);
    }
    let resolved = resolve_address_with_template(input, search_template)
        .ok_or(AddressValidationError::Invalid)?;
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
    let search_template = state.app.borrow().settings.search_template.clone();
    let url = match submitted_url(&state.ui.address.text, &search_template) {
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
                    let osr_item = tab.as_deref().and_then(|tab_id| {
                        state
                            .ui
                            .osr_surfaces
                            .keys()
                            .find(|item| item.as_str() == tab_id)
                            .cloned()
                    });
                    if let Some(item) = osr_item {
                        // The page takes keyboard focus through its Rune pane.
                        page_surface::focus_page(state, &item, id, tx);
                    } else {
                        tx.blur();
                        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
                            let _ = runtime.focus(id, true);
                        }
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
            request_app_quit(state, tx);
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
            request_app_quit(state, tx);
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
    if settings::key(state, event, tx) {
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
        request_app_quit(state, tx);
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
    if event.is_command('t') && event.mods.shift {
        restore_last_closed_tab(state, tx);
        return true;
    }
    if event.is_command('t') && !event.mods.shift {
        new_tab(state, tx);
        return true;
    }
    if event.is_command('n') {
        open_new_window(state);
        return true;
    }
    if event.is_command('w') && event.mods.shift {
        request_close(state, tx);
        return true;
    }
    if event.is_command('w') && !event.mods.shift {
        close_active_tab_shortcut(state, tx);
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
                .app
                .borrow_mut()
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

fn handle_application_command(
    state: &mut State,
    command: crab_cef::macos_application::ApplicationCommand,
    tx: &mut Tx,
) {
    use crab_cef::macos_application::ApplicationCommand;
    match command {
        ApplicationCommand::FocusLocation => focus_location(state, tx),
        ApplicationCommand::FocusFind => {
            if !native_flows::review_open(state) && !auth_flows::review_open(state) {
                find_ui::open(state, tx);
            }
        }
        ApplicationCommand::NewTab => new_tab(state, tx),
        ApplicationCommand::CloseTab => close_active_tab_shortcut(state, tx),
        ApplicationCommand::RestoreLastClosedTab => restore_last_closed_tab(state, tx),
        ApplicationCommand::CloseWindow => request_close(state, tx),
        ApplicationCommand::NewWindow => open_new_window(state),
        ApplicationCommand::ToggleBookmark => toggle_bookmark(state),
        ApplicationCommand::OpenLibrary => library::open(state, tx),
        ApplicationCommand::Quit => request_app_quit(state, tx),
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
}

fn poll_application_commands(state: &mut State, tx: &mut Tx) -> bool {
    use crab_cef::macos_application::ApplicationCommand;
    let mut changed = false;
    while let Some(command) =
        crab_cef::macos_application::take_application_command_for_window(state.ui.host_window)
    {
        if state.ui.close_flow.window_closing() {
            continue;
        }
        if auth_flows::review_open(state)
            && !matches!(
                command,
                ApplicationCommand::Quit | ApplicationCommand::CloseWindow
            )
        {
            continue;
        }
        handle_application_command(state, command, tx);
        changed = true;
    }
    changed
}

fn sync_selected_space(state: &mut State) -> bool {
    let selected = state
        .app
        .borrow()
        .document
        .workspace()
        .window(&state.ui.window)
        .and_then(|window| window.active_space_id_for_selection())
        .cloned();
    let Some(selected) = selected.filter(|selected| selected != &state.ui.space) else {
        return false;
    };
    state.ui.space = selected;
    if !state.ui.address.focused {
        let current = state
            .app
            .borrow()
            .document
            .current_url(&state.ui.window)
            .unwrap_or("about:blank")
            .to_owned();
        clear_address_validation_error(state);
        state.ui.address.replace_text(current);
    }
    true
}

/// Whether the status line has nothing the person needs to read.
fn quiet_status(status: &str) -> bool {
    matches!(status, "Ready" | "Loading")
}

/// How long a toolbar notice stays before it leaves on its own.
const NOTICE_TTL: f64 = 5.0;

/// Dismiss a notice after [`NOTICE_TTL`]. A new notice schedules the wake that
/// brings `poll` back; the notice clears when it ages out.
fn expire_notice(state: &mut State, now: f64, tx: &mut Tx) -> bool {
    if state.ui.notice != state.ui.notice_seen {
        state.ui.notice_seen = state.ui.notice.clone();
        state.ui.notice_since = now;
        if !state.ui.notice.is_empty() {
            tx.wake_after(Duration::from_secs_f64(NOTICE_TTL));
        }
        return false;
    }
    if state.ui.notice.is_empty() || now - state.ui.notice_since < NOTICE_TTL {
        return false;
    }
    state.ui.notice.clear();
    true
}

fn poll(state: &mut State, now: f64, tx: &mut Tx) -> bool {
    if state.app.borrow().shutdown && !state.ui.close_flow.window_closing() {
        request_close(state, tx);
    }
    let mut changed = sync_selected_space(state);
    changed |= expire_notice(state, now, tx);
    if crab_cef::macos_application::take_quit_request() {
        request_app_quit(state, tx);
    }
    changed |= poll_application_commands(state, tx);
    if state.ui.draft.focused {
        state.ui.last_chrome_edit = dialogs::ReturnFocus::Draft;
    } else if state.ui.address.focused {
        state.ui.last_chrome_edit = dialogs::ReturnFocus::Address;
    }
    let engine = state.engine.clone();
    let (closed, cancelled, pending, painted, a11y) = {
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        if let Err(error) = runtime.pump() {
            state.ui.notice = error.to_string();
        }
        let painted = drain_osr_frames(state, runtime);
        osr_ime::poll(state, runtime);
        let a11y = osr_a11y::poll(state, runtime, tx);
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
            painted,
            a11y,
        )
    };
    changed |= painted;
    changed |= a11y;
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
    changed |= settings::poll(state, tx);
    changed |= persistence::poll(state, tx);
    changed |= find_ui::poll(state, tx);
    changed |= auth_flows::refresh(state, tx);
    changed |= native_flows::refresh(state, tx);
    changed |= tab_menu::poll(state, tx);
    if state.ui.close_flow.window_closing() && state.ui.close_flow.drained() {
        if !drain_primary_agent_browsers(state) {
            tx.wake_after(Duration::from_millis(50));
            return changed;
        }
        if !state.ui.browsers.is_empty() {
            tx.wake_after(Duration::from_millis(50));
            return changed;
        }
        let shutdown = state.app.borrow().shutdown;
        let mut parent_detached = false;
        if !shutdown {
            if !detach_window_parent(state) {
                tx.wake_after(Duration::from_millis(50));
                return changed;
            }
            parent_detached = true;
            let outcome = state
                .app
                .borrow_mut()
                .document
                .close_window(&state.ui.window);
            match outcome {
                Ok(crab_state::CloseWindowOutcome::Closed) => {
                    {
                        let mut app = state.app.borrow_mut();
                        app.open_windows = app.open_windows.saturating_sub(1);
                    }
                    let _ = persistence::flush(state);
                    state.ui.allow_close = true;
                    tx.close_window();
                    return true;
                }
                Ok(crab_state::CloseWindowOutcome::LastWindow) => {
                    note_window_close(
                        &mut state.app.borrow_mut(),
                        crab_state::CloseWindowOutcome::LastWindow,
                    );
                }
                Err(error) => {
                    state.ui.notice = error.to_string();
                    return true;
                }
            }
        }
        let open_windows = state.app.borrow().open_windows;
        if !parent_detached && !detach_window_parent(state) {
            tx.wake_after(Duration::from_millis(50));
            return changed;
        }
        if open_windows > 1 {
            let mut app = state.app.borrow_mut();
            app.open_windows = app.open_windows.saturating_sub(1);
            drop(app);
            state.ui.allow_close = true;
            tx.close_window();
            return true;
        }
        agent::stop(state);
    }
    let mut slot = engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return false;
    };
    if state.app.borrow().shutdown && state.ui.close_flow.window_closing() {
        if !state.ui.close_flow.drained() {
            tx.wake_after(runtime.next_work_delay().min(Duration::from_millis(50)));
            return changed;
        }
        match runtime.try_shutdown() {
            Ok(true) => {
                state.app.borrow_mut().agent.take();
                state.app.borrow_mut().shutdown = true;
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
                    .app
                    .borrow_mut()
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
        // A windowless page has no first responder to observe, so the shell
        // records page focus itself. Focusing the omnibox, Find, a dialog or
        // any chrome surface releases it, exactly as AppKit focus moving to a
        // Rune edit releases a native CEF view.
        if let Some(item) = state.ui.osr_focus.clone() {
            if chrome_owns_focus(state) || state.ui.components.open {
                state.ui.osr_focus = None;
                if let Some(browser) = state.ui.browsers.get(&item).copied() {
                    let _ = runtime.osr_focus(browser, false);
                    osr_ime::release(runtime, &mut state.ui.osr_ime, browser);
                }
                changed = true;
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
        .app
        .borrow_mut()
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
    let Ok(profiles) = state.app.borrow().document.profiles() else {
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

fn setup(state: &mut State, waker: rune::Waker) {
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        runtime.set_waker(waker.clone());
    }
    // A pane created later hands this waker to its surface, so CEF's paint
    // wakes the window instead of waiting for the next poll.
    state.ui.waker = Some(waker.clone());
    for surface in state.ui.osr_surfaces.values() {
        surface.set_waker(waker.clone());
    }
    state.ui.grab = Some(rune::ImageCache::new(waker).load(components::GRAB_PNG));
    open_restored_windows(state);
}

/// Move each windowless browser's newest BGRA frame into its pane surface.
///
/// `take_frame` is non-blocking and leaves the slot empty, so a pane that has
/// not painted yet is skipped and a frame arriving between polls is never
/// queued behind an older one. A push wakes the window through the surface's
/// waker; the returned flag only notes that state changed for the poll's
/// redraw decision.
fn drain_osr_frames(state: &mut State, runtime: &mut CefRuntime) -> bool {
    let mut painted = false;
    for (item, browser) in &state.ui.browsers {
        let Some(surface) = state.ui.osr_surfaces.get_mut(item) else {
            continue;
        };
        // A completed Rune draw is the receipt that the pane itself painted the
        // frame. It can land a poll after the push, so check before `take_frame`.
        if let Some((submitted, completed)) = surface.first_draw() {
            eprintln!(
                "RUST_BROWSER_OSR_DRAWN item={} submitted={submitted} completed={completed}",
                item.as_str()
            );
        }
        let Some(frame) = runtime.take_frame(*browser) else {
            continue;
        };
        let (width, height, byte_len) = (frame.width, frame.height, frame.byte_len());
        match surface.push(frame) {
            Ok(id) => {
                // One line per pane is the live proof that CEF painted into the
                // surface; a per-frame log would be 30 lines a second.
                if id == 1 {
                    eprintln!(
                        "RUST_BROWSER_OSR_FRAME item={} size={}x{} bytes={}",
                        item.as_str(),
                        width,
                        height,
                        byte_len
                    );
                }
                // The pane is painting again: an earlier push failure's notice
                // is no longer the newest truth about this pane.
                if let Some(sticky) = state.ui.osr_notice.take() {
                    if state.ui.notice == sticky {
                        state.ui.notice.clear();
                    }
                }
                painted = true;
            }
            Err(error) => {
                if state.ui.notice != error {
                    state.ui.notice = error.clone();
                }
                state.ui.osr_notice = Some(error);
            }
        }
    }
    painted
}

/// The split with `split_id` for the active space, plus the fraction it holds now.
fn pane_split(state: &State, split_id: &str) -> Option<(f64, crab_state::PaneSplitGeometry)> {
    let layout = state
        .app
        .borrow_mut()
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
        .app
        .borrow_mut()
        .document
        .select_item(&state.ui.window, &state.ui.space, &item)
        .is_err()
    {
        return false;
    }
    state.ui.address.replace_text(
        state
            .app
            .borrow_mut()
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
    let app = state.app.borrow();
    let Some(space) = app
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
/// The context column's width in logical points: the tab column and every
/// surface that replaces it (Library, Settings, the profile switcher).
const CONTEXT_WIDTH: f32 = 154.0;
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

/// Whether the agent column is drawn. It yields before the page drops under
/// [`PAGE_MIN_WIDTH`], including while a forced context surface is open.
fn chat_visible(width: f32, context_width: f32) -> bool {
    width - RAIL_WIDTH - context_width - CHAT_WIDTH >= PAGE_MIN_WIDTH
}

/// A split pane's own header: its title, a way to focus it, and a close action.
///
/// Only split layouts show this; a single pane keeps the top toolbar instead.
fn pane_menu_title(state: &State, item: &SidebarItemID) -> String {
    let tabs = {
        let app = state.app.borrow();
        app.document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap_or_default()
    };
    tabs.into_iter()
        .find(|tab| &tab.id == item)
        .map(|tab| display_tab_title(state, item, &tab.title))
        .unwrap_or_else(|| "Tab".into())
}

fn pane_header(state: &State, item: &SidebarItemID, focused: bool) -> El {
    let p = harbour::palette();
    let title = pane_menu_title(state, item);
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
            Some(item) => page_surface::pane_slot(state, item, true),
            None => el().w_full().h(0.0).grow(1.0),
        };
    }
    let layout = state
        .app
        .borrow_mut()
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
                .child(page_surface::pane_slot(state, item, focused)),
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
                                    .app
                                    .borrow_mut()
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
    let available = matches!(*state.ui.attached.borrow(), AttachmentState::Ready)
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
    let context_width = CONTEXT_WIDTH;
    let show_context = context_visible(
        state.ui.window_width,
        context_width,
        state.ui.context_collapsed,
        switcher_open || settings::is_open(state) || library::is_open(state),
    );
    let show_chat = chat_visible(
        state.ui.window_width,
        if show_context { context_width } else { 0.0 },
    );
    let rail = col()
        .key("rust-rail")
        .w(44.0)
        .min_w(44.0)
        .h_full()
        .gap(4.0)
        .padding(6.0)
        .fill(rune::Color::WHITE.alpha(0.035))
        .child(el().h(6.0))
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
        .app
        .borrow_mut()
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
                    .fill(if active { p.blue } else { p.rail })
                    .child(text(letter).color(if active {
                        rune::Color::WHITE
                    } else {
                        p.secondary
                    }));
                // The pin shares the avatar's slot and appears under the pointer, so it
                // costs the title nothing.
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
                // title keeps its width. A tab inside a folder cannot be pinned on its
                // own, so that slot keeps the avatar instead of a pin that would do
                // nothing.
                let lead = if depth == 0 {
                    el().w(18.0)
                        .h(18.0)
                        .child(avatar.absolute(0.0, 0.0).group_opacity(1.0, 0.0))
                        .child(pin)
                } else {
                    el().w(18.0).h(18.0).child(avatar)
                };
                // No standing ellipsis: a secondary press anywhere on the row opens the
                // same menu, and the zero-size trigger keeps the menu's anchor.
                let more = tab_menu::row_menu(
                    state,
                    &item,
                    el().w(0.0).h(0.0),
                    RAIL_WIDTH + context_width,
                    &mut layer,
                );
                let select_item = item.clone();
                let rename_item = item.clone();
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
                    });
                // The close button waits at the row's end and shows under the pointer or
                // on the selected tab, so an unselected title keeps its width.
                let close = rune_kit::IconButton::new(&icons::CLOSE)
                    .variant(rune_kit::IconButtonVariant::GhostMuted)
                    .control_size(rune_kit::ControlSize::Mini)
                    .label("Close tab")
                    .build(harbour::kit())
                    .key(format!("rust-tab-close-{}", item.as_str()))
                    .group_opacity(if active { 1.0 } else { 0.0 }, 1.0)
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
                                        let moved =
                                            state.app.borrow_mut().document.move_pane_beside(
                                                &state.ui.window,
                                                &state.ui.space,
                                                &source,
                                                &target,
                                                position,
                                            );
                                        match moved {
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
                                    match state.app.borrow_mut().document.move_tab_to(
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
                    // A selected surface, not the action blue: the kit's selected ink
                    // reads on it, and the blue avatar keeps the active cue.
                    row.fill(p.selected)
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
        let title = pane_menu_title(state, item);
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
            .w(CONTEXT_WIDTH)
            .min_w(CONTEXT_WIDTH)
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
        .child(if state.ui.loading && available {
            el().w(28.0)
                .center()
                .child(
                    rune_kit::Spinner::new()
                        .size(16.0)
                        .color(p.text)
                        .build(harbour::kit()),
                )
                .key("rust-loading")
        } else {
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
                .key("rust-reload")
        })
        .child(address)
        .child({
            let page = state
                .app
                .borrow()
                .document
                .current_url(&state.ui.window)
                .map(str::to_owned);
            let bookmarked = page
                .as_deref()
                .is_some_and(|url| state.app.borrow().bookmarks.contains(url));
            let bookmarkable = page.as_deref().is_some_and(Bookmarks::is_bookmarkable);
            rune_kit::IconButton::new(if bookmarked {
                &rune_kit::glyphs::STAR_FILLED
            } else {
                &icons::STAR
            })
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
    } else if let AttachmentState::Failed(error) = &*state.ui.attached.borrow() {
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
        || matches!(*state.ui.attached.borrow(), AttachmentState::Failed(_))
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
        // The line keeps its height even when quiet, so a notice never pushes the
        // page up or down when it appears.
        .child({
            let quiet = quiet_status(&status);
            row()
                .key("rust-status")
                .h(26.0)
                .gap(6.0)
                .center_y()
                .child(if state.ui.loading && available && !quiet {
                    rune_kit::Spinner::new()
                        .size(14.0)
                        .color(p.text)
                        .build(harbour::kit())
                } else {
                    el().w(0.0)
                })
                .child(
                    text(if quiet { String::new() } else { status })
                        .role("status")
                        .color(if status_error {
                            p.error
                        } else if state.ui.loading && available {
                            p.text
                        } else {
                            p.secondary
                        }),
                )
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
    let (connected, agent_ready, agent_available, agent_hint) = {
        let app = state.app.borrow();
        let hint = match (&app.agent_support, app.agent_mode) {
            (Some(support), Some(mode)) => {
                let discovery = match mode {
                    config::AgentMode::ReadOnly => "rust-agent-read.json",
                    config::AgentMode::Journey => "rust-agent-journey.json",
                    config::AgentMode::Interaction => "rust-agent-interaction.json",
                };
                format!(
                    "An MCP client can connect through {}.",
                    support.join(discovery).display()
                )
            }
            _ => {
                "Agent access is off for this run. Relaunch CrabScape to offer a connection again."
                    .to_owned()
            }
        };
        (
            app.agent_clients > 0,
            app.agent.is_some(),
            app.agent_support.is_some(),
            hint,
        )
    };
    let agent_activity = state.app.borrow().agent_activity.clone();
    let chat_label = if connected {
        "Connected"
    } else if agent_ready {
        "Ready"
    } else if agent_available {
        "Paused"
    } else {
        "Off"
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
                .child(text("Agent").font(type_::TITLE).color(p.text))
                .child(el().w(6.0).h(6.0).radius(3.0).fill(if connected {
                    harbour::kit().c.success.fg
                } else if agent_ready {
                    p.focus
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
                .child(if agent_available {
                    ui::Button::new(if agent_ready { "Pause" } else { "Resume" })
                        .variant(ui::ButtonVariant::Ghost)
                        .size(ui::ButtonSize::Xs)
                        .width(56.0)
                        .build()
                        .key("rust-agent-toggle")
                        .label(if agent_ready {
                            "Pause the agent endpoint"
                        } else {
                            "Resume the agent endpoint"
                        })
                        .on_press_tx(|state: &mut State, _tx: &mut Tx| {
                            if state.app.borrow().agent.is_some() {
                                agent::pause(state);
                            } else {
                                agent::resume(state);
                            }
                        })
                } else {
                    el().w(0.0)
                })
                .child(if agent_available {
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
                .child(if agent_activity.is_empty() {
                    ui::Empty::new(if !agent_available {
                        "Agent endpoint off"
                    } else if connected {
                        "No activity yet"
                    } else if agent_ready {
                        "No agent connected"
                    } else {
                        "Agent endpoint paused"
                    })
                    .description(if !agent_available {
                        agent_hint.as_str()
                    } else if connected {
                        "Tool calls from the connected agent appear here."
                    } else if agent_ready {
                        agent_hint.as_str()
                    } else {
                        "Resume to offer a connection again."
                    })
                    .build()
                } else {
                    col().w_full().gap(6.0).children(
                        agent_activity
                            .iter()
                            .take(20)
                            .enumerate()
                            .map(|(index, activity)| {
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
                            }),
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
        // The traffic lights sit over this band: it is the window's drag handle.
        .child(row().key("rust-titlebar").w_full().h(26.0).window_drag())
        .child(
            row()
                .w_full()
                .h(0.0)
                .grow(1.0)
                .gap(0.0)
                .child(rail)
                .child(if show_context { context } else { el().w(0.0) })
                .child(page)
                .child(if show_chat { chat } else { el().w(0.0) }),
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

fn window_app(state: State) -> App<State> {
    let mut spec = AppSpec::new("CrabScape", (1280.0, 860.0), initial_state, view);
    spec.min_size = Some((960.0, 640.0));
    spec.poll = Some(poll);
    spec.setup = Some(setup);
    spec.on_key = Some(key);

    let engine = state.engine.clone();
    let host_window = state.ui.host_window;
    let attached = state.ui.attached.clone();
    let app_state = state.app.clone();
    let shell = state.ui.shell.clone();
    let init_shell = shell.clone();
    let app = App::new(spec)
        .init(move || {
            let mut state = state;
            state.ui.shell = init_shell;
            state
        })
        .on_window(move |window| {
            *shell.borrow_mut() = Some(window.clone());
            match crab_cef::macos_application::install_cef_application() {
                Ok(contract) => eprintln!(
                    "RUST_BROWSER_RUNE_APPLICATION class={} cef_protocol={}",
                    contract.class_name, contract.conforms_to_cef_app_protocol
                ),
                Err(error) => {
                    *attached.borrow_mut() = AttachmentState::Failed(error.to_string());
                    return;
                }
            }
            let profile_menu_installed = crab_cef::macos_application::install_profile_menu();
            let application_menu_installed =
                crab_cef::macos_application::install_application_menu();
            if !profile_menu_installed || !application_menu_installed {
                eprintln!("RUST_NATIVE_MENU_UNAVAILABLE");
            }
            let result = window.with_raw_handle(|handle| {
                let raw_window_handle::RawWindowHandle::AppKit(handle) = handle.as_raw() else {
                    panic!("expected AppKit view");
                };
                let mut slot = engine.borrow_mut();
                let runtime = slot.as_mut().expect("runtime initialized before Rune");
                // CEF retains the root synchronously; no borrowed pointer escapes this callback.
                unsafe { runtime.attach_parent_for(host_window, handle.ns_view) }
            });
            match result {
                Ok(Ok(())) => {
                    *attached.borrow_mut() = AttachmentState::Ready;
                    if host_window != HostWindowId::PRIMARY {
                        app_state.borrow_mut().open_windows += 1;
                    }
                }
                other => {
                    let error = format!("{other:?}");
                    eprintln!("RUST_BROWSER_ATTACH_FAILED {error}");
                    *attached.borrow_mut() = AttachmentState::Failed(error);
                }
            }
        })
        .chrome(Chrome {
            full_size_content: true,
            ..Chrome::DEFAULT
        })
        .on_close(native_close)
        .on_reopen(on_reopen)
        // IME composition for a windowless page: Rune has no per-element input
        // method hook, so this app-level one is the documented path for an
        // editor the app draws itself (the OSR pane's `El::ime_cursor` caret).
        .on_ime(osr_ime::app_ime)
        .keep_running();
    app
}

fn fresh_document_id(app: &mut AppState) -> Result<String, String> {
    if app.next_id > 999_999_999_997 {
        return Err("Workspace ID sequence is exhausted".into());
    }
    let id = format!("00000000-0000-4000-8000-{:012}", app.next_id);
    app.next_id += 1;
    Ok(id)
}

fn open_new_window(state: &mut State) {
    if state.app.borrow().shutdown {
        return;
    }
    let (profile_id, url) = {
        let app = state.app.borrow();
        let workspace = app.document.workspace();
        let current_profile_id = workspace
            .window(&state.ui.window)
            .and_then(|window| window.space(&state.ui.space))
            .map(|space| space.profile_id.clone());
        let profiles = app.document.profiles().unwrap_or_default();
        let profile = current_profile_id
            .and_then(|id| profiles.iter().find(|profile| profile.id == id))
            .filter(|profile| profile.is_switchable())
            .or_else(|| profiles.iter().find(|profile| profile.is_switchable()));
        let Some(profile) = profile else {
            state.ui.notice = "No person profile is available for a new window.".into();
            return;
        };
        (
            profile.id.clone(),
            app.document
                .current_url(&state.ui.window)
                .unwrap_or(&app.initial_url)
                .to_owned(),
        )
    };
    let (window_id, space_id, host_window) = {
        let mut app = state.app.borrow_mut();
        let ids = (
            fresh_document_id(&mut app).map(WindowID::new),
            fresh_document_id(&mut app).map(SpaceID::new),
            fresh_document_id(&mut app).map(PaneID::new),
            fresh_document_id(&mut app).map(SidebarItemID::new),
        );
        let (Ok(window_id), Ok(space_id), Ok(pane_id), Ok(item_id)) = ids else {
            state.ui.notice = "Workspace ID sequence is exhausted".into();
            return;
        };
        let host_window = HostWindowId(app.next_host_window_id);
        let Some(next_host) = app.next_host_window_id.checked_add(1) else {
            state.ui.notice = "Native window ID sequence is exhausted".into();
            return;
        };
        app.next_host_window_id = next_host;
        if let Err(error) = app.document.open_window(
            window_id.clone(),
            space_id.clone(),
            profile_id.clone(),
            pane_id.clone(),
            item_id.clone(),
            "New Window",
            Some(url.clone()),
        ) {
            state.ui.notice = error.to_string();
            return;
        }
        (window_id, space_id, host_window)
    };
    if !persistence::flush(state) {
        state.ui.notice = "The new window could not be saved yet.".into();
    }
    let attached = Rc::new(RefCell::new(AttachmentState::Pending));
    let child = state.sibling_window(window_id.clone(), space_id, url, host_window, attached);
    let key = format!("CrabScape-{}", window_id.as_str());
    let _ = rune::open_window(rune::WindowSpec::from_app(key, window_app(child)));
}

fn open_restored_windows(state: &mut State) {
    let windows = {
        let mut app = state.app.borrow_mut();
        if app.restored_windows_opened {
            return;
        }
        app.restored_windows_opened = true;
        let targets = app
            .document
            .workspace()
            .windows
            .iter()
            .skip(1)
            .filter_map(|window| {
                let space = window.active_space_id_for_selection()?.clone();
                let url = app
                    .document
                    .current_url(&window.id)
                    .unwrap_or(&app.initial_url)
                    .to_owned();
                Some((window.id.clone(), space, url))
            })
            .collect::<Vec<_>>();
        let mut windows = Vec::with_capacity(targets.len());
        for (window, space, url) in targets {
            let host_window = HostWindowId(app.next_host_window_id);
            let Some(next_host_window_id) = app.next_host_window_id.checked_add(1) else {
                break;
            };
            app.next_host_window_id = next_host_window_id;
            windows.push((window, space, url, host_window));
        }
        windows
    };
    for (window, space, url, host_window) in windows {
        let attached = Rc::new(RefCell::new(AttachmentState::Pending));
        let child = state.sibling_window(window.clone(), space, url, host_window, attached);
        let key = format!("CrabScape-{}", window.as_str());
        let _ = rune::open_window(rune::WindowSpec::from_app(key, window_app(child)));
    }
}

fn archive_field<'a>(entry: &'a serde_json::Value, field: &str) -> Option<&'a str> {
    entry
        .get(field)
        .and_then(|value| value.get("rawValue"))
        .and_then(serde_json::Value::as_str)
}

/// Rebuilds the most recently closed document window from its contiguous archive
/// rows. The hidden Rune host is reused, so its restored UI stays paired with
/// the native host and CEF parent that Rune will show after this hook returns.
fn restore_archived_window(state: &mut State) -> Result<(), String> {
    let rows = {
        let app = state.app.borrow();
        let value = app.document.to_value().map_err(|error| error.to_string())?;
        let archive = value
            .get("document")
            .and_then(|document| document.get("archive"))
            .and_then(serde_json::Value::as_array)
            .ok_or_else(|| "The closed window archive is unavailable.".to_owned())?;
        let last = archive
            .last()
            .ok_or_else(|| "No recently closed window is available.".to_owned())?;
        let window_id = archive_field(last, "windowID")
            .ok_or_else(|| "The closed window attribution is invalid.".to_owned())?;
        let rows = archive
            .iter()
            .rev()
            .take_while(|entry| archive_field(entry, "windowID") == Some(window_id))
            .cloned()
            .collect::<Vec<_>>();
        if archive_field(last, "windowID") != Some(state.ui.window.as_str()) {
            return Err("The most recently closed window is no longer available.".into());
        }
        rows
    };
    let original_first = rows
        .last()
        .ok_or_else(|| "No tabs were archived for the closed window.".to_owned())?;
    let window_id = WindowID::new(
        archive_field(original_first, "windowID")
            .ok_or_else(|| "The closed window attribution is invalid.".to_owned())?,
    );
    let selected_space = SpaceID::new(
        archive_field(original_first, "spaceID")
            .ok_or_else(|| "The closed space attribution is invalid.".to_owned())?,
    );

    let mut spaces = Vec::<(SpaceID, EngineProfileID)>::new();
    for entry in rows.iter().rev() {
        let space = SpaceID::new(
            archive_field(entry, "spaceID")
                .ok_or_else(|| "The closed space attribution is invalid.".to_owned())?,
        );
        let profile = EngineProfileID::new(
            archive_field(entry, "profileID")
                .ok_or_else(|| "The closed tab profile attribution is invalid.".to_owned())?,
        );
        if !spaces.iter().any(|(known, _)| known == &space) {
            spaces.push((space, profile));
        }
    }
    let (first_space, first_profile) = spaces
        .first()
        .cloned()
        .ok_or_else(|| "No spaces were archived for the closed window.".to_owned())?;
    let window_exists = state
        .app
        .borrow()
        .document
        .workspace()
        .window(&window_id)
        .is_some();

    {
        let mut app = state.app.borrow_mut();
        let mut placeholders = Vec::new();
        if !window_exists {
            let first_pane = PaneID::new(fresh_document_id(&mut app)?);
            let first_item = SidebarItemID::new(fresh_document_id(&mut app)?);
            app.document
                .open_window(
                    window_id.clone(),
                    first_space.clone(),
                    first_profile,
                    first_pane,
                    first_item.clone(),
                    "Restored Window",
                    Some("about:blank".into()),
                )
                .map_err(|error| error.to_string())?;
            placeholders.push((first_space.clone(), first_item));
        }
        for (space, profile) in &spaces {
            let existing_profile = app
                .document
                .workspace()
                .window(&window_id)
                .and_then(|window| window.space(space))
                .map(|space| &space.profile_id);
            if existing_profile == Some(profile) {
                continue;
            }
            if existing_profile.is_some() {
                return Err("The closed space belongs to another profile.".into());
            }
            let pane = PaneID::new(fresh_document_id(&mut app)?);
            let item = SidebarItemID::new(fresh_document_id(&mut app)?);
            app.document
                .create_space(
                    &window_id,
                    profile,
                    space.clone(),
                    pane,
                    item.clone(),
                    "Restored",
                    false,
                )
                .map_err(|error| error.to_string())?;
            placeholders.push((space.clone(), item));
        }
        for entry in &rows {
            let space = SpaceID::new(
                archive_field(entry, "spaceID")
                    .ok_or_else(|| "The closed space attribution is invalid.".to_owned())?,
            );
            let pane = PaneID::new(fresh_document_id(&mut app)?);
            app.document
                .restore_last_closed_tab(&window_id, &space, pane)
                .map_err(|error| error.to_string())?;
        }
        app.document
            .select_space(&window_id, &selected_space)
            .map_err(|error| error.to_string())?;
        for (space, item) in &placeholders {
            app.document
                .close_tab(&window_id, space, item, false, 0.0)
                .map_err(|error| error.to_string())?;
        }
        app.open_windows = if window_exists {
            app.open_windows.max(1)
        } else {
            app.open_windows.saturating_add(1)
        };
        app.shutdown = false;
    }
    let url = state
        .app
        .borrow()
        .document
        .current_url(&window_id)
        .unwrap_or("about:blank")
        .to_owned();
    let host = state.ui.host_window;
    let attached = state.ui.attached.clone();
    let shell = state.ui.shell.clone();
    state.ui = WindowUI::new(window_id, selected_space, &url, host, attached);
    state.ui.shell = shell;
    if !persistence::flush(state) {
        state.ui.notice = "The restored window could not be saved yet.".into();
    }
    Ok(())
}

fn handle_reopen(state: &mut State, has_visible_windows: bool) {
    if has_visible_windows {
        return;
    }
    let window_still_open = state
        .app
        .borrow()
        .document
        .workspace()
        .window(&state.ui.window)
        .is_some();
    if window_still_open {
        if window_has_tabs(state) {
            let mut app = state.app.borrow_mut();
            app.shutdown = false;
            app.open_windows = app.open_windows.max(1);
            drop(app);
            let _ = attach_window_parent(state);
            return;
        }
        match restore_archived_window(state) {
            Ok(()) => {
                let _ = attach_window_parent(state);
            }
            Err(error) if !error.starts_with("The most recently closed window") => {
                state.ui.notice = error;
            }
            Err(_) => {}
        }
        return;
    }
    match restore_archived_window(state) {
        Ok(()) => {
            let _ = attach_window_parent(state);
        }
        Err(error) => {
            if !error.starts_with("The most recently closed window") {
                state.ui.notice = error;
            }
        }
    }
}

fn on_reopen(state: &mut State, has_visible_windows: bool, _tx: &mut Tx) -> bool {
    handle_reopen(state, has_visible_windows);
    // A false result lets Rune show and activate this retained host. Its WindowUI
    // has been rebound above when its document window had already been archived.
    false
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
    match crab_state::SettingsFileStore::acquire(support.join("settings.json")) {
        Ok(settings_store) => persistence::attach_settings(&mut startup_state, settings_store),
        Err(error) => {
            eprintln!("RUST_SETTINGS_STORE_UNAVAILABLE {error}");
            startup_state.app.borrow_mut().settings = Settings::default();
        }
    }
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
    if let Some(agent_mode) = config.agent_mode {
        // The endpoint is an offer, never a reason to refuse the browser.
        if let Err(error) = agent::configure(&mut startup_state, &support, agent_mode) {
            eprintln!("RUST_AGENT_ENDPOINT_UNAVAILABLE {error}");
            startup_state.ui.notice = format!("Agent endpoint unavailable: {error}");
        }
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
    let app = window_app(startup_state);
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
    fn a_notice_leaves_after_its_ttl() {
        let mut state = initial_state();
        let mut tx = Tx::default();
        state.ui.notice = "Bookmark saved".into();
        assert!(!expire_notice(&mut state, 0.0, &mut tx));
        assert_eq!(state.ui.notice, "Bookmark saved");
        assert!(!expire_notice(&mut state, NOTICE_TTL - 0.1, &mut tx));
        assert!(expire_notice(&mut state, NOTICE_TTL, &mut tx));
        assert!(state.ui.notice.is_empty());
    }

    #[test]
    fn pane_header_and_pane_menu_titles_build_for_split_panes() {
        let mut state = initial_state();
        split_active_pane_along(
            &mut state,
            &mut Tx::default(),
            crab_state::PaneArrangement::Row,
        );
        let item = state.active_id().expect("split tab");
        state.ui.pane_menu = Some(item.clone());

        let _header = pane_header(&state, &item, true);
        assert_ne!(pane_menu_title(&state, &item), "Tab");
    }

    #[test]
    fn windows_share_app_document_but_keep_window_ui_independent() {
        let mut first = initial_state();
        let second_window = WindowID::new("00000000-0000-4000-8000-000000000101");
        let second_space = SpaceID::new("00000000-0000-4000-8000-000000000102");
        let second = first.sibling_window(
            second_window.clone(),
            second_space.clone(),
            "https://second.example/".into(),
            HostWindowId(1),
            Rc::new(RefCell::new(AttachmentState::Pending)),
        );
        assert!(Rc::ptr_eq(&first.app, &second.app));

        let profile = first.app.borrow().document.profiles().unwrap()[0]
            .id
            .clone();
        first
            .app
            .borrow_mut()
            .document
            .open_window(
                second_window.clone(),
                second_space.clone(),
                profile,
                PaneID::new("00000000-0000-4000-8000-000000000103"),
                SidebarItemID::new("00000000-0000-4000-8000-000000000104"),
                "Second",
                Some("https://second.example/".into()),
            )
            .unwrap();
        assert_eq!(second.app.borrow().document.workspace().windows.len(), 2);

        first.ui.address.replace_text("https://first.example/");
        first.ui.space = SpaceID::new("first-ui-only");
        first.ui.viewport = Rect {
            x: 1.0,
            y: 2.0,
            width: 300.0,
            height: 400.0,
        };
        first
            .ui
            .browsers
            .insert(SidebarItemID::new("first-tab"), BrowserId(9));
        assert_eq!(second.ui.address.text, "https://second.example/");
        assert_eq!(second.ui.space, second_space);
        assert_ne!(first.ui.viewport, second.ui.viewport);
        assert!(second.ui.browsers.is_empty());
        assert_eq!(first.ui.host_window, HostWindowId::PRIMARY);
        assert_eq!(second.ui.host_window, HostWindowId(1));
    }

    #[test]
    fn window_chrome_and_pane_geometry_are_independent_in_both_directions() {
        let mut first = initial_state();
        let second_window = WindowID::new("00000000-0000-4000-8000-000000000111");
        let second_space = SpaceID::new("00000000-0000-4000-8000-000000000112");
        let second_item = SidebarItemID::new("00000000-0000-4000-8000-000000000114");
        let second = first.sibling_window(
            second_window.clone(),
            second_space.clone(),
            "https://second.example/".into(),
            HostWindowId(1),
            Rc::new(RefCell::new(AttachmentState::Pending)),
        );
        let profile = first.app.borrow().document.profiles().unwrap()[0]
            .id
            .clone();
        first
            .app
            .borrow_mut()
            .document
            .open_window(
                second_window,
                second_space.clone(),
                profile,
                PaneID::new("00000000-0000-4000-8000-000000000113"),
                second_item.clone(),
                "Second",
                Some("https://second.example/".into()),
            )
            .unwrap();
        let mut second = second;

        let second_initial_address = second.ui.address.text.clone();
        first.ui.address.replace_text("first query");
        first.ui.address.focused = true;
        omnibox::open(&mut first);
        assert_eq!(second.ui.address.text, second_initial_address);
        second.ui.address.replace_text("second query");
        second.ui.address.focused = true;
        omnibox::open(&mut second);
        assert_eq!(first.ui.address.text, "first query");
        assert_eq!(second.ui.address.text, "second query");
        assert_ne!(
            omnibox::candidates(&first)[0].primary,
            omnibox::candidates(&second)[0].primary
        );

        first.ui.context_collapsed = true;
        first.ui.notice = "first-only notice".into();
        find_ui::open(&mut first, &mut Tx::default());
        assert!(first.ui.find.open);
        assert!(!second.ui.find.open);
        find_ui::close(&mut first, &mut Tx::default());
        library::open(&mut first, &mut Tx::default());
        assert!(library::is_open(&first));
        assert!(!library::is_open(&second));
        library::dismiss(&mut first);
        library::open(&mut second, &mut Tx::default());
        assert!(!library::is_open(&first) && library::is_open(&second));
        library::open(&mut first, &mut Tx::default());
        assert!(library::is_open(&first) && library::is_open(&second));
        settings::open(&mut first);
        assert!(settings::is_open(&first));
        assert!(!settings::is_open(&second));
        settings::close(&mut first);
        settings::open(&mut second);
        assert!(!settings::is_open(&first) && settings::is_open(&second));
        settings::open(&mut first);
        assert!(settings::is_open(&first) && settings::is_open(&second));
        components::open(&mut first);
        assert!(first.ui.components.open);
        assert!(!second.ui.components.open);
        components::close(&mut first);
        components::open(&mut second);
        assert!(!first.ui.components.open && second.ui.components.open);
        components::open(&mut first);
        assert!(first.ui.context_collapsed);
        assert!(!second.ui.context_collapsed);
        assert_eq!(first.ui.notice, "first-only notice");
        assert!(!settings::is_open(&first));
        assert!(!settings::is_open(&second));
        assert!(first.ui.components.open);
        assert!(second.ui.components.open);

        first.ui.context_collapsed = false;
        second.ui.context_collapsed = true;
        second.ui.notice = "second-only notice".into();
        find_ui::open(&mut second, &mut Tx::default());
        assert!(second.ui.find.open);
        assert!(!first.ui.find.open);
        find_ui::close(&mut second, &mut Tx::default());
        library::open(&mut second, &mut Tx::default());
        assert!(library::is_open(&second));
        assert!(!library::is_open(&first));
        settings::open(&mut second);
        assert!(settings::is_open(&second));
        assert!(!settings::is_open(&first));
        components::open(&mut second);
        assert!(!first.ui.context_collapsed && second.ui.context_collapsed);
        assert_eq!(first.ui.notice, "first-only notice");
        assert_eq!(second.ui.notice, "second-only notice");
        assert!(first.ui.components.open && second.ui.components.open);

        split_active_pane_along(
            &mut first,
            &mut Tx::default(),
            crab_state::PaneArrangement::Row,
        );
        split_active_pane_along(
            &mut second,
            &mut Tx::default(),
            crab_state::PaneArrangement::Row,
        );
        for (state, fraction) in [(&mut first, 0.3), (&mut second, 0.7)] {
            let split_id = match state
                .app
                .borrow()
                .document
                .workspace()
                .window(&state.ui.window)
                .unwrap()
                .space(&state.ui.space)
                .unwrap()
                .effective_pane_layout()
                .unwrap()
            {
                crab_state::PaneLayout::Split { id, .. } => id,
                crab_state::PaneLayout::Pane { .. } => panic!("expected split"),
            };
            state
                .app
                .borrow_mut()
                .document
                .resize_pane_split(&state.ui.window, &state.ui.space, &split_id, fraction)
                .unwrap();
        }
        let pane_layout = |state: &State| {
            state
                .app
                .borrow()
                .document
                .workspace()
                .window(&state.ui.window)
                .unwrap()
                .space(&state.ui.space)
                .unwrap()
                .effective_pane_layout()
                .unwrap()
        };
        let first_layout = pane_layout(&first);
        let second_layout = pane_layout(&second);
        let fraction = |layout: &crab_state::PaneLayout| match layout {
            crab_state::PaneLayout::Split { fraction, .. } => *fraction,
            crab_state::PaneLayout::Pane { .. } => panic!("expected split"),
        };
        assert_eq!(fraction(&first_layout), 0.3);
        assert_eq!(fraction(&second_layout), 0.7);
        let active_pane = |state: &State| {
            state
                .app
                .borrow()
                .document
                .workspace()
                .window(&state.ui.window)
                .unwrap()
                .space(&state.ui.space)
                .unwrap()
                .effective_active_pane_id()
                .cloned()
        };
        assert_ne!(active_pane(&first), active_pane(&second));
        assert_ne!(first.active_id(), Some(second_item));
        assert_ne!(second.active_id(), first.active_id());
    }

    #[test]
    fn closing_nonlast_window_does_not_request_app_shutdown_but_last_does() {
        let state = initial_state();
        let second_window = WindowID::new("00000000-0000-4000-8000-000000000201");
        let second_space = SpaceID::new("00000000-0000-4000-8000-000000000202");
        let (profile, first_window, second_window) = {
            let app = state.app.borrow();
            (
                app.document.profiles().unwrap()[0].id.clone(),
                app.document.workspace().windows[0].id.clone(),
                second_window,
            )
        };
        state
            .app
            .borrow_mut()
            .document
            .open_window(
                second_window.clone(),
                second_space,
                profile,
                PaneID::new("00000000-0000-4000-8000-000000000203"),
                SidebarItemID::new("00000000-0000-4000-8000-000000000204"),
                "Second",
                None,
            )
            .unwrap();
        state.app.borrow_mut().open_windows = 2;
        let closed = state
            .app
            .borrow_mut()
            .document
            .close_window(&first_window)
            .unwrap();
        assert_eq!(closed, crab_state::CloseWindowOutcome::Closed);
        assert!(!note_window_close(&mut state.app.borrow_mut(), closed));
        assert!(!state.app.borrow().shutdown);

        state.app.borrow_mut().open_windows = 1;
        let last = state
            .app
            .borrow_mut()
            .document
            .close_window(&second_window)
            .unwrap();
        assert_eq!(last, crab_state::CloseWindowOutcome::LastWindow);
        assert!(note_window_close(&mut state.app.borrow_mut(), last));
        assert!(state.app.borrow().shutdown);
    }

    #[test]
    fn application_quit_shuts_down_every_window() {
        let mut state = initial_state();
        state.app.borrow_mut().open_windows = 2;
        handle_application_command(
            &mut state,
            crab_cef::macos_application::ApplicationCommand::Quit,
            &mut Tx::default(),
        );
        assert!(state.app.borrow().shutdown);
    }

    fn archive_len(state: &State) -> usize {
        state
            .app
            .borrow()
            .document
            .to_value()
            .unwrap()
            .get("document")
            .and_then(|document| document.get("archive"))
            .and_then(serde_json::Value::as_array)
            .map_or(0, Vec::len)
    }

    fn key_event(key: char, shift: bool) -> KeyEvent {
        KeyEvent {
            key: Key::Command(key),
            mods: rune::Mods {
                cmd: true,
                shift,
                ..Default::default()
            },
        }
    }

    fn close_one_archived_tab(state: &mut State) -> SidebarItemID {
        let existing = state.active_id().unwrap();
        let restored = SidebarItemID::new("00000000-0000-4000-8000-000000000401");
        state
            .app
            .borrow_mut()
            .document
            .open_tab(
                &state.ui.window,
                &state.ui.space,
                PaneID::new("00000000-0000-4000-8000-000000000402"),
                restored.clone(),
                Some("Archived".into()),
                Some("https://archived.example/".into()),
                true,
            )
            .unwrap();
        state
            .app
            .borrow_mut()
            .document
            .close_tab(
                &state.ui.window,
                &state.ui.space,
                &restored,
                true,
                seconds_since_2001(),
            )
            .unwrap();
        assert_eq!(state.active_id(), Some(existing));
        restored
    }

    #[test]
    fn command_t_and_command_shift_t_are_disjoint_on_key_and_menu_routes() {
        let mut key_new = initial_state();
        close_one_archived_tab(&mut key_new);
        let before = key_new
            .app
            .borrow()
            .document
            .tabs(&key_new.ui.window, &key_new.ui.space)
            .unwrap()
            .len();
        let archived_before = archive_len(&key_new);
        assert!(key(
            &mut key_new,
            &key_event('t', false),
            &mut Tx::default()
        ));
        assert_eq!(
            key_new
                .app
                .borrow()
                .document
                .tabs(&key_new.ui.window, &key_new.ui.space)
                .unwrap()
                .len(),
            before + 1
        );
        assert_eq!(
            archive_len(&key_new),
            archived_before,
            "⌘T must not restore"
        );

        let mut key_restore = initial_state();
        close_one_archived_tab(&mut key_restore);
        let before = key_restore
            .app
            .borrow()
            .document
            .tabs(&key_restore.ui.window, &key_restore.ui.space)
            .unwrap()
            .len();
        assert!(key(
            &mut key_restore,
            &key_event('t', true),
            &mut Tx::default()
        ));
        assert_eq!(
            key_restore
                .app
                .borrow()
                .document
                .tabs(&key_restore.ui.window, &key_restore.ui.space)
                .unwrap()
                .len(),
            before + 1
        );
        assert_eq!(archive_len(&key_restore), 0, "⌘⇧T must restore");

        let mut menu_new = initial_state();
        close_one_archived_tab(&mut menu_new);
        let before = menu_new
            .app
            .borrow()
            .document
            .tabs(&menu_new.ui.window, &menu_new.ui.space)
            .unwrap()
            .len();
        let archived_before = archive_len(&menu_new);
        menu_new.ui.host_window = HostWindowId(81);
        crab_cef::macos_application::queue_application_command_for_window(
            menu_new.ui.host_window,
            crab_cef::macos_application::ApplicationCommand::NewTab,
        );
        assert!(poll_application_commands(&mut menu_new, &mut Tx::default()));
        assert_eq!(
            menu_new
                .app
                .borrow()
                .document
                .tabs(&menu_new.ui.window, &menu_new.ui.space)
                .unwrap()
                .len(),
            before + 1
        );
        assert_eq!(
            archive_len(&menu_new),
            archived_before,
            "menu ⌘T must not restore"
        );

        let mut menu_restore = initial_state();
        close_one_archived_tab(&mut menu_restore);
        let before = menu_restore
            .app
            .borrow()
            .document
            .tabs(&menu_restore.ui.window, &menu_restore.ui.space)
            .unwrap()
            .len();
        menu_restore.ui.host_window = HostWindowId(82);
        crab_cef::macos_application::queue_application_command_for_window(
            menu_restore.ui.host_window,
            crab_cef::macos_application::ApplicationCommand::RestoreLastClosedTab,
        );
        assert!(poll_application_commands(
            &mut menu_restore,
            &mut Tx::default()
        ));
        assert_eq!(
            menu_restore
                .app
                .borrow()
                .document
                .tabs(&menu_restore.ui.window, &menu_restore.ui.space)
                .unwrap()
                .len(),
            before + 1
        );
        assert_eq!(archive_len(&menu_restore), 0, "menu ⌘⇧T must restore");
    }

    #[test]
    fn targeted_command_from_secondary_window_mutates_only_its_document_and_ui() {
        let mut first = initial_state();
        let first_window = first.ui.window.clone();
        let first_space = first.ui.space.clone();
        let first_tabs = first
            .app
            .borrow()
            .document
            .tabs(&first_window, &first_space)
            .unwrap()
            .len();
        let second_window = WindowID::new("00000000-0000-4000-8000-000000000411");
        let second_space = SpaceID::new("00000000-0000-4000-8000-000000000412");
        let profile = first.app.borrow().document.profiles().unwrap()[0]
            .id
            .clone();
        first
            .app
            .borrow_mut()
            .document
            .open_window(
                second_window.clone(),
                second_space.clone(),
                profile,
                PaneID::new("00000000-0000-4000-8000-000000000413"),
                SidebarItemID::new("00000000-0000-4000-8000-000000000414"),
                "Second",
                Some("https://second.example/".into()),
            )
            .unwrap();
        first.app.borrow_mut().open_windows = 2;
        let mut second = first.sibling_window(
            second_window.clone(),
            second_space.clone(),
            "https://second.example/".into(),
            HostWindowId(1),
            Rc::new(RefCell::new(AttachmentState::Pending)),
        );
        let second_tabs = second
            .app
            .borrow()
            .document
            .tabs(&second_window, &second_space)
            .unwrap()
            .len();
        assert!(!first.ui.address.focused);
        assert!(!second.ui.address.focused);

        crab_cef::macos_application::queue_application_command_for_window(
            HostWindowId(1),
            crab_cef::macos_application::ApplicationCommand::NewTab,
        );
        assert!(!poll_application_commands(&mut first, &mut Tx::default()));
        assert_eq!(
            first
                .app
                .borrow()
                .document
                .tabs(&first_window, &first_space)
                .unwrap()
                .len(),
            first_tabs
        );
        assert!(!first.ui.address.focused);

        assert!(poll_application_commands(&mut second, &mut Tx::default()));
        assert_eq!(
            first
                .app
                .borrow()
                .document
                .tabs(&first_window, &first_space)
                .unwrap()
                .len(),
            first_tabs
        );
        assert_eq!(
            second
                .app
                .borrow()
                .document
                .tabs(&second_window, &second_space)
                .unwrap()
                .len(),
            second_tabs + 1
        );
        assert!(second.ui.address.focused);
        assert!(!first.ui.address.focused);
    }

    #[test]
    fn command_w_closes_a_tab_then_uses_window_close_for_the_last_tab() {
        let mut state = initial_state();
        let second = SidebarItemID::new("00000000-0000-4000-8000-000000000421");
        state
            .app
            .borrow_mut()
            .document
            .open_tab(
                &state.ui.window,
                &state.ui.space,
                PaneID::new("00000000-0000-4000-8000-000000000422"),
                second,
                Some("Second".into()),
                Some("https://second.example/".into()),
                true,
            )
            .unwrap();
        let mut tx = Tx::default();
        assert!(key(&mut state, &key_event('w', false), &mut tx));
        assert_eq!(
            state
                .app
                .borrow()
                .document
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(archive_len(&state), 1);
        assert!(!state.ui.close_flow.window_closing());

        let mut last = initial_state();
        assert!(key(&mut last, &key_event('w', false), &mut Tx::default()));
        assert!(
            last.ui.close_flow.window_closing(),
            "last-tab ⌘W must use request_close"
        );
        assert!(last.app.borrow().shutdown);

        let mut shifted_close = initial_state();
        assert!(key(
            &mut shifted_close,
            &key_event('w', true),
            &mut Tx::default()
        ));
        assert!(
            shifted_close.ui.close_flow.window_closing(),
            "⌘⇧W must close the window"
        );

        let mut menu_close = initial_state();
        let menu_second = SidebarItemID::new("00000000-0000-4000-8000-000000000423");
        menu_close.ui.host_window = HostWindowId(83);
        menu_close
            .app
            .borrow_mut()
            .document
            .open_tab(
                &menu_close.ui.window,
                &menu_close.ui.space,
                PaneID::new("00000000-0000-4000-8000-000000000424"),
                menu_second,
                Some("Second".into()),
                Some("https://second.example/".into()),
                true,
            )
            .unwrap();
        crab_cef::macos_application::queue_application_command_for_window(
            menu_close.ui.host_window,
            crab_cef::macos_application::ApplicationCommand::CloseTab,
        );
        assert!(poll_application_commands(
            &mut menu_close,
            &mut Tx::default()
        ));
        assert_eq!(
            menu_close
                .app
                .borrow()
                .document
                .tabs(&menu_close.ui.window, &menu_close.ui.space)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(archive_len(&menu_close), 1);
    }

    #[test]
    fn command_n_opens_a_window_on_the_first_shortcut_event() {
        let mut state = initial_state();
        let command_n = key_event('n', false);
        assert!(key(&mut state, &command_n, &mut Tx::default()));
        assert_eq!(state.app.borrow().document.workspace().windows.len(), 2);

        let before = state.app.borrow().document.workspace().windows.len();
        state.ui.host_window = HostWindowId(84);
        crab_cef::macos_application::queue_application_command_for_window(
            state.ui.host_window,
            crab_cef::macos_application::ApplicationCommand::NewWindow,
        );
        assert!(poll_application_commands(&mut state, &mut Tx::default()));
        assert_eq!(
            state.app.borrow().document.workspace().windows.len(),
            before + 1,
            "the native File menu equivalent must use the same new-window action"
        );
    }

    #[test]
    fn reopen_at_zero_open_windows_restores_the_last_closed_window_and_tabs() {
        let first = initial_state();
        let window = WindowID::new("00000000-0000-4000-8000-000000000131");
        let space = SpaceID::new("00000000-0000-4000-8000-000000000132");
        let item = SidebarItemID::new("00000000-0000-4000-8000-000000000134");
        let active_item = SidebarItemID::new("00000000-0000-4000-8000-000000000135");
        let second = first.sibling_window(
            window.clone(),
            space.clone(),
            "https://closed.example/".into(),
            HostWindowId(1),
            Rc::new(RefCell::new(AttachmentState::Pending)),
        );
        let mut second = second;
        let profile = first.app.borrow().document.profiles().unwrap()[0]
            .id
            .clone();
        first
            .app
            .borrow_mut()
            .document
            .open_window(
                window.clone(),
                space.clone(),
                profile,
                PaneID::new("00000000-0000-4000-8000-000000000133"),
                item.clone(),
                "Closed Window",
                Some("https://closed.example/page".into()),
            )
            .unwrap();
        first
            .app
            .borrow_mut()
            .document
            .open_tab(
                &window,
                &space,
                PaneID::new("00000000-0000-4000-8000-000000000136"),
                active_item.clone(),
                Some("Active".into()),
                Some("https://closed.example/active".into()),
                true,
            )
            .unwrap();
        first.app.borrow_mut().open_windows = 2;
        first
            .app
            .borrow_mut()
            .document
            .close_tab(&window, &space, &active_item, true, 0.0)
            .unwrap();
        first
            .app
            .borrow_mut()
            .document
            .close_tab(&window, &space, &item, true, 0.0)
            .unwrap();
        assert_eq!(
            first
                .app
                .borrow_mut()
                .document
                .close_window(&window)
                .unwrap(),
            crab_state::CloseWindowOutcome::Closed
        );
        first.app.borrow_mut().open_windows = 0;

        handle_reopen(&mut second, false);
        assert_eq!(second.ui.window, window);
        assert_eq!(second.ui.space, space);
        assert_eq!(
            second
                .app
                .borrow()
                .document
                .active_item(&window)
                .unwrap()
                .id,
            active_item
        );
        assert_eq!(
            second
                .app
                .borrow()
                .document
                .tabs(&window, &space)
                .unwrap()
                .len(),
            2
        );
        assert_eq!(
            second.app.borrow().document.current_url(&window),
            Some("https://closed.example/active")
        );
        assert_eq!(second.app.borrow().open_windows, 1);
        assert!(!second.app.borrow().shutdown);
    }

    #[test]
    fn reopen_restores_archived_tabs_into_the_retained_last_window() {
        let mut state = initial_state();
        let window = state.ui.window.clone();
        let space = state.ui.space.clone();
        let item = state.active_id().unwrap();
        state
            .app
            .borrow_mut()
            .document
            .close_tab(&window, &space, &item, true, 0.0)
            .unwrap();
        assert!(!window_has_tabs(&state));
        state.app.borrow_mut().open_windows = 0;

        handle_reopen(&mut state, false);

        assert_eq!(state.ui.window, window);
        assert_eq!(state.ui.space, space);
        assert_eq!(
            state.app.borrow().document.active_item(&window).unwrap().id,
            item
        );
        assert_eq!(
            state
                .app
                .borrow()
                .document
                .tabs(&window, &space)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(state.app.borrow().open_windows, 1);
    }

    #[test]
    fn the_context_sidebar_yields_before_the_page_does() {
        // 44 + 154 + 296 = 494 of chrome; 1,280 leaves 786 for the page.
        assert!(context_visible(1_280.0, CONTEXT_WIDTH, false, false));
        // The budget is 494 + 600 = 1,094, so the sidebar goes just under it.
        assert!(context_visible(1_100.0, CONTEXT_WIDTH, false, false));
        assert!(!context_visible(1_090.0, CONTEXT_WIDTH, false, false));
    }

    #[test]
    fn the_agent_column_yields_before_the_page_does() {
        assert!(chat_visible(1_094.0, CONTEXT_WIDTH));
        assert!(!chat_visible(1_090.0, CONTEXT_WIDTH));
        // A forced context surface keeps its column and drops chat instead.
        assert!(!chat_visible(900.0, CONTEXT_WIDTH));
        assert!(chat_visible(1_280.0, CONTEXT_WIDTH));
        // With the context column hidden, chat has more room.
        assert!(chat_visible(1_000.0, 0.0));
        assert!(!chat_visible(900.0, 0.0));
    }

    #[test]
    fn quietly_reading_statuses_keep_the_line_empty() {
        assert!(quiet_status("Ready"));
        assert!(quiet_status("Loading"));
        assert!(!quiet_status("Starting browser"));
        assert!(!quiet_status("Bookmark saved"));
        assert!(!quiet_status("ERR_FAILED"));
    }

    #[test]
    fn a_person_collapse_wins_but_a_sidebar_surface_reveals_it() {
        assert!(!context_visible(1_600.0, CONTEXT_WIDTH, true, false));
        assert!(context_visible(1_600.0, CONTEXT_WIDTH, true, true));
        assert!(context_visible(900.0, CONTEXT_WIDTH, false, true));
    }

    #[test]
    fn resolving_an_expired_approval_drops_it_and_explains_why() {
        let mut state = initial_state();
        state
            .ui
            .approvals
            .push(crab_agent::endpoint::ApprovalRequest {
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
        assert!(state.ui.approvals.is_empty());
        assert!(state.ui.notice.contains("expired"), "{}", state.ui.notice);
    }

    #[test]
    fn approvals_are_visible_and_resolved_only_in_their_own_window() {
        let mut first = initial_state();
        profiles::configure_product(&mut first, false, true).unwrap();
        let second_window = WindowID::new("00000000-0000-4000-8000-000000000121");
        let second_space = SpaceID::new("00000000-0000-4000-8000-000000000122");
        let second = first.sibling_window(
            second_window,
            second_space,
            "https://second.example/".into(),
            HostWindowId(1),
            Rc::new(RefCell::new(AttachmentState::Pending)),
        );
        let mut second = second;
        let support = std::env::temp_dir().join(format!(
            "crab-approval-isolation-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&support).unwrap();
        agent::configure(&mut first, &support, config::AgentMode::ReadOnly).unwrap();

        let request = |id| crab_agent::endpoint::ApprovalRequest {
            id,
            tool: "click".into(),
            capability: "act:page".into(),
            origin: Some("https://example.test".into()),
            title: None,
            reason: "Confirm this action.".into(),
            created_at: "2026-11-18T00:00:00Z".into(),
            expires_in_seconds: 120,
        };
        first.ui.approvals.push(request(71));
        assert!(approvals::pending(&first));
        assert!(!approvals::pending(&second));

        second.ui.approvals.push(request(72));
        approvals::resolve(&mut first, crab_agent::endpoint::ApprovalDecision::Deny);
        assert!(!first.ui.approvals.iter().any(|approval| approval.id == 71));
        assert!(second.ui.approvals.iter().any(|approval| approval.id == 72));

        first.ui.approvals.push(request(73));
        approvals::resolve(
            &mut first,
            crab_agent::endpoint::ApprovalDecision::AllowOnce,
        );
        assert!(!first.ui.approvals.iter().any(|approval| approval.id == 73));
        assert!(second.ui.approvals.iter().any(|approval| approval.id == 72));
        assert!(approvals::pending(&second));

        agent::stop(&mut first);
        std::fs::remove_dir_all(support).unwrap();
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
        assert!(state.app.borrow_mut().agent.is_none());
        assert!(!root.join("rust-agent-read.json").exists());
        agent::resume(&mut state);
        assert!(state.app.borrow_mut().agent.is_some());
        assert!(root.join("rust-agent-read.json").exists());
        agent::end_session(&mut state);
        assert!(state.app.borrow_mut().agent.is_none());
        assert!(state.app.borrow_mut().agent_mode.is_none());
        assert!(state.app.borrow_mut().agent_support.is_none());
        assert!(!root.join("rust-agent-read.json").exists());
        agent::resume(&mut state);
        assert!(
            state.app.borrow_mut().agent.is_none(),
            "End must not be undone by Resume"
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_stale_discovery_from_a_crash_is_replaced() {
        let mut state = initial_state();
        profiles::configure_product(&mut state, false, true).unwrap();
        let root = std::env::temp_dir().join(format!(
            "crab-agent-stale-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&root).unwrap();
        let dead = root.join("run-dead").join("read.sock");
        std::fs::write(
            root.join("rust-agent-read.json"),
            serde_json::json!({"socket": dead.display().to_string()}).to_string(),
        )
        .unwrap();
        agent::configure(&mut state, &root, config::AgentMode::ReadOnly).unwrap();
        assert!(state.app.borrow().agent.is_some());
        let discovery = std::fs::read_to_string(root.join("rust-agent-read.json")).unwrap();
        assert!(discovery.contains("read.sock"));
        assert!(!discovery.contains("run-dead"));
        agent::end_session(&mut state);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_failed_endpoint_start_leaves_no_paused_state() {
        let mut state = initial_state();
        profiles::configure_product(&mut state, false, true).unwrap();
        let root = std::env::temp_dir().join(format!(
            "crab-agent-fail-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&root).unwrap();
        // A directory where the discovery file belongs is not ours to clear.
        std::fs::create_dir(root.join("rust-agent-read.json")).unwrap();
        assert!(agent::configure(&mut state, &root, config::AgentMode::ReadOnly).is_err());
        assert!(state.app.borrow().agent.is_none());
        assert!(state.app.borrow().agent_support.is_none());
        assert!(state.app.borrow().agent_mode.is_none());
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
                .app
                .borrow_mut()
                .document
                .tabs(&state.ui.window, &work_space)
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            state
                .app
                .borrow_mut()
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
    fn closing_a_tab_drops_its_off_screen_surface() {
        let mut state = initial_state();
        let item = state.active_id().unwrap();
        state.ui.browsers.insert(item.clone(), BrowserId(9));
        state
            .ui
            .osr_surfaces
            .insert(item.clone(), osr_surface::OsrSurface::new());
        state.ui.osr_viewports.insert(
            item.clone(),
            crab_cef::OsrViewport::new(400, 300, 2.0).unwrap(),
        );
        state.ui.osr_focus = Some(item.clone());
        commit_closed_tab(&mut state, &item);
        assert!(!state.ui.osr_surfaces.contains_key(&item));
        assert!(!state.ui.osr_viewports.contains_key(&item));
        assert_eq!(state.ui.osr_focus, None);
    }

    #[test]
    fn parking_the_page_clears_an_off_screen_surface() {
        let mut state = initial_state();
        let item = state.active_id().unwrap();
        let mut surface = osr_surface::OsrSurface::new();
        surface
            .push(crab_cef::OsrFrame::from_bgra(1, 1, &[1, 2, 3, 4]).unwrap())
            .unwrap();
        assert!(surface.has_frame());
        state.ui.osr_surfaces.insert(item.clone(), surface);

        page_surface::park(&state);

        assert!(!state.ui.osr_surfaces[&item].has_frame());
    }

    #[test]
    fn command_shift_t_restores_archive_in_its_profile_space_and_plain_command_t_stays_new_tab() {
        let mut state = initial_state();
        let mut tx = Tx::default();
        profiles::configure(&mut state).unwrap();
        let personal_space = state.ui.space.clone();
        profiles::add_profile(&mut state, "Work", &mut tx).unwrap();
        let work_space = state.ui.space.clone();
        let first = state.active_id().unwrap();
        let second = SidebarItemID::new("tab-work-second");
        let work_profile = state
            .app
            .borrow()
            .document
            .workspace()
            .window(&state.ui.window)
            .unwrap()
            .space(&work_space)
            .unwrap()
            .profile_id
            .clone();
        state
            .app
            .borrow_mut()
            .document
            .open_tab(
                &state.ui.window,
                &work_space,
                PaneID::new("pane-work-second"),
                second.clone(),
                Some("Second".into()),
                Some("https://second.example/".into()),
                true,
            )
            .unwrap();
        commit_closed_tab(&mut state, &second);
        commit_closed_tab(&mut state, &first);
        let remote_window = WindowID::new("window-work-remote");
        let remote_space = SpaceID::new("space-work-remote");
        let remote_pane = PaneID::new("pane-work-remote");
        let remote_tab = SidebarItemID::new("tab-work-remote");
        state
            .app
            .borrow_mut()
            .document
            .open_window(
                remote_window.clone(),
                remote_space.clone(),
                work_profile,
                remote_pane,
                remote_tab.clone(),
                "Work window",
                Some("https://remote.example/".into()),
            )
            .unwrap();
        commit_closed_tab(&mut state, &remote_tab);
        {
            let app = state.app.borrow();
            let value = app.document.to_value().unwrap();
            let archived_profile = value["document"]["archive"]
                .as_array()
                .unwrap()
                .last()
                .unwrap()["profileID"]["rawValue"]
                .as_str()
                .unwrap();
            let work_profile = app
                .document
                .workspace()
                .window(&state.ui.window)
                .unwrap()
                .space(&work_space)
                .unwrap()
                .profile_id
                .as_str();
            assert_eq!(archived_profile, work_profile);
        }
        state.ui.space = personal_space.clone();
        state
            .app
            .borrow_mut()
            .document
            .select_space(&state.ui.window, &personal_space)
            .unwrap();

        let reopen = KeyEvent {
            key: Key::Command('t'),
            mods: rune::Mods {
                cmd: true,
                shift: true,
                ..Default::default()
            },
        };
        assert!(key(&mut state, &reopen, &mut tx));
        {
            let app = state.app.borrow();
            let window = app.document.workspace().window(&remote_window).unwrap();
            assert_eq!(
                window.active_space_id_for_selection(),
                Some(&remote_space),
                "restore must activate the originating window and space"
            );
            assert_eq!(
                app.document.active_item(&remote_window).unwrap().id,
                remote_tab
            );
            assert_eq!(
                app.document
                    .tabs(&remote_window, &remote_space)
                    .unwrap()
                    .len(),
                1,
            );
            assert_eq!(
                app.document.to_value().unwrap()["document"]["archive"]
                    .as_array()
                    .unwrap()
                    .len(),
                2
            );
        }

        assert!(key(&mut state, &reopen, &mut tx));
        {
            let app = state.app.borrow();
            assert_eq!(
                app.document.active_item(&state.ui.window).unwrap().id,
                first
            );
            assert_eq!(
                app.document
                    .tabs(&state.ui.window, &work_space)
                    .unwrap()
                    .len(),
                1
            );
            assert_eq!(
                app.document.to_value().unwrap()["document"]["archive"]
                    .as_array()
                    .unwrap()
                    .len(),
                1
            );
        }
        assert_eq!(state.ui.space, work_space);

        assert!(key(&mut state, &reopen, &mut tx));
        {
            let app = state.app.borrow();
            assert_eq!(
                app.document.active_item(&state.ui.window).unwrap().id,
                second
            );
            assert!(
                app.document.to_value().unwrap()["document"]["archive"]
                    .as_array()
                    .unwrap()
                    .is_empty()
            );
        }

        let before = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap()
            .len();
        let new_tab = KeyEvent {
            key: Key::Command('t'),
            mods: rune::Mods {
                cmd: true,
                ..Default::default()
            },
        };
        assert!(key(&mut state, &new_tab, &mut tx));
        assert_eq!(
            state
                .app
                .borrow()
                .document
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .len(),
            before + 1
        );
    }

    #[test]
    fn command_shift_t_empty_archive_is_a_noticed_noop() {
        let mut state = initial_state();
        profiles::configure(&mut state).unwrap();
        let event = KeyEvent {
            key: Key::Command('t'),
            mods: rune::Mods {
                cmd: true,
                shift: true,
                ..Default::default()
            },
        };
        let before = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap()
            .len();
        assert!(key(&mut state, &event, &mut Tx::default()));
        assert_eq!(state.ui.notice, "No recently closed tabs.");
        assert_eq!(
            state
                .app
                .borrow()
                .document
                .tabs(&state.ui.window, &state.ui.space)
                .unwrap()
                .len(),
            before
        );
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
        assert_eq!(
            state.app.borrow_mut().document.workspace().profiles.len(),
            2
        );
    }

    #[test]
    fn bookmark_toggle_saves_and_removes_for_the_active_profile() {
        let mut state = initial_state();
        state.app.borrow_mut().initial_url = "https://example.test/".into();
        profiles::configure(&mut state).unwrap();
        state
            .ui
            .observed_titles
            .insert(state.active_id().unwrap(), "Example".into());
        toggle_bookmark(&mut state);
        assert_eq!(state.app.borrow_mut().bookmarks.len(), 1);
        let saved = state.app.borrow_mut().bookmarks.entries()[0].clone();
        assert_eq!(saved.url, "https://example.test/");
        assert_eq!(saved.title, "Example");
        let profile_id = state.app.borrow_mut().document.workspace().profiles[0]["id"]["rawValue"]
            .as_str()
            .unwrap()
            .to_owned();
        assert_eq!(saved.profile_id.unwrap().as_str(), profile_id);

        toggle_bookmark(&mut state);
        assert!(state.app.borrow_mut().bookmarks.is_empty());
        assert_eq!(state.ui.notice, "Bookmark removed");
    }

    #[test]
    fn address_submission_preserves_supported_urls_and_refuses_executable_schemes() {
        assert_eq!(
            submitted_url(
                " https://example.com/path ",
                &Settings::default().search_template
            ),
            Ok("https://example.com/path".into())
        );
        assert_eq!(
            submitted_url("example.com", &Settings::default().search_template),
            Ok("https://example.com/".into())
        );
        assert_eq!(
            submitted_url("rust browser", "https://search.example/?q=%s"),
            Ok("https://search.example/?q=rust%20browser".into())
        );
        let template = Settings::default().search_template;
        assert!(submitted_url("javascript:alert(1)", &template).is_err());
        assert!(submitted_url("data:text/html,hello", &template).is_err());
        assert!(submitted_url(" ", &template).is_err());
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
            .app
            .borrow_mut()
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
        let app = state.app.borrow();
        let item = app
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
            .app
            .borrow_mut()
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

    #[test]
    fn osr_device_scale_clamps_and_has_a_safe_fallback() {
        assert_eq!(osr_device_scale(Some(2.0)), 2.0);
        assert_eq!(osr_device_scale(Some(0.5)), 0.5);
        assert_eq!(osr_device_scale(Some(500.0)), 4.0);
        assert_eq!(osr_device_scale(Some(0.0)), 0.1);
        assert_eq!(osr_device_scale(Some(f64::NAN)), 1.0);
        assert_eq!(osr_device_scale(None), 1.0);
    }
}
