//! Isolated Rune + CEF validation shell for native browser behavior.
use rune::{App, AppSpec, Chrome, Cx, El, Key, KeyEvent, TextEdit, Tx, col, el, row, text, text_input};
use rune::tok::{self, type_};
use std::ffi::CString;
use serde_json::Value;

unsafe extern "C" {
    fn crab_install_cef_application();
    fn crab_cef_application_is_preserved() -> i32;
}

#[cfg(feature = "cef")]
unsafe extern "C" {
    fn crab_cef_start() -> i32;
    fn crab_cef_attach(owner_id: i32, root: *mut std::ffi::c_void) -> i32;
    fn crab_cef_request_close(owner_id: i32);
    fn crab_cef_test_native_close(owner_id: i32);
    fn crab_cef_lifecycle_state(owner_id: i32) -> i32;
    fn crab_cef_quit_audit() -> u32;
    fn crab_cef_close_left(owner_id: i32);
    fn crab_cef_toggle_hide_left(owner_id: i32);
    fn crab_cef_reload_left(owner_id: i32);
    fn crab_cef_pending_mask(owner_id: i32) -> u32;
    fn crab_cef_review_left(owner_id: i32);
    fn crab_cef_review_right(owner_id: i32);
    fn crab_cef_navigation_state(owner_id: i32, buffer: *mut u8, capacity: usize) -> usize;
    fn crab_cef_tabs_state(owner_id: i32, buffer: *mut u8, capacity: usize) -> usize;
    fn crab_cef_new_tab(owner_id: i32) -> i32;
    fn crab_cef_select_tab(owner_id: i32, tab_id: i32) -> i32;
    fn crab_cef_close_active_tab(owner_id: i32);
    fn crab_cef_select_pane(owner_id: i32, index: i32);
    fn crab_cef_navigate(owner_id: i32, url: *const std::ffi::c_char) -> i32;
    fn crab_cef_navigation_action(owner_id: i32, action: i32);
    fn crab_cef_take_native_page_focus(owner_id: i32) -> i32;
    fn crab_cef_focus_chrome(owner_id: i32) -> i32;
    fn crab_cef_reserve_window() -> i32;
    fn crab_cef_request_quit();
    fn crab_cef_global_lifecycle_state() -> i32;
    fn crab_cef_windows_state(buffer: *mut u8, capacity: usize) -> usize;
    fn crab_cef_focus_window(owner_id: i32) -> i32;
}

