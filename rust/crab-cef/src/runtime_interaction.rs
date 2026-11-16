//! Runtime-owned correlation and cancellation for fixed page reports/actions.

use std::collections::HashMap;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::cef150;
use crate::page_interaction as api;
use crate::runtime::{BrowserId, CefError, RuntimeCore, RuntimeShared};

static NEXT_HANDLES_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_ACTION_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_DEVTOOLS_ID: AtomicU64 = AtomicU64::new(1);

struct PendingHandles {
    id: api::ElementHandlesRequestId,
    request: api::ElementHandlesRequest,
    nonce: String,
    start_url: String,
    start_frame_identifier: String,
    deadline: Instant,
}

struct HandlesState {
    pending: HashMap<String, PendingHandles>,
    ids: HashMap<api::ElementHandlesRequestId, String>,
    results: HashMap<api::ElementHandlesRequestId, Result<api::ElementHandlesResult, CefError>>,
}

#[derive(Clone)]
enum ActionStage {
    EnableFocus { message_id: i32 },
    ResolveHandle { nonce: String },
    Input { message_ids: Vec<i32>, result: api::PageActionResult },
}

struct PendingAction {
    id: api::PageActionRequestId,
    request: api::PageActionRequest,
    nonce: String,
    start_url: String,
    start_frame_identifier: String,
    deadline: Instant,
    stage: ActionStage,
}

#[derive(Default)]
struct ActionsState {
    pending: HashMap<api::PageActionRequestId, PendingAction>,
    reports: HashMap<String, Result<api::ParsedBox, CefError>>,
    results: HashMap<api::PageActionRequestId, Result<api::PageActionResult, CefError>>,
}

struct Registration(NonNull<cef150::_cef_registration_t>);
unsafe impl Send for Registration {}
impl Drop for Registration {
    fn drop(&mut self) { unsafe { super::release_base(self.0.as_ptr().cast()) }; }
}

#[repr(C)]
struct InteractionObserver {
    interface: cef150::_cef_dev_tools_message_observer_t,
    refs: AtomicUsize,
    browser: BrowserId,
    shared: Arc<RuntimeShared>,
}

pub(super) struct InteractionShared {
    handles: Mutex<HandlesState>,
    actions: Mutex<ActionsState>,
    devtools_results: Mutex<HashMap<(BrowserId, i32), bool>>,
    registrations: Mutex<HashMap<BrowserId, Registration>>,
}

impl Default for InteractionShared {
    fn default() -> Self {
        Self {
            handles: Mutex::new(HandlesState::default()),
            actions: Mutex::new(ActionsState::default()),
            devtools_results: Mutex::new(HashMap::new()),
            registrations: Mutex::new(HashMap::new()),
        }
    }
}

impl Default for HandlesState {
    fn default() -> Self {
        Self {
            pending: HashMap::new(),
            ids: HashMap::new(),
            results: HashMap::new(),
        }
    }
}

