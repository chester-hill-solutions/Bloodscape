//! First Swift-free Rune browser consumer. The workspace is the domain owner;
//! this module keeps only presentation edits and native browser resources.
#[path = "rust_browser/agent.rs"]
mod agent;
#[path = "rust_browser/agent_journey.rs"]
mod agent_journey;
#[path = "rust_browser/auth_flows.rs"]
mod auth_flows;
#[path = "rust_browser/dialogs.rs"]
mod dialogs;
#[path = "rust_browser/find_ui.rs"]
mod find_ui;
mod harbour;
#[path = "rust_browser/lifecycle.rs"]
mod lifecycle;
#[path = "rust_browser/native_flows.rs"]
mod native_flows;
#[path = "rust_browser/persistence.rs"]
mod persistence;
#[path = "rust_browser/profiles.rs"]
mod profiles;
use lifecycle::CloseFlow;

use crab_cef::runtime::{
    BrowserId, CefPaths, CefRuntime, PendingPageDialog, Rect, SafeStoragePolicy,
};
use crab_state::{EngineProfileID, PaneID, SidebarItemID, SpaceID, WindowID, WorkspaceDocument};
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

struct State {
    document: WorkspaceDocument,
    persistence: Option<persistence::Persistence>,
    agent: Option<crab_agent::endpoint::ReadEndpoint>,
    agent_mode: bool,
    agent_clients: usize,
    journey: agent::JourneyState,
    find: find_ui::FindState,
    native_flows: native_flows::NativeFlows,
    auth_flows: auth_flows::AuthFlows,
    profile_ui: profiles::ProfileUi,
    window: WindowID,
    space: SpaceID,
    next_id: u64,
    engine: Engine,
    attached: Attachment,
    browsers: BTreeMap<SidebarItemID, BrowserId>,
    address: TextEdit,
    draft: TextEdit,
    viewport: Rect,
    initial_url: String,
    close_flow: CloseFlow,
    shell: Rc<RefCell<Option<rune::WindowHandle>>>,
    pending_dialogs: Vec<PendingPageDialog>,
    review: Option<dialogs::Review>,
    dialog_prompt: TextEdit,
    last_chrome_edit: dialogs::ReturnFocus,
    shutdown: bool,
    loading: bool,
    can_back: bool,
    can_forward: bool,
    chrome_focused: bool,
    notice: String,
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
        let mut address = TextEdit::default();
        address.replace_text(url.clone());
        Self {
            document,
            persistence: None,
            agent: None,
            agent_mode: false,
            agent_clients: 0,
            journey: agent::JourneyState::default(),
            find: find_ui::FindState::default(),
            native_flows: native_flows::NativeFlows::default(),
            auth_flows: auth_flows::AuthFlows::default(),
            profile_ui: profiles::ProfileUi::default(),
            window,
            space,
            next_id: 6,
            engine,
            attached,
            browsers: BTreeMap::new(),
            address,
            draft: TextEdit::default(),
            viewport: Rect {
                x: 220.0,
                y: 74.0,
                width: 772.0,
                height: 786.0,
            },
            initial_url: url,
            close_flow: CloseFlow::default(),
            shell: Rc::new(RefCell::new(None)),
            pending_dialogs: Vec::new(),
            review: None,
            dialog_prompt: TextEdit::default(),
            last_chrome_edit: dialogs::ReturnFocus::Page,
            shutdown: false,
            loading: true,
            can_back: false,
            can_forward: false,
            chrome_focused: false,
            notice: String::new(),
        }
    }

    fn active_id(&self) -> Option<SidebarItemID> {
        self.document
            .active_item(&self.window)
            .map(|item| item.id.clone())
    }

    fn active_browser(&self) -> Option<BrowserId> {
        self.active_id()
            .and_then(|id| self.browsers.get(&id).copied())
    }

    fn sync_browsers(&mut self) -> bool {
        if !matches!(*self.attached.borrow(), AttachmentState::Ready)
            || self.close_flow.window_closing()
        {
            return false;
        }
        let tabs = self
            .document
            .tabs(&self.window, &self.space)
            .unwrap_or_default();
        let active = self.active_browser();
        let engine = self.engine.clone();
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        if !runtime.context_ready() {
            return false;
        }
        let mut changed = false;
        // Retain native resources for other spaces, but never leave them visible.
        for browser in self
            .browsers
            .values()
            .copied()
            .filter(|id| Some(*id) != active)
        {
            if let Err(error) = runtime.set_visible(browser, false) {
                self.notice = error.to_string();
            }
        }
        for tab in tabs {
            let profile = match profiles::spec_for_item(self, &tab.id) {
                Ok(profile) => profile,
                Err(error) => {
                    self.notice = error;
                    continue;
                }
            };
            let id = if let Some(id) = self.browsers.get(&tab.id) {
                if runtime.browser_profile(*id).ok().as_ref() != Some(&profile) {
                    self.notice = "This tab's profile no longer matches its browser.".into();
                    let _ = runtime.set_visible(*id, false);
                    continue;
                }
                *id
            } else {
                match runtime.create_browser_in_profile(
                    &profile,
                    self.viewport,
                    tab.url.as_deref().unwrap_or("about:blank"),
                ) {
                    Ok(id) => {
                        eprintln!(
                            "RUST_BROWSER_CREATED item={} browser={id:?} profile={}",
                            tab.id.as_str(),
                            profile.id.as_str()
                        );
                        self.browsers.insert(tab.id.clone(), id);
                        self.notice.clear();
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
                        changed |= self.notice != message;
                        self.notice = message;
                        continue;
                    }
                }
            };
            if let Err(error) =
                runtime.set_visible(id, tab.is_active && !auth_flows::review_open(self))
            {
                let message = error.to_string();
                changed |= self.notice != message;
                self.notice = message;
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

fn window_has_tabs(state: &State) -> bool {
    state
        .document
        .workspace()
        .window(&state.window)
        .is_some_and(|window| {
            window.spaces.iter().any(|space| {
                state
                    .document
                    .tabs(&state.window, &space.id)
                    .is_some_and(|tabs| !tabs.is_empty())
            })
        })
}

fn request_close(state: &mut State, tx: &mut Tx) {
    auth_flows::cancel_review(state, tx);
    if native_flows::guard_close(state, native_flows::CloseIntent::Window, tx) {
        return;
    }
    request_close_confirmed(state, tx);
}

fn request_close_confirmed(state: &mut State, tx: &mut Tx) {
    if !state.close_flow.window_closing() {
        if !persistence::flush(state) {
            tx.wake_after(Duration::from_millis(1));
            return;
        }
        let active = state.active_id();
        let mut items = state
            .document
            .workspace()
            .window(&state.window)
            .map(|window| {
                window
                    .spaces
                    .iter()
                    .flat_map(|space| {
                        state
                            .document
                            .tabs(&state.window, &space.id)
                            .unwrap_or_default()
                    })
                    .collect::<Vec<_>>()
            })
            .unwrap_or_default();
        // The whole window closes, including concealed profile spaces.
        items.sort_by_key(|tab| Some(&tab.id) != active.as_ref());
        state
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
    if let Some(window) = state.shell.borrow().as_ref() {
        window.show();
    }
}

fn commit_closed_tab(state: &mut State, item: &SidebarItemID) {
    let active_closed = state.active_id().as_ref() == Some(item);
    state.browsers.remove(item);
    state.close_flow.closed(item);
    if let Some((window, space)) = state
        .document
        .workspace()
        .item_location(item)
        .map(|(window, space)| (window.clone(), space.clone()))
    {
        if let Err(error) = state.document.close_tab(&window, &space, item, false, 0.0) {
            state.notice = error.to_string();
        }
    }
    // The close queue can move to a peer while navigation is disabled. Keep
    // its address truthful without replacing an in-progress address draft.
    let current = state
        .document
        .current_url(&state.window)
        .unwrap_or("about:blank");
    if (active_closed || !state.address.focused) && state.address.text != current {
        state.address.replace_text(current);
    }
}

fn advance_close(state: &mut State) {
    while let Some(item) = state.close_flow.next() {
        let Some(id) = state.browsers.get(&item).copied() else {
            commit_closed_tab(state, &item);
            continue;
        };
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            if let Err(error) = runtime.close(id) {
                state.notice = error.to_string();
                state.close_flow.cancel(&item);
            }
        }
        break;
    }
}

fn select_tab(state: &mut State, item: SidebarItemID, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    if state.close_flow.window_closing() {
        return;
    }
    match state
        .document
        .select_item(&state.window, &state.space, &item)
    {
        Ok(_) => {
            state.address.replace_text(
                state
                    .document
                    .current_url(&state.window)
                    .unwrap_or("about:blank"),
            );
            state.address.focused = false;
            state.draft.focused = false;
            state.chrome_focused = false;
            tx.blur();
            state.sync_browsers();
            if let (Some(id), Some(runtime)) =
                (state.active_browser(), state.engine.borrow_mut().as_mut())
            {
                let _ = runtime.focus(id, true);
            }
        }
        Err(error) => state.notice = error.to_string(),
    }
    tx.wake_after(Duration::from_millis(1));
}

fn new_tab(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    if state.close_flow.window_closing() {
        return;
    }
    if state.next_id > 999_999_999_997 {
        state.notice = "Workspace ID sequence is exhausted".into();
        return;
    }
    let item = SidebarItemID::new(agent::new_id(state, "si", state.next_id));
    state.next_id += 1;
    let pane = PaneID::new(agent::new_id(state, "pn", state.next_id));
    state.next_id += 1;
    match state.document.open_tab(
        &state.window,
        &state.space,
        pane,
        item.clone(),
        Some(format!("Tab {}", state.browsers.len() + 1)),
        Some(state.initial_url.clone()),
        true,
    ) {
        Ok(()) => select_tab(state, item, tx),
        Err(error) => state.notice = error.to_string(),
    }
}

fn close_tab(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    if !state.close_flow.idle() {
        return;
    }
    let Some(item) = state.active_id() else {
        return;
    };
    if native_flows::guard_close(state, native_flows::CloseIntent::Tab(item.clone()), tx) {
        return;
    }
    close_tab_confirmed(state, &item, tx);
}

fn close_tab_confirmed(state: &mut State, item: &SidebarItemID, tx: &mut Tx) {
    if !state.close_flow.idle() {
        return;
    }
    if !state.close_flow.request_tab(item.clone()) {
        return;
    }
    let Some(id) = state.browsers.get(item).copied() else {
        commit_closed_tab(state, item);
        return;
    };
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        if let Err(error) = runtime.close(id) {
            state.notice = error.to_string();
            state.close_flow.cancel(item);
        }
    }
    tx.wake_after(Duration::from_millis(1));
}

fn submitted_url(input: &str) -> Result<String, &'static str> {
    let input = input.trim();
    if input.is_empty() {
        return Err("Enter an address.");
    }
    let resolved = crab_state::resolve_address(input).ok_or("Enter a valid address.")?;
    let scheme = resolved.url.split(':').next().unwrap_or("");
    if matches!(scheme, "http" | "https" | "file") || resolved.url == "about:blank" {
        Ok(resolved.url)
    } else {
        Err("This address type is unavailable in the preview.")
    }
}

fn navigate(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    let url = match submitted_url(&state.address.text) {
        Ok(url) => url,
        Err(error) => {
            state.notice = error.into();
            return;
        }
    };
    if state.close_flow.window_closing() {
        return;
    }
    if let Some(id) = state.active_browser() {
        if let Some(runtime) = state.engine.borrow_mut().as_mut() {
            match runtime.load_url(id, &url) {
                Ok(()) => {
                    state.notice.clear();
                    state.address.focused = false;
                    state.chrome_focused = false;
                    tx.blur();
                    let _ = runtime.focus(id, true);
                }
                Err(error) => state.notice = error.to_string(),
            }
        }
    }
    tx.wake_after(Duration::from_millis(1));
}

fn focus_location(state: &mut State, tx: &mut Tx) {
    if auth_flows::review_open(state) {
        return;
    }
    state.draft.focused = false;
    state.address.focused = true;
    state.address.set_selection(0, state.address.text.len());
    if let (Some(id), Some(runtime)) = (state.active_browser(), state.engine.borrow_mut().as_mut())
    {
        let _ = runtime.focus(id, false);
    }
    state.chrome_focused = true;
    tx.focus("rust-address", false);
}

fn key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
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
    if event.key == Key::Escape && dialogs::escape(state, tx) {
        return true;
    }
    if event.is_command('q') {
        request_close(state, tx);
        return true;
    }
    if state.close_flow.window_closing() {
        return false;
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
    if event.key == Key::Escape && state.address.focused {
        state.address.replace_text(
            state
                .document
                .current_url(&state.window)
                .unwrap_or("about:blank"),
        );
        state.address.focused = false;
        state.chrome_focused = false;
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
    use crab_cef::macos_application::{ApplicationCommand, take_application_command};
    let mut changed = false;
    if crab_cef::macos_application::take_quit_request() {
        request_close(state, tx);
    }
    while let Some(command) = take_application_command() {
        if state.close_flow.window_closing() {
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
            ApplicationCommand::Reload => {
                if let (Some(id), Some(runtime)) =
                    (state.active_browser(), state.engine.borrow_mut().as_mut())
                {
                    if let Err(error) = runtime.reload(id) {
                        state.notice = error.to_string();
                    }
                }
            }
        }
        changed = true;
    }
    if state.draft.focused {
        state.last_chrome_edit = dialogs::ReturnFocus::Draft;
    } else if state.address.focused {
        state.last_chrome_edit = dialogs::ReturnFocus::Address;
    }
    let engine = state.engine.clone();
    let (closed, cancelled, pending) = {
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return false;
        };
        if let Err(error) = runtime.pump() {
            state.notice = error.to_string();
        }
        let closed = state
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
                    state.close_flow.window_closing()
                        || profiles::spec_for_space(state, &state.space)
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
            .browsers
            .iter()
            .find_map(|(item, browser)| (*browser == id).then(|| item.clone()))
        {
            changed |= state.close_flow.cancel(&item);
        }
    }
    for item in closed {
        commit_closed_tab(state, &item);
        changed = true;
    }
    changed |= dialogs::refresh(state, pending, tx);
    advance_close(state);
    if !state.close_flow.window_closing() && state.close_flow.idle() && !window_has_tabs(state) {
        request_close(state, tx);
    }
    changed |= state.sync_browsers();
    changed |= profiles::poll(state, tx);
    changed |= persistence::poll(state, tx);
    changed |= find_ui::poll(state, tx);
    changed |= auth_flows::refresh(state, tx);
    changed |= native_flows::refresh(state, tx);
    if state.close_flow.window_closing() && state.close_flow.drained() {
        agent::stop(state);
    }
    let mut slot = engine.borrow_mut();
    let Some(runtime) = slot.as_mut() else {
        return false;
    };
    if state.close_flow.window_closing() {
        if !state.close_flow.drained() {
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
            Err(error) => state.notice = error.to_string(),
        }
        return true;
    }
    for (item, id) in &state.browsers {
        if let Ok(snapshot) = runtime.browser_state(*id) {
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
            changed |= state.loading != snapshot.loading
                || state.can_back != snapshot.can_go_back
                || state.can_forward != snapshot.can_go_forward;
            state.loading = snapshot.loading;
            state.can_back = snapshot.can_go_back;
            state.can_forward = snapshot.can_go_forward;
            if let Some(error) = snapshot.error {
                state.notice = error;
            }
        }
        // Native page clicks return focus from Rune edits to Chromium. Otherwise
        // a stale edit focus flag could steal it on the next scheduled pump.
        let native_page_focused = runtime.native_page_focused(id).ok().flatten() == Some(true);
        if native_page_focused {
            state.last_chrome_edit = dialogs::ReturnFocus::Page;
        }
        if native_page_focused && state.chrome_focused {
            state.address.focused = false;
            state.draft.focused = false;
            state.find.query.focused = false;
            find_ui::page_focused(state);
            tx.blur();
            changed = true;
        }
        let chrome_focused = state.address.focused
            || state.draft.focused
            || state.dialog_prompt.focused
            || state.find.query.focused
            || native_flows::review_open(state)
            || auth_flows::review_open(state);
        if chrome_focused && !state.chrome_focused {
            let _ = runtime.focus(id, false);
        }
        state.chrome_focused = chrome_focused;
    }
    let url = state
        .document
        .current_url(&state.window)
        .unwrap_or("about:blank");
    if !state.address.focused && state.address.text != url {
        state.address.replace_text(url);
        changed = true;
    }
    tx.wake_after(runtime.next_work_delay().min(Duration::from_millis(250)));
    drop(slot);
    changed |= agent::poll(state);
    changed
}

fn setup(state: &mut State, waker: rune::Waker) {
    if let Some(runtime) = state.engine.borrow_mut().as_mut() {
        runtime.set_waker(waker);
    }
}

fn view(state: &State, _: &mut Cx<State>) -> El {
    let p = harbour::palette();
    let available = matches!(*state.attached.borrow(), AttachmentState::Ready)
        && state.active_browser().is_some()
        && !state.close_flow.window_closing()
        && !auth_flows::review_open(state);
    let button = |key: &'static str, label: &'static str, width: f32, enabled: bool| {
        el().key(key)
            .role("button")
            .label(label)
            .focusable(true)
            .disabled(!enabled)
            .size(width, 34.0)
            .radius(5.0)
            .fill(p.control)
            .child(text(label).color(p.text))
    };
    let rail = col()
        .key("rust-rail")
        .w(56.0)
        .min_w(56.0)
        .h_full()
        .gap(8.0)
        .padding(6.0)
        .fill(p.rail)
        .child(el().h(50.0))
        .child(text("Crab").font(type_::TITLE).color(p.text))
        .child(text("Browse").color(p.blue))
        .child(el().h(0.0).grow(1.0))
        .child(
            button(
                "rust-close",
                "Close",
                44.0,
                !state.close_flow.window_closing(),
            )
            .on_press_tx(request_close),
        );
    let tabs = state
        .document
        .tabs(&state.window, &state.space)
        .unwrap_or_default()
        .into_iter()
        .map(|tab| {
            let item = tab.id.clone();
            let needs_response = state.browsers.get(&item).is_some_and(|browser| {
                state
                    .pending_dialogs
                    .iter()
                    .any(|request| request.browser_id == *browser)
                    || native_flows::needs_response(state, *browser)
                    || auth_flows::needs_response(state, *browser)
            });
            let label = if needs_response {
                format!("{} · Needs response", tab.title)
            } else {
                tab.title.clone()
            };
            el().key(format!("rust-tab-{}", item.as_str()))
                .role("tab")
                .label(label.clone())
                .focusable(true)
                .focus_selected(tab.is_active)
                .disabled(auth_flows::review_open(state))
                .w_full()
                .h(34.0)
                .radius(5.0)
                .fill(if tab.is_active { p.selected } else { p.control })
                .on_press_tx(move |state: &mut State, tx| select_tab(state, item.clone(), tx))
                .child(text(label).color(if tab.is_active { p.focus } else { p.text }))
        });
    let context = col()
        .key("rust-context")
        .w(164.0)
        .min_w(164.0)
        .h_full()
        .padding(8.0)
        .gap(6.0)
        .fill(p.sidebar)
        .child(profiles::bar(state))
        .child(
            text(
                state
                    .document
                    .workspace()
                    .window(&state.window)
                    .and_then(|window| window.active_space())
                    .map(|space| space.title.as_str())
                    .unwrap_or("Workspace"),
            )
            .color(p.text),
        )
        .child(
            col()
                .key("rust-tabs")
                .role("tablist")
                .w_full()
                .h(0.0)
                .grow(1.0)
                .min_h(0.0)
                .scroll(rune::ScrollSpec {
                    stick_bottom: false,
                })
                .children(tabs),
        )
        .child(
            button(
                "rust-new-tab",
                "+  New tab",
                140.0,
                !state.close_flow.window_closing() && !auth_flows::review_open(state),
            )
            .on_press_tx(new_tab),
        )
        .child(
            button(
                "rust-close-tab",
                "Close tab",
                140.0,
                state.close_flow.idle() && !auth_flows::review_open(state),
            )
            .on_press_tx(close_tab),
        )
        .child(
            text(persistence::status(state))
                .key("rust-save-status")
                .role("status")
                .w_full()
                .wrap()
                .color(p.secondary),
        )
        .child(
            button(
                "rust-save-retry",
                "Retry save",
                140.0,
                state
                    .persistence
                    .as_ref()
                    .is_some_and(|p| p.error.is_some()),
            )
            .on_press_tx(persistence::retry),
        );
    let address = text_input(&state.address, type_::BODY)
        .key("rust-address")
        .label("Address")
        .disabled(!available)
        .single_line()
        .w(0.0)
        .grow(1.0)
        .min_w(0.0)
        .h(34.0)
        .padding(8.0)
        .radius(5.0)
        .fill(p.control)
        .placeholder("Enter a URL", p.secondary)
        .on_edit(|s: &mut State| &mut s.address)
        .on_submit(navigate)
        .on_input_key(key);
    let toolbar = row()
        .key("rust-toolbar")
        .w_full()
        .min_w(0.0)
        .h(48.0)
        .gap(6.0)
        .center_y()
        .fill(p.control)
        .child(
            button("rust-back", "Back", 52.0, state.can_back && available).on_press(
                |s: &mut State| {
                    if let (Some(id), Some(runtime)) =
                        (s.active_browser(), s.engine.borrow_mut().as_mut())
                    {
                        let _ = runtime.back(id);
                    }
                },
            ),
        )
        .child(
            button(
                "rust-forward",
                "Forward",
                70.0,
                state.can_forward && available,
            )
            .on_press(|s: &mut State| {
                if let (Some(id), Some(runtime)) =
                    (s.active_browser(), s.engine.borrow_mut().as_mut())
                {
                    let _ = runtime.forward(id);
                }
            }),
        )
        .child(
            button("rust-reload", "Reload", 62.0, available).on_press(|s: &mut State| {
                if let (Some(id), Some(runtime)) =
                    (s.active_browser(), s.engine.borrow_mut().as_mut())
                {
                    let _ = runtime.reload(id);
                }
            }),
        )
        .child(address)
        .child(button("rust-snip", "⌁  Snip", 78.0, false));
    let status = if state.close_flow.window_closing() {
        if state.pending_dialogs.is_empty() {
            "Closing".to_owned()
        } else {
            "Close waiting for a page response".to_owned()
        }
    } else if auth_flows::review_open(state) {
        "Review sign-in".to_owned()
    } else if let AttachmentState::Failed(error) = &*state.attached.borrow() {
        format!("Browser unavailable · {error}")
    } else if !state.notice.is_empty() {
        state.notice.clone()
    } else if profiles::is_private_active(state) && state.active_id().is_none() {
        "Private session ended · Open a new tab to start again".to_owned()
    } else if !available {
        "Starting browser".to_owned()
    } else if state.loading {
        "Loading".to_owned()
    } else {
        "Ready".to_owned()
    };
    let page = col()
        .key("rust-page")
        .w(0.0)
        .grow(1.0)
        .min_w(0.0)
        .h_full()
        .fill(p.page)
        .child(toolbar)
        .child(find_ui::view(state))
        .child(
            text(status)
                .key("rust-status")
                .role("status")
                .h(26.0)
                .color(p.secondary),
        )
        .child(
            el().key("rust-native-page")
                .w_full()
                .h(0.0)
                .grow(1.0)
                .on_layout(|s: &mut State, r| {
                    s.viewport = Rect {
                        x: r[0] as f64,
                        y: r[1] as f64,
                        width: r[2] as f64,
                        height: r[3] as f64,
                    };
                    if let Some(runtime) = s.engine.borrow_mut().as_mut() {
                        for id in s.browsers.values() {
                            let _ = runtime.resize(*id, s.viewport);
                        }
                    }
                }),
        );
    let draft = text_input(&state.draft, type_::BODY)
        .key("rust-draft")
        .label("Message draft")
        .disabled(auth_flows::review_open(state))
        .w_full()
        .h(104.0)
        .padding(8.0)
        .radius(6.0)
        .fill(p.control)
        .placeholder("Write a message…", p.secondary)
        .on_edit(|s: &mut State| &mut s.draft);
    let chat = col()
        .key("rust-chat")
        .w(288.0)
        .min_w(288.0)
        .h_full()
        .padding(12.0)
        .gap(10.0)
        .fill(p.page)
        .child(text("Codex").font(type_::TITLE).color(p.text))
        .child(text(agent::status(state)).role("status").color(p.secondary))
        .child(
            text("Your draft is kept for this session.")
                .w_full()
                .wrap()
                .color(p.secondary),
        )
        .child(el().h(1.0).w_full().fill(p.line))
        .child(draft)
        .child(button("rust-send", "Send", 80.0, false))
        .child(auth_flows::panel(state))
        .child(native_flows::panel(state))
        .child(
            if native_flows::review_open(state) || auth_flows::review_open(state) {
                el().h(0.0)
            } else {
                dialogs::panel(state)
            },
        );
    row()
        .key("rust-harbour")
        .w_full()
        .h_full()
        .gap(0.0)
        .fill(p.page)
        .child(rail)
        .child(context)
        .child(page)
        .child(chat)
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
    let startup = std::time::Instant::now();
    eprintln!("RUST_BROWSER_MAIN_START pid={}", std::process::id());
    let executable = std::env::current_exe()?;
    let contents = executable
        .parent()
        .and_then(|p| p.parent())
        .ok_or("missing app Contents")?;
    let framework = std::env::var_os("CRAB_RUST_CEF_FRAMEWORK")
        .map(PathBuf::from)
        .unwrap_or_else(|| contents.join("Frameworks/Chromium Embedded Framework.framework"));
    let helper = std::env::var_os("CRAB_RUST_CEF_HELPER")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            contents
                .join("Frameworks/CrabRustBrowser Helper.app/Contents/MacOS/CrabRustBrowser Helper")
        });
    let support = PathBuf::from(
        std::env::var_os("CRAB_RUST_SUPPORT").ok_or("missing disposable support path")?,
    );
    let cache = support.join("cef-cache");
    std::fs::create_dir_all(&cache)?;
    let url = std::env::var("CRAB_RUST_URL").unwrap_or_else(|_| "about:blank".into());
    // Refuse unsupported/corrupt or concurrently owned storage before starting CEF.
    let engine = Rc::new(RefCell::new(None));
    let attached = Rc::new(RefCell::new(AttachmentState::Pending));
    let mut startup_state = State::new(engine.clone(), attached.clone(), url.clone());
    let profile_preview = std::env::var("CRAB_RUST_PROFILE_PREVIEW").as_deref() == Ok("1");
    let private_preview = std::env::var("CRAB_RUST_PRIVATE_PROFILE_PREVIEW").as_deref() == Ok("1");
    if private_preview && !profile_preview {
        return Err("Private preview requires the dedicated profile preview.".into());
    }
    if profile_preview
        && (std::env::var("CRAB_RUST_AGENT_READ").as_deref() == Ok("1")
            || std::env::var("CRAB_RUST_AGENT_JOURNEY").as_deref() == Ok("1"))
    {
        return Err("Select either the dedicated profile or agent preview.".into());
    }
    if std::env::var("CRAB_RUST_AGENT_READ").as_deref() == Ok("1")
        || std::env::var("CRAB_RUST_AGENT_JOURNEY").as_deref() == Ok("1")
    {
        agent::configure(&mut startup_state, &support)?;
    } else {
        if profile_preview {
            if private_preview {
                profiles::configure_private(&mut startup_state)?;
            } else {
                profiles::configure(&mut startup_state)?;
            }
        }
        let store = crab_state::WorkspaceFileStore::acquire(support.join("workspace-v7.json"))?;
        let restored = store.load()?;
        persistence::attach(&mut startup_state, store, restored)?;
    }
    crab_cef::macos_application::install_cef_application()?;
    let runtime = CefRuntime::initialize(CefPaths {
        resources: framework.join("Resources"),
        framework,
        helper,
        cache,
        safe_storage: SafeStoragePolicy::DisposableMockKeychain,
    })?;
    eprintln!(
        "RUST_BROWSER_CEF_READY elapsed_ms={}",
        startup.elapsed().as_millis()
    );
    *engine.borrow_mut() = Some(runtime);
    let mut spec = AppSpec::new(
        "CrabScape · Rust preview",
        (1280.0, 860.0),
        initial_state,
        view,
    );
    spec.min_size = Some((960.0, 640.0));
    spec.poll = Some(poll);
    spec.setup = Some(setup);
    spec.on_key = Some(key);
    let window_engine = engine.clone();
    let shell = Rc::new(RefCell::new(None));
    let init_shell = shell.clone();
    let app = App::new(spec)
        .init(move || {
            startup_state.shell = init_shell;
            startup_state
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
    fn closed_tab_is_removed_from_its_actual_profile_space() {
        let mut state = initial_state();
        profiles::configure(&mut state).unwrap();
        let spaces = state
            .document
            .workspace()
            .window(&state.window)
            .unwrap()
            .spaces
            .clone();
        let current = state.active_id().unwrap();
        let peer = state.document.tabs(&state.window, &spaces[1].id).unwrap()[0]
            .id
            .clone();
        state.browsers.insert(peer.clone(), BrowserId(9));
        commit_closed_tab(&mut state, &peer);
        assert!(
            state
                .document
                .tabs(&state.window, &spaces[1].id)
                .unwrap()
                .is_empty()
        );
        assert_eq!(state.active_id(), Some(current));
        assert_eq!(state.space, spaces[0].id);
        assert!(
            window_has_tabs(&state),
            "closing one profile's last tab must retain peers"
        );
        assert!(!state.browsers.contains_key(&peer));
    }

    #[test]
    fn window_quit_drains_tabs_from_every_profile_space() {
        let mut state = initial_state();
        profiles::configure(&mut state).unwrap();
        let mut tx = Tx::default();
        request_close_confirmed(&mut state, &mut tx);
        assert!(state.close_flow.drained());
        assert!(!window_has_tabs(&state));
        assert!(
            state.notice.is_empty(),
            "off-space close must not produce a space mismatch"
        );
        assert_eq!(state.document.workspace().profiles.len(), 2);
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
}