#[derive(Default)]
struct State {
    owner_id: i32,
    presses: u32,
    closing: bool,
    pending_mask: u32,
    address: TextEdit,
    current_url: String,
    active_slot: String,
    loading: bool,
    can_go_back: bool,
    can_go_forward: bool,
    available: bool,
    waiting_for_url: bool,
    navigation_error: String,
    native_error: String,
    native_notice: String,
    last_address_focused: bool,
    chrome_focus_latched: bool,
    tabs_requested: bool,
    windows_requested: bool,
    tabs: TabsSnapshot,
    windows: WindowsSnapshot,
    address_tab_id: Option<i32>,
    close_requested: bool,
    local_close_observed: bool,
    local_close_applied: bool,
    global_quit_applied: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct TabSummary {
    id: i32,
    title: String,
    selected: bool,
    pending_count: i32,
    closing: bool,
    browser_ids: Vec<i32>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct TabsSnapshot {
    enabled: bool,
    active_tab_id: Option<i32>,
    tabs: Vec<TabSummary>,
    close_in_progress: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct WindowSummary {
    id: i32,
    title: String,
    available: bool,
    closing: bool,
    pending_count: i32,
    key: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
struct WindowsSnapshot {
    enabled: bool,
    quitting: bool,
    can_create: bool,
    windows: Vec<WindowSummary>,
}

impl WindowsSnapshot {
    fn from_json(value: Value) -> Option<Self> {
        let object = value.as_object()?;
        let windows = object.get("windows")?.as_array()?.iter().map(|value| {
            let window = value.as_object()?;
            Some(WindowSummary {
                id: i32::try_from(window.get("id")?.as_i64()?).ok()?,
                title: window.get("title")?.as_str()?.to_owned(),
                available: window.get("available")?.as_bool()?,
                closing: window.get("closing")?.as_bool()?,
                pending_count: i32::try_from(window.get("pending_count")?.as_i64()?).ok()?,
                key: window.get("key")?.as_bool()?,
            })
        }).collect::<Option<Vec<_>>>()?;
        Some(Self {
            enabled: object.get("enabled")?.as_bool()?,
            quitting: object.get("quitting")?.as_bool()?,
            can_create: object.get("can_create")?.as_bool()?,
            windows,
        })
    }
}

impl TabsSnapshot {
    fn from_json(value: Value) -> Option<Self> {
        let object = value.as_object()?;
        let tabs = object.get("tabs")?.as_array()?.iter().map(|value| {
            let tab = value.as_object()?;
            Some(TabSummary {
                id: i32::try_from(tab.get("id")?.as_i64()?).ok()?,
                title: tab.get("title")?.as_str()?.to_owned(),
                selected: tab.get("selected")?.as_bool()?,
                pending_count: i32::try_from(tab.get("pending_count")?.as_i64()?).ok()?,
                closing: tab.get("closing")?.as_bool()?,
                browser_ids: tab.get("browser_ids")?.as_array()?.iter()
                    .map(|id| i32::try_from(id.as_i64()?).ok()).collect::<Option<Vec<_>>>()?,
            })
        }).collect::<Option<Vec<_>>>()?;
        Some(Self {
            enabled: object.get("enabled")?.as_bool()?,
            active_tab_id: object.get("active_tab_id").and_then(Value::as_i64)
                .and_then(|id| i32::try_from(id).ok()),
            tabs,
            close_in_progress: object.get("close_in_progress")?.as_bool()?,
        })
    }
}

#[derive(Clone, Debug, Default)]
struct NavigationSnapshot {
    slot: String,
    tab_id: Option<i32>,
    url: String,
    loading: bool,
    can_go_back: bool,
    can_go_forward: bool,
    available: bool,
    error: String,
    notice: String,
}

#[cfg(feature = "cef")]
fn navigate(state: &mut State, tx: &mut Tx) {
    let candidate = state.address.text.trim();
    let Ok(candidate) = CString::new(candidate) else {
        state.navigation_error = "This address contains an invalid character.".into();
        return;
    };
    let accepted = unsafe { crab_cef_navigate(state.owner_id, candidate.as_ptr()) } == 1;
    if accepted {
        state.navigation_error.clear();
        // Submission ends address editing, including redirects back to the same
        // current URL. Polling may now reflect CEF's actual committed address.
        state.waiting_for_url = false;
        state.address.focused = false;
        state.last_address_focused = false;
        tx.blur();
    } else {
        state.navigation_error = "This address could not be opened.".into();
        state.waiting_for_url = false;
    }
}

#[cfg(feature = "cef")]
fn navigation_key(state: &mut State, event: &KeyEvent, tx: &mut Tx) -> bool {
    if event.is_command('n') && state.windows_requested {
        create_window(state, tx);
        return true;
    }
    if event.is_command('w') && state.windows_requested && event.mods.shift {
        request_window_close(state, tx);
        return true;
    }
    if event.is_command('t') && state.tabs_requested && state.tabs.enabled {
        create_tab(state, tx);
        return true;
    }
    if event.is_command('w') {
        if state.tabs_requested && state.tabs.enabled {
            close_active_tab(state, tx);
        } else if state.windows_requested {
            request_window_close(state, tx);
        } else {
            eprintln!("RUNE_CEF_CHROME_CLOSE_REQUESTED");
            state.closing = true;
            unsafe { crab_cef_request_close(state.owner_id); }
            tx.wake_after(std::time::Duration::from_millis(50));
        }
        return true;
    }
    if event.is_command('l') {
        // Drop the previous pane's native focus edge before focusing the shell.
        let _ = unsafe { crab_cef_take_native_page_focus(state.owner_id) };
        state.chrome_focus_latched = unsafe { crab_cef_focus_chrome(state.owner_id) } == 1;
        // Model focus commits before the next queued input. Tx::focus waits
        // until frame end and can lose the prefix of rapidly typed addresses.
        state.address.focused = true;
        state.address.set_selection(0, state.address.text.len());
        return true;
    }
    if event.key == Key::Escape
        && (tx.focused() == Some("address") || state.address.focused)
    {
        state.address.replace_text(state.current_url.clone());
        state.navigation_error.clear();
        state.waiting_for_url = false;
        state.address.focused = false;
        state.last_address_focused = false;
        tx.blur();
        return true;
    }
    false
}

#[cfg(feature = "cef")]
fn navigation_snapshot(owner_id: i32) -> Option<NavigationSnapshot> {
    let mut buffer = [0_u8; 65536];
    let length = unsafe { crab_cef_navigation_state(owner_id, buffer.as_mut_ptr(), buffer.len()) };
    if length == 0 || length > buffer.len() { return None; }
    let value: serde_json::Value = serde_json::from_slice(&buffer[..length]).ok()?;
    let object = value.as_object()?;
    Some(NavigationSnapshot {
        slot: object.get("slot")?.as_str()?.to_owned(),
        tab_id: object.get("tab_id").and_then(Value::as_i64).and_then(|id| i32::try_from(id).ok()),
        url: object.get("url")?.as_str()?.to_owned(),
        loading: object.get("loading")?.as_bool()?,
        can_go_back: object.get("can_go_back")?.as_bool()?,
        can_go_forward: object.get("can_go_forward")?.as_bool()?,
        available: object.get("available")?.as_bool()?,
        error: object.get("error")?.as_str()?.to_owned(),
        notice: object.get("notice")?.as_str()?.to_owned(),
    })
}

#[cfg(feature = "cef")]
fn tabs_snapshot(owner_id: i32) -> Option<TabsSnapshot> {
    let mut buffer = [0_u8; 65536];
    let length = unsafe { crab_cef_tabs_state(owner_id, buffer.as_mut_ptr(), buffer.len()) };
    if length == 0 || length > buffer.len() { return None; }
    TabsSnapshot::from_json(serde_json::from_slice(&buffer[..length]).ok()?)
}

#[cfg(feature = "cef")]
fn windows_snapshot() -> Option<WindowsSnapshot> {
    let mut buffer = [0_u8; 65536];
    let length = unsafe { crab_cef_windows_state(buffer.as_mut_ptr(), buffer.len()) };
    if length == 0 || length > buffer.len() { return None; }
    WindowsSnapshot::from_json(serde_json::from_slice(&buffer[..length]).ok()?)
}

#[cfg(feature = "cef")]
fn clear_address_focus(state: &mut State, tx: &mut Tx) {
    state.address.focused = false;
    state.last_address_focused = false;
    state.waiting_for_url = false;
    state.chrome_focus_latched = false;
    tx.blur();
}

#[cfg(feature = "cef")]
fn select_tab(state: &mut State, tab_id: i32, tx: &mut Tx) {
    if !state.tabs.enabled { return; }
    if unsafe { crab_cef_select_tab(state.owner_id, tab_id) } != 1 {
        state.navigation_error = "This tab could not be selected.".into();
        return;
    }
    state.tabs.active_tab_id = Some(tab_id);
    for tab in &mut state.tabs.tabs { tab.selected = tab.id == tab_id; }
    state.navigation_error.clear();
    clear_address_focus(state, tx);
}

#[cfg(feature = "cef")]
fn create_tab(state: &mut State, tx: &mut Tx) {
    if !state.tabs.enabled || state.tabs.close_in_progress || state.windows.quitting { return; }
    if state.tabs.tabs.len() >= 8 {
        state.navigation_error = "The 8-tab limit has been reached.".into();
        return;
    }
    let tab_id = unsafe { crab_cef_new_tab(state.owner_id) };
    if tab_id <= 0 {
        state.navigation_error = "A new tab could not be created.".into();
        return;
    }
    state.tabs.active_tab_id = Some(tab_id);
    for tab in &mut state.tabs.tabs { tab.selected = tab.id == tab_id; }
    state.navigation_error.clear();
    clear_address_focus(state, tx);
}

#[cfg(feature = "cef")]
fn close_active_tab(state: &mut State, tx: &mut Tx) {
    if !state.tabs.enabled || state.tabs.close_in_progress || state.windows.quitting
        || !state.tabs.tabs.iter().any(|tab| Some(tab.id) == state.tabs.active_tab_id && !tab.closing)
    { return; }
    unsafe { crab_cef_close_active_tab(state.owner_id); }
    state.tabs.close_in_progress = true;
    clear_address_focus(state, tx);
}

#[cfg(feature = "cef")]
fn create_window(state: &mut State, tx: &mut Tx) {
    if !state.windows_requested || state.windows.quitting || !state.windows.can_create {
        state.navigation_error = "A new window is not available right now.".into();
        return;
    }
    let owner_id = unsafe { crab_cef_reserve_window() };
    if owner_id <= 0 {
        state.navigation_error = "The window limit has been reached.".into();
        return;
    }
    let key = format!("crab-cef-window-{owner_id}");
    let app = make_window_app(owner_id, state.tabs_requested, state.windows_requested);
    let handle = rune::open_window(rune::WindowSpec::from_app(key, app));
    handle.focus();
    state.navigation_error.clear();
    state.address.focused = false;
    state.last_address_focused = false;
    state.waiting_for_url = false;
    tx.blur();
}

#[cfg(feature = "cef")]
fn select_window(state: &mut State, owner_id: i32, tx: &mut Tx) {
    if owner_id == state.owner_id { return; }
    if unsafe { crab_cef_focus_window(owner_id) } != 1 {
        state.navigation_error = "That window could not be focused.".into();
        return;
    }
    state.address.focused = false;
    state.last_address_focused = false;
    state.waiting_for_url = false;
    state.chrome_focus_latched = false;
    tx.blur();
}

#[cfg(feature = "cef")]
fn request_window_close(state: &mut State, tx: &mut Tx) {
    if state.close_requested && state.local_close_observed
        && unsafe { crab_cef_lifecycle_state(state.owner_id) } == 0
    {
        state.close_requested = false;
        state.local_close_observed = false;
    }
    if state.close_requested { return; }
    state.close_requested = true;
    state.closing = true;
    state.navigation_error.clear();
    eprintln!("RUNE_CEF_OWNER_CLOSE_REQUESTED owner_id={}", state.owner_id);
    unsafe { crab_cef_request_close(state.owner_id); }
    tx.wake_after(std::time::Duration::from_millis(50));
}

#[cfg(feature = "cef")]
fn window_controls(state: &State) -> El {
    let theme = tok::theme(true);
    let items = state.windows.windows.iter().map(|window| {
        let owner_id = window.id;
        let selected = window.key;
        let base_label = format!("Window {owner_id}");
        let label = if window.pending_count == 0 {
            base_label
        } else if window.pending_count == 1 {
            format!("{base_label} · Needs response")
        } else {
            format!("{base_label} · Needs response ({})", window.pending_count)
        };
        el().key(format!("window-{owner_id}")).role("button")
            .label(format!("Focus {label}")).focusable(true).disabled(!window.available)
            .focus_selected(selected).size(180.0, 34.0)
            .radius(6.0).fill(if selected { theme.indicator } else { theme.control_off })
            .on_press_tx(move |s: &mut State, tx| select_window(s, owner_id, tx))
            .child(text(label).color(theme.text))
    });
    let current_is_closing = state.windows.windows.iter()
        .find(|window| window.id == state.owner_id)
        .is_some_and(|window| window.closing);
    row().w_full().gap(6.0).center_y()
        .child(row().key("window-list").role("group").focus_group().focus_follows()
            .h(36.0).scroll_x().children(items).grow(1.0))
        .child(el().key("new-window-button").role("button").label("New window")
            .focusable(true).disabled(state.windows.quitting || !state.windows.can_create)
            .size(100.0, 34.0).radius(6.0).fill(theme.control_off)
            .on_press_tx(|s: &mut State, tx| create_window(s, tx))
            .child(text("New window").color(theme.text)))
        .child(el().key("close-window-button").role("button").label("Close this window")
            .focusable(true).disabled(current_is_closing)
            .size(108.0, 34.0).radius(6.0).fill(theme.control_off)
            .on_press_tx(|s: &mut State, tx| request_window_close(s, tx))
            .child(text("Close window").color(theme.text)))
}

fn view(state: &State, _: &mut Cx<State>) -> El {
    let theme = tok::theme(true);
    let controls = row().w_full().gap(8.0).center_y()
        .child(el().key("test-button").role("button").label("Test input")
            .focusable(true).size(120.0, 36.0).radius(6.0).fill(theme.control_off)
            .on_press(|s: &mut State| s.presses += 1)
            .child(text("Test input").color(theme.text)));
    #[cfg(feature = "cef")]
    let controls = controls
        .child(el().key("close-left-button").role("button").label("Close left pane")
            .focusable(true).size(130.0, 36.0).radius(6.0).fill(theme.control_off)
            .on_press(|s: &mut State| unsafe { crab_cef_close_left(s.owner_id); })
            .child(text("Close left").color(theme.text)))
        .child(el().key("toggle-left-button").role("button").label("Toggle left pane")
            .focusable(true).size(130.0, 36.0).radius(6.0).fill(theme.control_off)
            .on_press(|s: &mut State| unsafe { crab_cef_toggle_hide_left(s.owner_id); })
            .child(text("Toggle left").color(theme.text)))
        .child(el().key("reload-left-button").role("button").label("Reload left pane")
            .focusable(true).size(130.0, 36.0).radius(6.0).fill(theme.control_off)
            .on_press(|s: &mut State| unsafe { crab_cef_reload_left(s.owner_id); })
            .child(text("Reload left").color(theme.text)));
    #[cfg(feature = "cef")]
    let navigation_controls = {
        let active_is_right = state.active_slot == "right";
        let pane_picker = row().w_full().gap(6.0).center_y()
            .child(el().key("active-left-button").role("button").label("Use left pane")
                .focusable(true).size(90.0, 32.0).radius(6.0).fill(theme.control_off)
                .on_press(|s: &mut State| { unsafe { crab_cef_select_pane(s.owner_id, 0); } s.active_slot = "left".into(); })
                .child(text(if !active_is_right { "Left ✓" } else { "Left" }).color(theme.text)))
            .child(el().key("active-right-button").role("button").label("Use right pane")
                .focusable(true).size(90.0, 32.0).radius(6.0).fill(theme.control_off)
                .on_press(|s: &mut State| { unsafe { crab_cef_select_pane(s.owner_id, 1); } s.active_slot = "right".into(); })
                .child(text(if active_is_right { "Right ✓" } else { "Right" }).color(theme.text)))
            .child(el().key("back-button").role("button").label("Go back")
                .focusable(true).disabled(!state.available || !state.can_go_back).size(72.0, 32.0)
                .radius(6.0).fill(theme.control_off)
                .on_press(|s: &mut State| unsafe { crab_cef_navigation_action(s.owner_id, 0); })
                .child(text("Back").color(theme.text)))
            .child(el().key("forward-button").role("button").label("Go forward")
                .focusable(true).disabled(!state.available || !state.can_go_forward).size(78.0, 32.0)
                .radius(6.0).fill(theme.control_off)
                .on_press(|s: &mut State| unsafe { crab_cef_navigation_action(s.owner_id, 1); })
                .child(text("Forward").color(theme.text)))
            .child(el().key("reload-button").role("button").label("Reload active page")
                .focusable(true).disabled(!state.available).size(72.0, 32.0)
                .radius(6.0).fill(theme.control_off)
                .on_press(|s: &mut State| unsafe { crab_cef_navigation_action(s.owner_id, 2); })
                .child(text("Reload").color(theme.text)))
            .child(el().key("stop-button").role("button").label("Stop loading")
                .focusable(true).disabled(!state.available || !state.loading).size(64.0, 32.0)
                .radius(6.0).fill(theme.control_off)
                .on_press(|s: &mut State| unsafe { crab_cef_navigation_action(s.owner_id, 3); })
                .child(text("Stop").color(theme.text)));
        let address_field = text_input(&state.address, type_::BODY).key("address").single_line()
            .label("Address")
            .w_full().h(34.0).padding(8.0).radius(6.0).fill(theme.control_off)
            .placeholder("Enter a URL", theme.text_secondary)
            .on_edit(|s: &mut State| &mut s.address)
            .on_input_change(|s: &mut State, _| {
                s.navigation_error.clear();
                s.waiting_for_url = false;
            })
            .on_submit(navigate)
            .on_input_key(navigation_key);
        let address_row = row().w_full().gap(8.0).center_y()
            .child(address_field.grow(1.0))
            .child(el().key("go-button").role("button").label("Go to address")
                .focusable(true).size(64.0, 34.0).radius(6.0).fill(theme.control_off)
                .on_press_tx(navigate)
                .child(text("Go").color(theme.text)));
        let status = if state.closing && state.pending_mask != 0 { "Close waiting for a page response".to_owned() }
            else if state.closing { "Closing browser".to_owned() }
            else if !state.available { "No active browser pane".to_owned() }
            else if state.loading { format!("Loading · {}", state.active_slot.to_uppercase()) }
            else if !state.native_error.is_empty() { format!("Load failed · {}", state.active_slot.to_uppercase()) }
            else { format!("Ready · {}", state.active_slot.to_uppercase()) };
        let current = if state.current_url.is_empty() { "Current URL unavailable".to_owned() }
            else { format!("Current URL: {}", state.current_url) };
        let error = if !state.navigation_error.is_empty() { state.navigation_error.as_str() }
            else if !state.native_error.is_empty() { state.native_error.as_str() }
            else { state.native_notice.as_str() };
        col().w_full().gap(6.0)
            .child(pane_picker)
            .child(address_row)
            .child(row().w_full().gap(12.0).child(text(status).color(theme.text_secondary))
                .child(text(current).color(theme.text_secondary)))
            .child(if error.is_empty() { text("") } else { text(error.to_owned()).color(theme.text) })
    };
    #[cfg(not(feature = "cef"))]
    let navigation_controls = col();
    let controls = controls.child(el().key("finish-button").role("button").label("Finish test")
        .focusable(true).size(120.0, 36.0).radius(6.0).fill(theme.control_off)
        .on_press_tx(|s: &mut State, tx| {
            #[cfg(feature = "cef")]
            { eprintln!("RUNE_CEF_FINISH_CLICKED"); s.closing = true; unsafe { crab_cef_request_quit(); }
              tx.wake_after(std::time::Duration::from_millis(50)); }
            #[cfg(not(feature = "cef"))]
            { let _ = s; tx.quit(); }
        })
        .child(text("Finish").color(theme.text)));
    #[cfg(feature = "cef")]
    let controls = controls.child(el().key("native-close-button").role("button")
        .label("Test native window close").focusable(true).size(150.0, 36.0)
        .radius(6.0).fill(theme.control_off)
        .on_press(|s: &mut State| unsafe { crab_cef_test_native_close(s.owner_id); })
        .child(text("Native close").color(theme.text)));
    let pending_status = match state.pending_mask & 3 {
        1 => "Page needs a response · Left pane",
        2 => "Page needs a response · Right pane",
        3 => "Page needs a response · Left and Right panes",
        _ => "No page requests are waiting",
    };
    #[cfg(feature = "cef")]
    let review_controls = row().w_full().gap(8.0).center_y()
        .child(el().key("review-left-button").role("button").label("Review left page request")
            .focusable(true).disabled(state.pending_mask & 1 == 0).size(150.0, 32.0)
            .radius(6.0).fill(theme.control_off)
            .on_press(|s: &mut State| unsafe { crab_cef_review_left(s.owner_id); })
            .child(text("Review left").color(theme.text)))
        .child(el().key("review-right-button").role("button").label("Review right page request")
            .focusable(true).disabled(state.pending_mask & 2 == 0).size(150.0, 32.0)
            .radius(6.0).fill(theme.control_off)
            .on_press(|s: &mut State| unsafe { crab_cef_review_right(s.owner_id); })
            .child(text("Review right").color(theme.text)));
    #[cfg(not(feature = "cef"))]
    let review_controls = row();
    #[cfg(feature = "cef")]
    let tabs_active = state.tabs_requested && state.tabs.enabled;
    #[cfg(not(feature = "cef"))]
    let tabs_active = false;
    #[cfg(feature = "cef")]
    let windows_active = state.windows_requested && state.windows.enabled;
    #[cfg(not(feature = "cef"))]
    let windows_active = false;
    #[cfg(feature = "cef")]
    let windows_controls = if windows_active { window_controls(state) } else { row() };
    #[cfg(not(feature = "cef"))]
    let windows_controls = row();
    #[cfg(feature = "cef")]
    let tabs_controls = if tabs_active {
        let tab_items = state.tabs.tabs.iter().map(|tab| {
            let tab_id = tab.id;
            let selected = tab.selected || Some(tab.id) == state.tabs.active_tab_id;
            let label = if tab.pending_count > 0 {
                if tab.pending_count == 1 {
                    format!("{} · Needs response", tab.title)
                } else {
                    format!("{} · Needs response ({})", tab.title, tab.pending_count)
                }
            } else {
                tab.title.clone()
            };
            el().key(format!("tab-{tab_id}")).role("tab").label(label.clone())
                .focusable(true).focus_selected(selected)
                .size(168.0, 34.0).radius(6.0)
                .fill(if selected { theme.indicator } else { theme.control_off })
                .on_press_tx(move |s: &mut State, tx| select_tab(s, tab_id, tx))
                .child(text(label).color(theme.text))
        });
        let tab_strip = row().key("tab-list").role("tablist").focus_group().focus_follows()
            .h(36.0).scroll_x().children(tab_items);
        row().w_full().gap(6.0).center_y()
            .child(tab_strip.grow(1.0))
            .child(el().key("new-tab-button").role("button").label("New tab")
                .focusable(true).disabled(state.windows.quitting || state.tabs.close_in_progress || state.tabs.tabs.len() >= 8)
                .size(86.0, 34.0).radius(6.0).fill(theme.control_off)
                .on_press_tx(|s: &mut State, tx| create_tab(s, tx))
                .child(text("New tab").color(theme.text)))
            .child(el().key("close-active-tab-button").role("button").label("Close active tab")
                .focusable(true).disabled(state.windows.quitting || state.tabs.close_in_progress
                    || !state.tabs.tabs.iter().any(|tab| Some(tab.id) == state.tabs.active_tab_id && !tab.closing))
                .size(96.0, 34.0).radius(6.0).fill(theme.control_off)
                .on_press_tx(|s: &mut State, tx| close_active_tab(s, tx))
                .child(text("Close tab").color(theme.text)))
    } else {
        row()
    };
    #[cfg(not(feature = "cef"))]
    let tabs_controls = row();
    let root = col().w_full().h_full().gap(12.0).fill(theme.bg);
    let root = if windows_active && tabs_active {
        root.child(windows_controls).child(tabs_controls).child(navigation_controls)
    } else if windows_active {
        root.child(windows_controls).child(navigation_controls)
    } else if tabs_active {
        root.child(tabs_controls).child(navigation_controls)
    } else {
        root
            .child(text("Rune + CEF bootstrap probe").font(type_::TITLE).color(theme.text))
            .child(text(if cfg!(feature = "cef") { "Status: live Chromium fixture below" }
                        else { "Status: Chromium pages have not been attached" }).color(theme.text))
            .child(text(format!("Button presses: {}", state.presses)).color(theme.text))
            .child(navigation_controls)
    };
    root
        .child(controls)
        .child(text(pending_status).color(theme.text))
        .child(review_controls)
}

fn initial_state() -> State { State::default() }

#[cfg(feature = "cef")]
fn poll_window(state: &mut State, _: f64, tx: &mut Tx) -> bool {
    let mut changed = false;
    if state.tabs_requested {
        if let Some(tabs) = tabs_snapshot(state.owner_id) {
            changed |= state.tabs != tabs;
            state.tabs = tabs;
        }
    }
    if state.windows_requested {
        if let Some(windows) = windows_snapshot() {
            changed |= state.windows != windows;
            state.windows = windows;
        }
    }
    if state.address.focused && !state.last_address_focused && !state.chrome_focus_latched {
        state.chrome_focus_latched = unsafe { crab_cef_focus_chrome(state.owner_id) } == 1;
    }
    let native_page_took_focus = unsafe { crab_cef_take_native_page_focus(state.owner_id) } == 1;
    if native_page_took_focus && state.address.focused {
        tx.blur();
        state.address.focused = false;
        state.last_address_focused = false;
        state.chrome_focus_latched = false;
        changed = true;
    } else if state.address.focused {
        state.last_address_focused = true;
        state.chrome_focus_latched = false;
    } else {
        state.last_address_focused = false;
        if native_page_took_focus { state.chrome_focus_latched = false; }
    }
    if let Some(nav) = navigation_snapshot(state.owner_id) {
        let belongs_to_active_tab = !state.tabs_requested || !state.tabs.enabled
            || nav.tab_id == state.tabs.active_tab_id;
        if belongs_to_active_tab {
            let pane_changed = state.active_slot != nav.slot;
            let url_changed = state.current_url != nav.url;
            let tab_changed = state.tabs_requested && state.tabs.enabled
                && state.address_tab_id != nav.tab_id;
            changed |= pane_changed || url_changed || tab_changed || state.loading != nav.loading
                || state.can_go_back != nav.can_go_back || state.can_go_forward != nav.can_go_forward
                || state.available != nav.available || state.native_error != nav.error
                || state.native_notice != nav.notice;
            state.active_slot = nav.slot;
            state.loading = nav.loading;
            state.can_go_back = nav.can_go_back;
            state.can_go_forward = nav.can_go_forward;
            state.available = nav.available;
            state.native_error = nav.error;
            state.native_notice = nav.notice;
            if url_changed || tab_changed {
                state.current_url = nav.url.clone();
                state.address_tab_id = nav.tab_id;
                state.waiting_for_url = false;
            }
            if !state.address.focused && !state.waiting_for_url
                && (url_changed || tab_changed || state.address.text != state.current_url)
            {
                state.address.replace_text(state.current_url.clone());
                changed = true;
            }
        }
    }
    let mask = unsafe { crab_cef_pending_mask(state.owner_id) };
    if state.pending_mask != mask {
        changed = true;
        state.pending_mask = mask;
        eprintln!("RUNE_CEF_PENDING_MASK owner_id={} mask={mask}", state.owner_id);
    }
    let local_lifecycle = unsafe { crab_cef_lifecycle_state(state.owner_id) };
    let global_lifecycle = unsafe { crab_cef_global_lifecycle_state() };
    let is_closing = local_lifecycle == 1 || global_lifecycle == 1;
    if local_lifecycle == 1 { state.local_close_observed = true; }
    if local_lifecycle == 0 && state.close_requested && state.local_close_observed {
        state.close_requested = false;
        state.local_close_observed = false;
    }
    changed |= state.closing != is_closing;
    state.closing = is_closing;
    if global_lifecycle == 2 {
        if !state.global_quit_applied {
            state.global_quit_applied = true;
            tx.quit();
        }
    } else if local_lifecycle == 2 && !state.local_close_applied {
        state.local_close_applied = true;
        if state.windows_requested {
            tx.close_window();
        } else {
            tx.quit();
        }
    }
    if is_closing {
        tx.wake_after(std::time::Duration::from_millis(50));
    } else {
        tx.wake_after(std::time::Duration::from_millis(100));
    }
    changed
}

#[cfg(feature = "cef")]
fn close_window(state: &mut State, tx: &mut Tx) {
    eprintln!("RUNE_CEF_WINDOW_CLOSE_REQUESTED owner_id={}", state.owner_id);
    unsafe { crab_cef_request_close(state.owner_id); }
    tx.wake_after(std::time::Duration::from_millis(50));
}

#[cfg(feature = "cef")]
fn quit_window(state: &mut State, _: &mut Tx) {
    let audit = unsafe { crab_cef_quit_audit() };
    eprintln!("RUNE_CEF_QUIT_AUDIT owner_id={} initialized={} owned_browsers={}",
        state.owner_id, audit & 1, audit >> 1);
}

#[cfg(feature = "cef")]
fn make_window_app(owner_id: i32, tabs_requested: bool, windows_requested: bool) -> App<State> {
    let mut spec = AppSpec::new("Crab Rune browser", (1000.0, 860.0), initial_state, view);
    spec.on_key = Some(navigation_key);
    spec.poll = Some(poll_window);
    let app = App::new(spec).init(move || State {
        owner_id, tabs_requested, windows_requested, ..State::default()
    }).on_window(move |window| {
        assert_eq!(unsafe { crab_cef_application_is_preserved() }, 1,
            "Rune replaced CEF's application class");
        window.with_raw_handle(|handle| {
            let raw_window_handle::RawWindowHandle::AppKit(handle) = handle.as_raw() else {
                panic!("expected an AppKit host");
            };
            let attached = unsafe { crab_cef_attach(owner_id, handle.ns_view.as_ptr()) };
            if attached != 1 {
                eprintln!("RUNE_CEF_ATTACH_FAILED owner_id={owner_id} result={attached}");
            }
        }).expect("native window handle");
    }).chrome(Chrome { full_size_content: false, ..Chrome::DEFAULT })
      .on_close(close_window).on_quit(quit_window);
    if windows_requested { app } else { app.keep_running() }
}

fn main() {
    // SAFETY: first native application access, on main; no native pointer escapes.
    unsafe { crab_install_cef_application(); }
    #[cfg(feature = "cef")]
    {
        assert_eq!(unsafe { crab_cef_start() }, 1, "CEF runtime did not start");
        let tabs_requested = std::env::var("CRAB_RUNE_TABS").is_ok_and(|value| value == "1");
        let windows_requested = std::env::var("CRAB_RUNE_WINDOWS").is_ok_and(|value| value == "1");
        make_window_app(1, tabs_requested, windows_requested).run();
    }
    #[cfg(not(feature = "cef"))]
    {
        let spec = AppSpec::new("Crab Rune bootstrap spike", (1000.0, 860.0), initial_state, view);
        App::new(spec).run();
    }
}