pub(super) fn begin_handles(
    core: &mut RuntimeCore,
    request: api::ElementHandlesRequest,
) -> Result<api::ElementHandlesRequestId, CefError> {
    if !api::validate_handles_request(&request) {
        return Err(CefError::InvalidElementHandlesRequest);
    }
    let browser = core.browsers.get(&request.browser).ok_or(CefError::UnknownBrowser(request.browser))?;
    let snapshot = core.shared.snapshots.lock().unwrap_or_else(|p| p.into_inner())
        .get(&request.browser).cloned().ok_or(CefError::UnknownBrowser(request.browser))?;
    validate_browser(core, request.browser, request.expected_document_version, &snapshot)?;
    let get_frame = browser.cef_browser.as_ref().get_main_frame.ok_or(CefError::BrowserCreationFailed)?;
    let frame = super::OwnedCef::new(unsafe { get_frame(browser.cef_browser.as_ptr()) })
        .ok_or(CefError::BrowserCreationFailed)?;
    let frame_ref = frame.as_ref();
    if frame_ref.is_valid.is_none_or(|f| unsafe { f(frame.as_ptr()) } == 0)
        || frame_ref.is_main.is_none_or(|f| unsafe { f(frame.as_ptr()) } == 0)
    {
        return Err(CefError::BrowserCreationFailed);
    }
    let (start_url, start_frame_identifier) = unsafe { super::frame_identity(&core.shared, frame.as_ptr()) }
        .ok_or(CefError::BrowserCreationFailed)?;
    let id = api::ElementHandlesRequestId(NEXT_HANDLES_ID.fetch_add(1, Ordering::Relaxed));
    let nonce = format!("{:x}-{:x}-{:x}", std::process::id(), request.browser.0, id.0);
    let script = api::handles_script(&nonce, request.max_handles, request.scope_selector.as_deref());
    let mut script = super::Utf16::new(&script);
    let mut source = super::Utf16::new("crab-cef-internal://element-handles");
    let mut script_raw = script.raw();
    let mut source_raw = source.raw();
    let pending = PendingHandles {
        id,
        deadline: Instant::now() + request.timeout,
        request: request.clone(),
        nonce: nonce.clone(),
        start_url,
        start_frame_identifier,
    };
    core.shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner())
        .pending.insert(nonce.clone(), pending);
    core.shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner())
        .ids.insert(id, nonce);
    let Some(execute) = frame_ref.execute_java_script else {
        cancel_handles_nonce(&core.shared, request.browser, id, &format!("{:x}-{:x}-{:x}", std::process::id(), request.browser.0, id.0), CefError::BrowserCreationFailed);
        return Err(CefError::BrowserCreationFailed);
    };
    unsafe { execute(frame.as_ptr(), &mut script_raw, &mut source_raw, 1) };
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn begin_action(
    core: &mut RuntimeCore,
    request: api::PageActionRequest,
) -> Result<api::PageActionRequestId, CefError> {
    if !api::validate_action_request(&request) { return Err(CefError::InvalidPageActionRequest); }
    let snapshot = core.shared.snapshots.lock().unwrap_or_else(|p| p.into_inner())
        .get(&request.browser).cloned().ok_or(CefError::UnknownBrowser(request.browser))?;
    validate_browser(core, request.browser, request.expected_document_version, &snapshot)?;
    let browser = core.browsers.get(&request.browser).ok_or(CefError::UnknownBrowser(request.browser))?;
    let get_host = browser.cef_browser.as_ref().get_host.ok_or(CefError::BrowserCreationFailed)?;
    let host = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) }).ok_or(CefError::BrowserCreationFailed)?;
    ensure_observer(&core.shared, request.browser, host.as_ptr())?;
    let get_frame = browser.cef_browser.as_ref().get_main_frame.ok_or(CefError::BrowserCreationFailed)?;
    let frame = super::OwnedCef::new(unsafe { get_frame(browser.cef_browser.as_ptr()) }).ok_or(CefError::BrowserCreationFailed)?;
    let (start_url, start_frame_identifier) = unsafe { super::frame_identity(&core.shared, frame.as_ptr()) }.ok_or(CefError::BrowserCreationFailed)?;
    {
        let actions = core.shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner());
        if actions.pending.values().any(|pending| pending.request.browser == request.browser) {
            return Err(CefError::PageActionBusy(request.browser));
        }
    }
    let id = api::PageActionRequestId(NEXT_ACTION_ID.fetch_add(1, Ordering::Relaxed));
    let nonce = format!("a-{:x}-{:x}-{:x}", std::process::id(), request.browser.0, id.0);
    let message_id = next_devtools_id();
    let pending = PendingAction {
        id,
        deadline: Instant::now() + request.timeout,
        request: request.clone(),
        nonce: nonce.clone(),
        start_url,
        start_frame_identifier,
        stage: ActionStage::EnableFocus { message_id },
    };
    core.shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).pending.insert(id, pending);
    if !send_devtools(&core.shared, request.browser, host.as_ptr(), message_id, FixedCommand::Focus(true)) {
        core.shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).pending.remove(&id);
        return Err(CefError::Native("CEF rejected focus emulation request".into()));
    }
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn poll_action(
    core: &mut RuntimeCore,
    id: api::PageActionRequestId,
) -> Result<Option<api::PageActionResult>, CefError> {
    let shared = &core.shared;
    if let Some(result) = shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).results.remove(&id) {
        return result.map(Some);
    }
    let pending = shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).pending.get(&id)
        .cloned().ok_or(CefError::UnknownPageAction(id))?;
    if Instant::now() >= pending.deadline {
        fail_action(core, id, CefError::PageActionTimedOut(id));
        return Err(CefError::PageActionTimedOut(id));
    }
    let snapshot = shared.snapshots.lock().unwrap_or_else(|p| p.into_inner()).get(&pending.request.browser).cloned()
        .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
    if snapshot.document_version != pending.request.expected_document_version
        || snapshot.url != pending.start_url || snapshot.closed
    {
        fail_action(core, id, CefError::PageActionDocumentChanged(id));
        return Err(CefError::PageActionDocumentChanged(id));
    }
    match pending.stage {
        ActionStage::EnableFocus { message_id } => {
            let Some(success) = take_devtools_result(shared, pending.request.browser, message_id) else { return Ok(None); };
            if !success {
                fail_action(core, id, CefError::Native("CEF rejected focus emulation".into()));
                return Err(CefError::Native("CEF rejected focus emulation".into()));
            }
            let browser = core.browsers.get(&pending.request.browser).ok_or(CefError::UnknownBrowser(pending.request.browser))?;
            let frame = super::OwnedCef::new(unsafe { browser.cef_browser.as_ref().get_main_frame.ok_or(CefError::BrowserCreationFailed)?(browser.cef_browser.as_ptr()) })
                .ok_or(CefError::BrowserCreationFailed)?;
            let script = api::resolve_handle_script(&pending.nonce, action_handle(&pending.request.action));
            execute_script(frame.as_ptr(), &script, "crab-cef-internal://page-action-target")?;
            set_action_stage(shared, id, ActionStage::ResolveHandle { nonce: pending.nonce.clone() });
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::ResolveHandle { nonce } => {
            let report = shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).reports.remove(&nonce);
            let Some(report) = report else { return Ok(None); };
            let report = report?;
            let Some(element) = report.element else {
                fail_action(core, id, CefError::PageActionNotActionable(id));
                return Err(CefError::PageActionNotActionable(id));
            };
            let click = matches!(pending.request.action, api::PageAction::Click { .. });
            if !element.visible || !element.enabled || !element.receives_events || !element.is_stable
                || !element.in_viewport || element.native_control.is_some()
                || (!click && !element.editable)
            {
                fail_action(core, id, CefError::PageActionNotActionable(id));
                return Err(CefError::PageActionNotActionable(id));
            }
            let point = (element.box_css.x + element.box_css.width / 2.0, element.box_css.y + element.box_css.height / 2.0);
            let browser = core.browsers.get(&pending.request.browser).ok_or(CefError::UnknownBrowser(pending.request.browser))?;
            let get_host = browser.cef_browser.as_ref().get_host.ok_or(CefError::BrowserCreationFailed)?;
            let host = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) }).ok_or(CefError::BrowserCreationFailed)?;
            let mut commands = vec![FixedCommand::MouseMove(point.0, point.1), FixedCommand::MouseDown(point.0, point.1, 1)];
            match &pending.request.action {
                api::PageAction::Click { click_count, .. } => {
                    commands[1] = FixedCommand::MouseDown(point.0, point.1, *click_count);
                    commands.push(FixedCommand::MouseUp(point.0, point.1, *click_count));
                }
                api::PageAction::Fill { text, .. } => {
                    commands.push(FixedCommand::MouseUp(point.0, point.1, 1));
                    commands.push(FixedCommand::SelectAll);
                    if text.is_empty() { commands.push(FixedCommand::Backspace); }
                    else { commands.push(FixedCommand::InsertText(text.clone())); }
                }
            }
            let mut message_ids = Vec::new();
            for command in commands {
                let message_id = next_devtools_id();
                if !send_devtools(shared, pending.request.browser, host.as_ptr(), message_id, command) {
                    fail_action(core, id, CefError::Native("CEF rejected page input".into()));
                    return Err(CefError::Native("CEF rejected page input".into()));
                }
                message_ids.push(message_id);
            }
            let focus_id = next_devtools_id();
            if !send_devtools(shared, pending.request.browser, host.as_ptr(), focus_id, FixedCommand::Focus(false)) {
                fail_action(core, id, CefError::Native("CEF rejected focus cleanup".into()));
                return Err(CefError::Native("CEF rejected focus cleanup".into()));
            }
            message_ids.push(focus_id);
            let (click_count, character_count) = match &pending.request.action {
                api::PageAction::Click { click_count, .. } => (*click_count, 0),
                api::PageAction::Fill { text, .. } => (1, text.chars().count()),
            };
            let result = api::PageActionResult {
                browser: pending.request.browser,
                document_version: pending.request.expected_document_version,
                url: pending.start_url,
                handle: action_handle(&pending.request.action).to_owned(),
                role: element.role,
                point_css: point,
                click_count,
                character_count,
                delivered: false,
                diff: None,
            };
            set_action_stage(shared, id, ActionStage::Input { message_ids, result });
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::Input { message_ids, mut result } => {
            let mut success = true;
            for message_id in &message_ids {
                let Some(accepted) = take_devtools_result(shared, pending.request.browser, *message_id) else { return Ok(None); };
                success &= accepted;
            }
            if !success {
                fail_action(core, id, CefError::Native("CEF rejected one or more page input events".into()));
                return Err(CefError::Native("CEF rejected one or more page input events".into()));
            }
            result.delivered = true;
            complete_action(shared, id, Ok(result));
            Ok(Some(shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).results.remove(&id).expect("completed action result").unwrap()))
        }
    }
}

pub(super) fn cancel_action(core: &mut RuntimeCore, id: api::PageActionRequestId) -> Result<(), CefError> {
    let pending = core.shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).pending.remove(&id);
    let Some(pending) = pending else {
        if core.shared.interaction.actions.lock().unwrap_or_else(|p| p.into_inner()).results.remove(&id).is_some() { return Ok(()); }
        return Err(CefError::UnknownPageAction(id));
    };
    if let Some(browser) = core.browsers.get(&pending.request.browser) {
        if let Some(get_host) = browser.cef_browser.as_ref().get_host {
            if let Some(host) = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) }) {
                let _ = send_devtools(&core.shared, pending.request.browser, host.as_ptr(), next_devtools_id(), FixedCommand::Focus(false));
                if let ActionStage::Input { result, .. } = pending.stage {
                    let _ = send_devtools(&core.shared, pending.request.browser, host.as_ptr(), next_devtools_id(), FixedCommand::MouseUp(result.point_css.0, result.point_css.1, 1));
                }
            }
        }
    }
    complete_action(&core.shared, id, Err(CefError::PageActionCancelled(id)));
    Ok(())
}

pub(super) fn poll_handles(
    shared: &RuntimeShared,
    id: api::ElementHandlesRequestId,
) -> Result<Option<api::ElementHandlesResult>, CefError> {
    if let Some(result) = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).results.remove(&id) {
        return result.map(Some);
    }
    if shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).ids.contains_key(&id) {
        return Ok(None);
    }
    Err(CefError::UnknownElementHandlesRequest(id))
}

pub(super) fn cancel_handles(shared: &RuntimeShared, id: api::ElementHandlesRequestId) -> Result<(), CefError> {
    let nonce = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).ids.remove(&id);
    if let Some(nonce) = nonce {
        shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).pending.remove(&nonce);
        shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).results.insert(id, Err(CefError::ElementHandlesCancelled(id)));
        shared.wake();
        return Ok(());
    }
    if shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).results.remove(&id).is_some() {
        return Ok(());
    }
    Err(CefError::UnknownElementHandlesRequest(id))
}

pub(super) fn expire(shared: &RuntimeShared, now: Instant) {
    let expired = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).pending
        .values().filter_map(|pending| (pending.deadline <= now).then_some((pending.nonce.clone(), pending.request.browser, pending.id))).collect::<Vec<_>>();
    for (nonce, browser, id) in expired {
        cancel_handles_nonce(shared, browser, id, &nonce, CefError::ElementHandlesTimedOut(id));
    }
}

pub(super) fn next_delay(shared: &RuntimeShared, now: Instant) -> Option<Duration> {
    shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner()).pending.values()
        .map(|pending| pending.deadline.saturating_duration_since(now)).min()
}

pub(super) fn cancel_browser(shared: &RuntimeShared, browser: BrowserId, document_changed: bool) {
    let removed = {
        let mut state = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner());
        let keys = state.pending.iter().filter_map(|(nonce, pending)| (pending.request.browser == browser).then_some(nonce.clone())).collect::<Vec<_>>();
        keys.into_iter().filter_map(|nonce| state.pending.remove(&nonce).map(|pending| (nonce, pending.id))).collect::<Vec<_>>()
    };
    if removed.is_empty() { return; }
    let mut state = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner());
    for (nonce, id) in removed {
        state.ids.remove(&id);
        let error = if document_changed {
            CefError::ElementHandlesDocumentChanged(id)
        } else {
            CefError::ElementHandlesBrowserClosed(id)
        };
        state.results.insert(id, Err(error));
        drop(nonce);
    }
    drop(state);
    shared.wake();
}

pub(super) fn on_console_message(
    shared: &RuntimeShared,
    browser_ptr: *mut cef150::_cef_browser_t,
    browser: BrowserId,
    message_ptr: *const cef150::cef_string_t,
) -> bool {
    if !has_handles_sentinel(message_ptr) { return false; }
    let Some(nonce) = report_nonce(message_ptr, api::HANDLES_SENTINEL) else { return true; };
    let pending = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner())
        .pending.get(&nonce).filter(|pending| pending.request.browser == browser)
        .map(|pending| (pending.id, pending.start_url.clone(), pending.start_frame_identifier.clone(), pending.request.expected_document_version));
    let Some((id, start_url, start_frame, document_version)) = pending else { return true; };
    let Some(message) = (unsafe { message_ptr.as_ref() }) else { return true; };
    if message.length > ((api::MAX_ELEMENT_HANDLES * 3200) + 256) {
        finish_handles(shared, browser, id, &nonce, Err(CefError::MalformedElementHandlesReport(id)));
        return true;
    }
    let current = unsafe { super::browser_main_frame_identity(shared, browser_ptr) };
    let snapshot_version = shared.snapshots.lock().unwrap_or_else(|p| p.into_inner()).get(&browser).map(|s| s.document_version);
    if current.as_ref().is_none_or(|(url, frame)| url != &start_url || frame != &start_frame)
        || snapshot_version != Some(document_version)
    {
        finish_handles(shared, browser, id, &nonce, Err(CefError::ElementHandlesDocumentChanged(id)));
        return true;
    }
    let text = super::utf16_from_cef(message_ptr);
    let parsed = api::parse_handles_report(&text, &nonce).ok_or(CefError::MalformedElementHandlesReport(id));
    let result = parsed.and_then(|parsed| {
        if parsed.invalid_selector { return Err(CefError::InvalidElementSelector(id)); }
        let snapshot = shared.snapshots.lock().unwrap_or_else(|p| p.into_inner()).get(&browser).cloned().ok_or(CefError::UnknownBrowser(browser))?;
        Ok(api::ElementHandlesResult { browser, document_version, url: snapshot.url, mutation_gen: parsed.mutation_gen, viewport_css: parsed.viewport_css, elements: parsed.elements, is_truncated: parsed.is_truncated })
    });
    finish_handles(shared, browser, id, &nonce, result);
    true
}

fn finish_handles(shared: &RuntimeShared, browser: BrowserId, id: api::ElementHandlesRequestId, nonce: &str, result: Result<api::ElementHandlesResult, CefError>) {
    let pending = {
        let mut state = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner());
        if state.pending.get(nonce).is_none_or(|p| p.id != id || p.request.browser != browser) { return; }
        state.pending.remove(nonce)
    };
    let Some(pending) = pending else { return; };
    let result = if Instant::now() >= pending.deadline { Err(CefError::ElementHandlesTimedOut(id)) } else { result };
    let mut state = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner());
    state.ids.remove(&id);
    state.results.insert(id, result);
    drop(state);
    shared.wake();
}

fn cancel_handles_nonce(shared: &RuntimeShared, browser: BrowserId, id: api::ElementHandlesRequestId, nonce: &str, error: CefError) {
    let mut state = shared.interaction.handles.lock().unwrap_or_else(|p| p.into_inner());
    if state.pending.get(nonce).is_none_or(|pending| pending.id != id || pending.request.browser != browser) { return; }
    state.pending.remove(nonce);
    state.ids.remove(&id);
    state.results.insert(id, Err(error));
    drop(state);
    shared.wake();
}

fn validate_browser(core: &RuntimeCore, browser: BrowserId, version: u64, snapshot: &super::BrowserSnapshot) -> Result<(), CefError> {
    if snapshot.closed { return Err(CefError::UnknownBrowser(browser)); }
    if snapshot.loading { return Err(CefError::PageBrowserLoading(browser)); }
    if core.shared.close_requested.lock().unwrap_or_else(|p| p.into_inner()).contains(&browser) || core.shared.is_close_ready(browser) { return Err(CefError::PageBrowserClosing(browser)); }
    if snapshot.document_version != version { return Err(CefError::PageBrowserLoading(browser)); }
    Ok(())
}

fn has_handles_sentinel(value: *const cef150::cef_string_t) -> bool {
    if value.is_null() { return false; }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < api::HANDLES_SENTINEL.len() { return false; }
    let units = unsafe { std::slice::from_raw_parts(value.str_, api::HANDLES_SENTINEL.len()) };
    units.iter().zip(api::HANDLES_SENTINEL.bytes()).all(|(&unit, byte)| unit == u16::from(byte))
}

fn report_nonce(value: *const cef150::cef_string_t, sentinel: &str) -> Option<String> {
    if value.is_null() { return None; }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < sentinel.len()+2 { return None; }
    let units = unsafe { std::slice::from_raw_parts(value.str_, value.length) };
    if !units.iter().take(sentinel.len()).zip(sentinel.bytes()).all(|(&unit, byte)| unit == u16::from(byte)) { return None; }
    let rest=&units[sentinel.len()..]; let end=rest.iter().take(65).position(|unit| *unit==u16::from(b':'))?;
    if end==0||end>64||rest[..end].iter().any(|unit|*unit>0x7f){return None;}
    Some(String::from_utf16_lossy(&rest[..end]))
}
