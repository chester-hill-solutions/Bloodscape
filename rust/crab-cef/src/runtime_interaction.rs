//! Runtime-owned correlation and cancellation for fixed page reports/actions.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::cef150;
use crate::page_interaction as api;
use crate::runtime::{BrowserId, CefError, PageActionRefusal, RuntimeCore, RuntimeShared};

static NEXT_HANDLES_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_DOM_OUTLINE_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_SCROLL_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_ACTION_ID: AtomicU64 = AtomicU64::new(1);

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

struct PendingDomOutline {
    id: api::DomOutlineRequestId,
    request: api::DomOutlineRequest,
    nonce: String,
    start_url: String,
    start_frame_identifier: String,
    deadline: Instant,
}

#[derive(Default)]
struct DomOutlinesState {
    pending: HashMap<String, PendingDomOutline>,
    ids: HashMap<api::DomOutlineRequestId, String>,
    results: HashMap<api::DomOutlineRequestId, Result<api::DomOutlineResult, CefError>>,
}

#[derive(Clone)]
struct PendingScroll {
    id: api::ScrollRequestId,
    request: api::ScrollRequest,
    nonce: String,
    start_url: String,
    deadline: Instant,
    stage: ScrollStage,
}

#[derive(Clone)]
enum ScrollStage {
    ReadPoint,
    /// Chrome may apply the wheel on the compositor after input returns, so the
    /// position is read after one bounded settle instead of immediately.
    Settle {
        until: Instant,
    },
    ReadPosition,
}

#[derive(Default)]
struct ScrollsState {
    pending: HashMap<String, PendingScroll>,
    ids: HashMap<api::ScrollRequestId, String>,
    reports: HashMap<String, Result<api::ScrollConsoleReport, CefError>>,
    results: HashMap<api::ScrollRequestId, Result<api::ScrollResult, CefError>>,
}

#[derive(Clone)]
enum ActionStage {
    StartSelectOption,
    ResolveHandle {
        nonce: String,
    },
    CaptureSelectBefore {
        nonce: String,
        result: api::PageActionResult,
    },
    WaitSelectOption {
        nonce: String,
        result: api::PageActionResult,
        before: Option<api::ParsedActionSnapshot>,
    },
    WaitScrollIntoView {
        nonce: String,
        element: api::ElementHandle,
    },
    CaptureAfter {
        nonce: String,
        result: api::PageActionResult,
        before: api::ParsedActionSnapshot,
    },
}

#[derive(Clone)]
struct PendingAction {
    id: api::PageActionRequestId,
    request: api::PageActionRequest,
    nonce: String,
    start_url: String,
    started_at: Instant,
    deadline: Instant,
    stage: ActionStage,
}

#[derive(Default)]
struct ActionsState {
    pending: HashMap<api::PageActionRequestId, PendingAction>,
    reports: HashMap<String, Result<api::ParsedBox, CefError>>,
    diff_reports: HashMap<String, Result<api::ParsedActionSnapshot, CefError>>,
    selection_reports: HashMap<String, Result<api::SelectOptionReport, CefError>>,
    scroll_into_view_reports: HashMap<String, Result<api::ParsedScrollIntoView, CefError>>,
    results: HashMap<api::PageActionRequestId, Result<api::PageActionResult, CefError>>,
}

pub(super) struct InteractionShared {
    handles: Mutex<HandlesState>,
    dom_outlines: Mutex<DomOutlinesState>,
    scrolls: Mutex<ScrollsState>,
    actions: Mutex<ActionsState>,
}

impl Default for InteractionShared {
    fn default() -> Self {
        Self {
            handles: Mutex::new(HandlesState::default()),
            dom_outlines: Mutex::new(DomOutlinesState::default()),
            scrolls: Mutex::new(ScrollsState::default()),
            actions: Mutex::new(ActionsState::default()),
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
    let browser = core
        .browsers
        .get(&request.browser)
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let snapshot = core
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let id = api::ElementHandlesRequestId(NEXT_HANDLES_ID.fetch_add(1, Ordering::Relaxed));
    validate_browser(
        core,
        request.browser,
        request.expected_document_version,
        &snapshot,
    )
    .map_err(|refusal| match refusal {
        BrowserRefusal::Closed => CefError::UnknownBrowser(request.browser),
        BrowserRefusal::Loading => CefError::PageBrowserLoading(request.browser),
        BrowserRefusal::Closing => CefError::PageBrowserClosing(request.browser),
        BrowserRefusal::DocumentChanged => CefError::ElementHandlesDocumentChanged(id),
    })?;
    let get_frame = browser
        .cef_browser
        .as_ref()
        .get_main_frame
        .ok_or(CefError::BrowserCreationFailed)?;
    let frame = super::OwnedCef::new(unsafe { get_frame(browser.cef_browser.as_ptr()) })
        .ok_or(CefError::BrowserCreationFailed)?;
    let frame_ref = frame.as_ref();
    if frame_ref
        .is_valid
        .is_none_or(|f| unsafe { f(frame.as_ptr()) } == 0)
        || frame_ref
            .is_main
            .is_none_or(|f| unsafe { f(frame.as_ptr()) } == 0)
    {
        return Err(CefError::BrowserCreationFailed);
    }
    let (start_url, start_frame_identifier) =
        unsafe { super::frame_identity(&core.shared, frame.as_ptr()) }
            .ok_or(CefError::BrowserCreationFailed)?;
    let nonce = format!(
        "{:x}-{:x}-{:x}",
        std::process::id(),
        request.browser.0,
        id.0
    );
    let script = api::handles_script(
        &nonce,
        request.max_handles,
        request.scope_selector.as_deref(),
    );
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
    core.shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .insert(nonce.clone(), pending);
    core.shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .ids
        .insert(id, nonce);
    let Some(execute) = frame_ref.execute_java_script else {
        cancel_handles_nonce(
            &core.shared,
            request.browser,
            id,
            &format!(
                "{:x}-{:x}-{:x}",
                std::process::id(),
                request.browser.0,
                id.0
            ),
            CefError::BrowserCreationFailed,
        );
        return Err(CefError::BrowserCreationFailed);
    };
    unsafe { execute(frame.as_ptr(), &mut script_raw, &mut source_raw, 1) };
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn begin_dom_outline(
    core: &mut RuntimeCore,
    request: api::DomOutlineRequest,
) -> Result<api::DomOutlineRequestId, CefError> {
    if !api::validate_dom_outline_request(&request) {
        return Err(CefError::Native(
            "DOM outline request is outside its bounds".into(),
        ));
    }
    let browser = core
        .browsers
        .get(&request.browser)
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let snapshot = core
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let id = api::DomOutlineRequestId(NEXT_DOM_OUTLINE_ID.fetch_add(1, Ordering::Relaxed));
    validate_browser(
        core,
        request.browser,
        request.expected_document_version,
        &snapshot,
    )
    .map_err(|refusal| match refusal {
        BrowserRefusal::Closed => CefError::UnknownBrowser(request.browser),
        BrowserRefusal::Loading => CefError::PageBrowserLoading(request.browser),
        BrowserRefusal::Closing => CefError::PageBrowserClosing(request.browser),
        BrowserRefusal::DocumentChanged => {
            CefError::Native("page document changed before DOM outline read".into())
        }
    })?;
    let get_frame = browser
        .cef_browser
        .as_ref()
        .get_main_frame
        .ok_or(CefError::BrowserCreationFailed)?;
    let frame = super::OwnedCef::new(unsafe { get_frame(browser.cef_browser.as_ptr()) })
        .ok_or(CefError::BrowserCreationFailed)?;
    let frame_ref = frame.as_ref();
    if frame_ref
        .is_valid
        .is_none_or(|f| unsafe { f(frame.as_ptr()) } == 0)
        || frame_ref
            .is_main
            .is_none_or(|f| unsafe { f(frame.as_ptr()) } == 0)
    {
        return Err(CefError::BrowserCreationFailed);
    }
    let (start_url, start_frame_identifier) =
        unsafe { super::frame_identity(&core.shared, frame.as_ptr()) }
            .ok_or(CefError::BrowserCreationFailed)?;
    let nonce = format!(
        "o-{:x}-{:x}-{:x}",
        std::process::id(),
        request.browser.0,
        id.0
    );
    let script = api::dom_outline_script(&nonce, request.max_nodes);
    let mut script = super::Utf16::new(&script);
    let mut source = super::Utf16::new("crab-cef-internal://dom-outline");
    let mut script_raw = script.raw();
    let mut source_raw = source.raw();
    let pending = PendingDomOutline {
        id,
        deadline: Instant::now() + request.timeout,
        request: request.clone(),
        nonce: nonce.clone(),
        start_url,
        start_frame_identifier,
    };
    core.shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .insert(nonce.clone(), pending);
    core.shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .ids
        .insert(id, nonce);
    let Some(execute) = frame_ref.execute_java_script else {
        cancel_dom_outline_nonce(
            &core.shared,
            request.browser,
            id,
            &format!(
                "o-{:x}-{:x}-{:x}",
                std::process::id(),
                request.browser.0,
                id.0
            ),
            CefError::BrowserCreationFailed,
        );
        return Err(CefError::BrowserCreationFailed);
    };
    unsafe { execute(frame.as_ptr(), &mut script_raw, &mut source_raw, 1) };
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn begin_scroll(
    core: &mut RuntimeCore,
    request: api::ScrollRequest,
) -> Result<api::ScrollRequestId, CefError> {
    if !api::validate_scroll_request(&request) {
        return Err(CefError::InvalidPageScrollRequest);
    }
    let snapshot = core
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let id = api::ScrollRequestId(NEXT_SCROLL_ID.fetch_add(1, Ordering::Relaxed));
    validate_browser(
        core,
        request.browser,
        request.expected_document_version,
        &snapshot,
    )
    .map_err(|refusal| match refusal {
        BrowserRefusal::Closed => CefError::UnknownBrowser(request.browser),
        BrowserRefusal::Loading => CefError::PageBrowserLoading(request.browser),
        BrowserRefusal::Closing => CefError::PageBrowserClosing(request.browser),
        BrowserRefusal::DocumentChanged => CefError::PageScrollDocumentChanged(id),
    })?;
    let browser = core
        .browsers
        .get(&request.browser)
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let frame = super::OwnedCef::new(unsafe {
        browser
            .cef_browser
            .as_ref()
            .get_main_frame
            .ok_or(CefError::BrowserCreationFailed)?(browser.cef_browser.as_ptr())
    })
    .ok_or(CefError::BrowserCreationFailed)?;
    let (start_url, _) = unsafe { super::frame_identity(&core.shared, frame.as_ptr()) }
        .ok_or(CefError::BrowserCreationFailed)?;
    let nonce = format!(
        "s-{:x}-{:x}-{:x}",
        std::process::id(),
        request.browser.0,
        id.0
    );
    let pending = PendingScroll {
        id,
        request: request.clone(),
        nonce: nonce.clone(),
        start_url,
        deadline: Instant::now() + request.timeout,
        stage: ScrollStage::ReadPoint,
    };
    {
        let mut state = core
            .shared
            .interaction
            .scrolls
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        state.pending.insert(nonce.clone(), pending);
        state.ids.insert(id, nonce.clone());
    }
    let script = api::scroll_point_script(&nonce);
    execute_script(
        frame.as_ptr(),
        &script,
        "crab-cef-internal://page-scroll-point",
    )?;
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn poll_scroll(
    core: &mut RuntimeCore,
    id: api::ScrollRequestId,
) -> Result<Option<api::ScrollResult>, CefError> {
    let shared = core.shared.clone();
    let shared = &*shared;
    if let Some(result) = shared
        .interaction
        .scrolls
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
    {
        return result.map(Some);
    }
    let pending = {
        let state = shared
            .interaction
            .scrolls
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        state
            .ids
            .get(&id)
            .and_then(|nonce| state.pending.get(nonce))
            .cloned()
    }
    .ok_or(CefError::UnknownPageScroll(id))?;
    if Instant::now() >= pending.deadline {
        fail_scroll(shared, id, CefError::PageScrollTimedOut(id));
        return Err(CefError::PageScrollTimedOut(id));
    }
    let snapshot = shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&pending.request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
    if snapshot.document_version != pending.request.expected_document_version
        || snapshot.url != pending.start_url
        || snapshot.closed
    {
        fail_scroll(shared, id, CefError::PageScrollDocumentChanged(id));
        return Err(CefError::PageScrollDocumentChanged(id));
    }
    match pending.stage.clone() {
        ScrollStage::ReadPoint => {
            let report = shared
                .interaction
                .scrolls
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .reports
                .remove(&pending.nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            let api::ScrollConsoleReport::Point { x, y } = report? else {
                fail_scroll(shared, id, CefError::MalformedPageScrollReport(id));
                return Err(CefError::MalformedPageScrollReport(id));
            };
            let browser = core
                .browsers
                .get(&pending.request.browser)
                .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
            let host = super::OwnedCef::new(unsafe {
                browser
                    .cef_browser
                    .as_ref()
                    .get_host
                    .ok_or(CefError::BrowserCreationFailed)?(
                    browser.cef_browser.as_ptr()
                )
            })
            .ok_or(CefError::BrowserCreationFailed)?;
            // The script measured the point in CSS pixels, so zoom maps it and
            // the deltas to view DIP, then `SendMouseWheelEvent` delivers one
            // wheel. There is no browser-protocol session on any agent tab.
            let zoom = super::observe_cef_host(host.as_ref(), host.as_ptr())
                .ok()
                .and_then(|(_, zoom)| zoom)
                .unwrap_or(1.0);
            let event = crate::osr::OsrMouseEvent::new(
                crate::osr::view_dip(x, zoom),
                crate::osr::view_dip(y, zoom),
            );
            let delta_x = crate::osr::wheel_delta(pending.request.delta_x, zoom);
            let delta_y = crate::osr::wheel_delta(pending.request.delta_y, zoom);
            if let Err(error) =
                super::send_osr_wheel(core, pending.request.browser, event, delta_x, delta_y)
            {
                fail_scroll(shared, id, error.clone());
                return Err(error);
            }
            // The compositor may apply the wheel after the input returns, so
            // read the position after one bounded settle.
            let until = Instant::now() + Duration::from_millis(120);
            set_scroll_stage(shared, id, ScrollStage::Settle { until });
            shared.schedule_work(121);
            Ok(None)
        }
        ScrollStage::Settle { until } => {
            let now = Instant::now();
            if now < until {
                let remaining = until.saturating_duration_since(now).as_millis() as i64;
                shared.schedule_work(remaining + 1);
                return Ok(None);
            }
            let browser = core
                .browsers
                .get(&pending.request.browser)
                .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
            let frame = super::OwnedCef::new(unsafe {
                browser
                    .cef_browser
                    .as_ref()
                    .get_main_frame
                    .ok_or(CefError::BrowserCreationFailed)?(
                    browser.cef_browser.as_ptr()
                )
            })
            .ok_or(CefError::BrowserCreationFailed)?;
            let script = api::scroll_position_script(&pending.nonce);
            execute_script(
                frame.as_ptr(),
                &script,
                "crab-cef-internal://page-scroll-position",
            )?;
            set_scroll_stage(shared, id, ScrollStage::ReadPosition);
            shared.schedule_work(0);
            Ok(None)
        }
        ScrollStage::ReadPosition => {
            let report = shared
                .interaction
                .scrolls
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .reports
                .remove(&pending.nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            let api::ScrollConsoleReport::Position(scroll) = report? else {
                fail_scroll(shared, id, CefError::MalformedPageScrollReport(id));
                return Err(CefError::MalformedPageScrollReport(id));
            };
            let result = api::ScrollResult {
                browser: pending.request.browser,
                document_version: pending.request.expected_document_version,
                url: pending.start_url.clone(),
                delta_x: pending.request.delta_x,
                delta_y: pending.request.delta_y,
                scroll,
            };
            complete_scroll(shared, id, Ok(result));
            Ok(Some(
                shared
                    .interaction
                    .scrolls
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .results
                    .remove(&id)
                    .expect("completed scroll result")
                    .unwrap(),
            ))
        }
    }
}

pub(super) fn cancel_scroll(
    core: &mut RuntimeCore,
    id: api::ScrollRequestId,
) -> Result<(), CefError> {
    let pending = {
        let mut state = core
            .shared
            .interaction
            .scrolls
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        state
            .ids
            .remove(&id)
            .and_then(|nonce| state.pending.remove(&nonce))
    };
    if pending.is_none() {
        if core
            .shared
            .interaction
            .scrolls
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .results
            .remove(&id)
            .is_some()
        {
            return Ok(());
        }
        return Err(CefError::UnknownPageScroll(id));
    }
    let shared = core.shared.clone();
    complete_scroll(&shared, id, Err(CefError::PageScrollCancelled(id)));
    Ok(())
}

fn set_scroll_stage(shared: &RuntimeShared, id: api::ScrollRequestId, stage: ScrollStage) {
    let mut state = shared
        .interaction
        .scrolls
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    if let Some(nonce) = state.ids.get(&id).cloned() {
        if let Some(pending) = state.pending.get_mut(&nonce) {
            pending.stage = stage;
        }
    }
    drop(state);
    shared.wake();
}

fn complete_scroll(
    shared: &RuntimeShared,
    id: api::ScrollRequestId,
    result: Result<api::ScrollResult, CefError>,
) {
    let mut state = shared
        .interaction
        .scrolls
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    state.results.insert(id, result);
    if let Some(nonce) = state.ids.remove(&id) {
        state.pending.remove(&nonce);
    }
    drop(state);
    shared.wake();
}

fn fail_scroll(shared: &RuntimeShared, id: api::ScrollRequestId, error: CefError) {
    complete_scroll(shared, id, Err(error));
}

pub(super) fn begin_action(
    core: &mut RuntimeCore,
    request: api::PageActionRequest,
) -> Result<api::PageActionRequestId, CefError> {
    if !api::validate_action_request(&request) {
        return Err(CefError::InvalidPageActionRequest);
    }
    let snapshot = core
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let id = api::PageActionRequestId(NEXT_ACTION_ID.fetch_add(1, Ordering::Relaxed));
    validate_browser(
        core,
        request.browser,
        request.expected_document_version,
        &snapshot,
    )
    .map_err(|refusal| match refusal {
        BrowserRefusal::Closed => CefError::UnknownBrowser(request.browser),
        BrowserRefusal::Loading => CefError::PageActionDocumentChanged(id),
        BrowserRefusal::Closing => CefError::PageBrowserClosing(request.browser),
        BrowserRefusal::DocumentChanged => CefError::PageActionDocumentChanged(id),
    })?;
    // The CDP page-action path is gone (R10 OSR-8a). `click`, `fill` and
    // `press_key` on an agent tab resolve a handle and send trusted native input
    // in `crab-app`, and every connection-owned tab is windowless. Only the two
    // verbs with a CEF JavaScript report still enter here.
    if !core.shared.is_osr_browser(request.browser) {
        return Err(CefError::Native(
            "windowed page actions were removed with CDP; agent tabs are windowless (R10 OSR-8a)"
                .into(),
        ));
    }
    if !matches!(
        request.action,
        api::PageAction::SelectOption { .. } | api::PageAction::ScrollIntoView { .. }
    ) {
        return Err(CefError::Native(
            "this page action needs the off-screen native input path, not a scripted action".into(),
        ));
    }
    let browser = core
        .browsers
        .get(&request.browser)
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let get_frame = browser
        .cef_browser
        .as_ref()
        .get_main_frame
        .ok_or(CefError::BrowserCreationFailed)?;
    let frame = super::OwnedCef::new(unsafe { get_frame(browser.cef_browser.as_ptr()) })
        .ok_or(CefError::BrowserCreationFailed)?;
    let (start_url, _start_frame_identifier) =
        unsafe { super::frame_identity(&core.shared, frame.as_ptr()) }
            .ok_or(CefError::BrowserCreationFailed)?;
    {
        let actions = core
            .shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if actions
            .pending
            .values()
            .any(|pending| pending.request.browser == request.browser)
        {
            return Err(CefError::PageActionBusy(request.browser));
        }
    }
    let nonce = format!(
        "a-{:x}-{:x}-{:x}",
        std::process::id(),
        request.browser.0,
        id.0
    );
    let started_at = Instant::now();
    let pending = PendingAction {
        id,
        deadline: started_at + request.timeout,
        request: request.clone(),
        nonce: nonce.clone(),
        start_url,
        started_at,
        stage: if matches!(request.action, api::PageAction::SelectOption { .. }) {
            ActionStage::StartSelectOption
        } else {
            ActionStage::ResolveHandle {
                nonce: nonce.clone(),
            }
        },
    };
    core.shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .insert(id, pending);
    if matches!(request.action, api::PageAction::ScrollIntoView { .. }) {
        let script = api::resolve_handle_script(&nonce, action_handle(&request.action));
        if let Err(error) = execute_script(
            frame.as_ptr(),
            &script,
            "crab-cef-internal://scroll-into-view-target",
        ) {
            core.shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .pending
                .remove(&id);
            return Err(error);
        }
    }
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn poll_action(
    core: &mut RuntimeCore,
    id: api::PageActionRequestId,
) -> Result<Option<api::PageActionResult>, CefError> {
    let shared = core.shared.clone();
    let shared = &*shared;
    if let Some(result) = shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
    {
        return result.map(Some);
    }
    let pending = shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .get(&id)
        .cloned()
        .ok_or(CefError::UnknownPageAction(id))?;
    if Instant::now() >= pending.deadline {
        fail_action(core, id, CefError::PageActionTimedOut(id));
        return Err(CefError::PageActionTimedOut(id));
    }
    let snapshot = shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&pending.request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
    if snapshot.document_version != pending.request.expected_document_version
        || snapshot.url != pending.start_url
        || snapshot.closed
    {
        fail_action(core, id, CefError::PageActionDocumentChanged(id));
        return Err(CefError::PageActionDocumentChanged(id));
    }
    match pending.stage.clone() {
        ActionStage::ResolveHandle { nonce } => {
            let report = shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .reports
                .remove(&nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            let report = report?;
            let Some(element) = report.element else {
                fail_action(core, id, CefError::PageActionNoSuchHandle(id));
                return Err(CefError::PageActionNoSuchHandle(id));
            };
            // `scroll_into_view` is the only action that resolves a handle here.
            let browser = core
                .browsers
                .get(&pending.request.browser)
                .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
            let frame = super::OwnedCef::new(unsafe {
                browser
                    .cef_browser
                    .as_ref()
                    .get_main_frame
                    .ok_or(CefError::BrowserCreationFailed)?(
                    browser.cef_browser.as_ptr()
                )
            })
            .ok_or(CefError::BrowserCreationFailed)?;
            let script =
                api::scroll_into_view_script(&nonce, action_handle(&pending.request.action));
            execute_script(
                frame.as_ptr(),
                &script,
                "crab-cef-internal://scroll-into-view",
            )?;
            set_action_stage(
                shared,
                id,
                ActionStage::WaitScrollIntoView {
                    nonce: pending.nonce.clone(),
                    element,
                },
            );
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::WaitScrollIntoView { nonce, element } => {
            let report = shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .scroll_into_view_reports
                .remove(&nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            let report = report?;
            if !report.found {
                let error = CefError::PageActionNoSuchHandle(id);
                fail_action(core, id, error.clone());
                return Err(error);
            }
            let point = (
                report.box_css.x + report.box_css.width / 2.0,
                report.box_css.y + report.box_css.height / 2.0,
            );
            let mut result = input_placeholder(&pending, point);
            result.role = element.role;
            result.box_css = Some(report.box_css);
            result.in_viewport = Some(report.in_viewport);
            result.scroll = Some(report.scroll);
            result.delivered = true;
            complete_action(shared, id, Ok(result));
            Ok(Some(
                shared
                    .interaction
                    .actions
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .results
                    .remove(&id)
                    .expect("completed action result")
                    .unwrap(),
            ))
        }
        ActionStage::CaptureAfter {
            nonce,
            mut result,
            before,
        } => {
            let snapshot = shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .diff_reports
                .remove(&nonce);
            let Some(snapshot) = snapshot else {
                return Ok(None);
            };
            let snapshot = snapshot?;
            result.diff = Some(api::compare_action_snapshots(
                before,
                snapshot,
                pending
                    .started_at
                    .elapsed()
                    .as_millis()
                    .min(u64::MAX as u128) as u64,
            ));
            complete_action(shared, id, Ok(result));
            Ok(Some(
                shared
                    .interaction
                    .actions
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .results
                    .remove(&id)
                    .expect("completed action result")
                    .unwrap(),
            ))
        }
        ActionStage::StartSelectOption => {
            let result = input_placeholder(&pending, (0.0, 0.0));
            if pending.request.include_diff {
                let browser = core
                    .browsers
                    .get(&pending.request.browser)
                    .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
                let frame = super::OwnedCef::new(unsafe {
                    browser
                        .cef_browser
                        .as_ref()
                        .get_main_frame
                        .ok_or(CefError::BrowserCreationFailed)?(
                        browser.cef_browser.as_ptr()
                    )
                })
                .ok_or(CefError::BrowserCreationFailed)?;
                let script = api::action_snapshot_script(&pending.nonce);
                execute_script(
                    frame.as_ptr(),
                    &script,
                    "crab-cef-internal://select-diff-before",
                )?;
                set_action_stage(
                    shared,
                    id,
                    ActionStage::CaptureSelectBefore {
                        nonce: pending.nonce.clone(),
                        result,
                    },
                );
                shared.schedule_work(0);
                return Ok(None);
            }
            execute_select_option(core, &pending)?;
            set_action_stage(
                shared,
                id,
                ActionStage::WaitSelectOption {
                    nonce: pending.nonce.clone(),
                    result,
                    before: None,
                },
            );
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::CaptureSelectBefore { nonce, result } => {
            let snapshot = shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .diff_reports
                .remove(&nonce);
            let Some(snapshot) = snapshot else {
                return Ok(None);
            };
            let snapshot = snapshot?;
            execute_select_option(core, &pending)?;
            set_action_stage(
                shared,
                id,
                ActionStage::WaitSelectOption {
                    nonce,
                    result,
                    before: Some(snapshot),
                },
            );
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::WaitSelectOption {
            nonce,
            mut result,
            before,
        } => {
            let report = shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .selection_reports
                .remove(&nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            let report = report?;
            match api::classify_selection(&report.status) {
                api::SelectionOutcome::Selected => {}
                api::SelectionOutcome::NoSuchTarget => {
                    fail_action(core, id, CefError::PageActionNoSuchHandle(id));
                    return Err(CefError::PageActionNoSuchHandle(id));
                }
                api::SelectionOutcome::Refused => {
                    let error = CefError::PageActionRefused(id, PageActionRefusal::NotActionable);
                    fail_action(core, id, error.clone());
                    return Err(error);
                }
                api::SelectionOutcome::Unknown => {
                    let error = CefError::Native("select_option did not report a selection".into());
                    fail_action(core, id, error.clone());
                    return Err(error);
                }
            }
            result.selection = Some(report);
            result.delivered = true;
            if let Some(before) = before {
                let browser = core
                    .browsers
                    .get(&pending.request.browser)
                    .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
                let frame = super::OwnedCef::new(unsafe {
                    browser
                        .cef_browser
                        .as_ref()
                        .get_main_frame
                        .ok_or(CefError::BrowserCreationFailed)?(
                        browser.cef_browser.as_ptr()
                    )
                })
                .ok_or(CefError::BrowserCreationFailed)?;
                let script = api::action_snapshot_script(&pending.nonce);
                execute_script(
                    frame.as_ptr(),
                    &script,
                    "crab-cef-internal://select-diff-after",
                )?;
                set_action_stage(
                    shared,
                    id,
                    ActionStage::CaptureAfter {
                        nonce: pending.nonce,
                        result,
                        before,
                    },
                );
                shared.schedule_work(0);
                return Ok(None);
            }
            complete_action(shared, id, Ok(result));
            Ok(Some(
                shared
                    .interaction
                    .actions
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .results
                    .remove(&id)
                    .expect("completed action result")
                    .unwrap(),
            ))
        }
    }
}

fn input_placeholder(pending: &PendingAction, point: (f64, f64)) -> api::PageActionResult {
    api::PageActionResult {
        browser: pending.request.browser,
        document_version: pending.request.expected_document_version,
        url: pending.start_url.clone(),
        handle: action_handle(&pending.request.action).to_owned(),
        role: String::new(),
        point_css: point,
        click_count: 0,
        character_count: 0,
        key: None,
        modifiers: 0,
        selection: None,
        box_css: None,
        in_viewport: None,
        scroll: None,
        delivered: false,
        diff: None,
    }
}

fn execute_select_option(core: &RuntimeCore, pending: &PendingAction) -> Result<(), CefError> {
    let api::PageAction::SelectOption { target, choice } = &pending.request.action else {
        return Err(CefError::InvalidPageActionRequest);
    };
    let browser = core
        .browsers
        .get(&pending.request.browser)
        .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
    let frame = super::OwnedCef::new(unsafe {
        browser
            .cef_browser
            .as_ref()
            .get_main_frame
            .ok_or(CefError::BrowserCreationFailed)?(browser.cef_browser.as_ptr())
    })
    .ok_or(CefError::BrowserCreationFailed)?;
    let script = api::select_option_script(&pending.nonce, target, choice);
    execute_script(frame.as_ptr(), &script, "crab-cef-internal://select-option")
}

pub(super) fn cancel_action(
    core: &mut RuntimeCore,
    id: api::PageActionRequestId,
) -> Result<(), CefError> {
    let pending = core
        .shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .remove(&id);
    let Some(_pending) = pending else {
        if core
            .shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .results
            .remove(&id)
            .is_some()
        {
            return Ok(());
        }
        return Err(CefError::UnknownPageAction(id));
    };
    complete_action(&core.shared, id, Err(CefError::PageActionCancelled(id)));
    Ok(())
}

pub(super) fn poll_handles(
    shared: &RuntimeShared,
    id: api::ElementHandlesRequestId,
) -> Result<Option<api::ElementHandlesResult>, CefError> {
    if let Some(result) = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
    {
        return result.map(Some);
    }
    if shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .ids
        .contains_key(&id)
    {
        return Ok(None);
    }
    Err(CefError::UnknownElementHandlesRequest(id))
}

pub(super) fn cancel_handles(
    shared: &RuntimeShared,
    id: api::ElementHandlesRequestId,
) -> Result<(), CefError> {
    let nonce = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .ids
        .remove(&id);
    if let Some(nonce) = nonce {
        shared
            .interaction
            .handles
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .pending
            .remove(&nonce);
        shared
            .interaction
            .handles
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .results
            .insert(id, Err(CefError::ElementHandlesCancelled(id)));
        shared.wake();
        return Ok(());
    }
    if shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
        .is_some()
    {
        return Ok(());
    }
    Err(CefError::UnknownElementHandlesRequest(id))
}

pub(super) fn poll_dom_outline(
    shared: &RuntimeShared,
    id: api::DomOutlineRequestId,
) -> Result<Option<api::DomOutlineResult>, CefError> {
    if let Some(result) = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
    {
        return result.map(Some);
    }
    if shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .ids
        .contains_key(&id)
    {
        return Ok(None);
    }
    Err(CefError::Native("unknown DOM outline request".into()))
}

pub(super) fn cancel_dom_outline(
    shared: &RuntimeShared,
    id: api::DomOutlineRequestId,
) -> Result<(), CefError> {
    let nonce = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .ids
        .remove(&id);
    if let Some(nonce) = nonce {
        shared
            .interaction
            .dom_outlines
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .pending
            .remove(&nonce);
        shared
            .interaction
            .dom_outlines
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .results
            .insert(
                id,
                Err(CefError::Native("DOM outline request was cancelled".into())),
            );
        shared.wake();
        return Ok(());
    }
    if shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
        .is_some()
    {
        return Ok(());
    }
    Err(CefError::Native("unknown DOM outline request".into()))
}

pub(super) fn expire(shared: &RuntimeShared, now: Instant) {
    let expired = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .filter_map(|pending| {
            (pending.deadline <= now).then_some((
                pending.nonce.clone(),
                pending.request.browser,
                pending.id,
            ))
        })
        .collect::<Vec<_>>();
    for (nonce, browser, id) in expired {
        cancel_handles_nonce(
            shared,
            browser,
            id,
            &nonce,
            CefError::ElementHandlesTimedOut(id),
        );
    }
    let expired = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .filter_map(|pending| {
            (pending.deadline <= now).then_some((
                pending.nonce.clone(),
                pending.request.browser,
                pending.id,
            ))
        })
        .collect::<Vec<_>>();
    for (nonce, browser, id) in expired {
        cancel_dom_outline_nonce(
            shared,
            browser,
            id,
            &nonce,
            CefError::Native("DOM outline report timed out".into()),
        );
    }
    let expired = shared
        .interaction
        .scrolls
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .filter_map(|pending| (pending.deadline <= now).then_some(pending.id))
        .collect::<Vec<_>>();
    for id in expired {
        fail_scroll(shared, id, CefError::PageScrollTimedOut(id));
    }
}

pub(super) fn next_delay(shared: &RuntimeShared, now: Instant) -> Option<Duration> {
    let handles = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .map(|pending| pending.deadline.saturating_duration_since(now))
        .min();
    let outlines = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .map(|pending| pending.deadline.saturating_duration_since(now))
        .min();
    let scrolls = shared
        .interaction
        .scrolls
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .map(|pending| pending.deadline.saturating_duration_since(now))
        .min();
    handles.into_iter().chain(outlines).chain(scrolls).min()
}

pub(super) fn cancel_browser(shared: &RuntimeShared, browser: BrowserId, document_changed: bool) {
    let removed_handles = {
        let mut state = shared
            .interaction
            .handles
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let keys = state
            .pending
            .iter()
            .filter_map(|(nonce, pending)| {
                (pending.request.browser == browser).then_some(nonce.clone())
            })
            .collect::<Vec<_>>();
        keys.into_iter()
            .filter_map(|nonce| {
                state
                    .pending
                    .remove(&nonce)
                    .map(|pending| (nonce, pending.id))
            })
            .collect::<Vec<_>>()
    };
    let removed_outlines = {
        let mut state = shared
            .interaction
            .dom_outlines
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let keys = state
            .pending
            .iter()
            .filter_map(|(nonce, pending)| {
                (pending.request.browser == browser).then_some(nonce.clone())
            })
            .collect::<Vec<_>>();
        keys.into_iter()
            .filter_map(|nonce| {
                state
                    .pending
                    .remove(&nonce)
                    .map(|pending| (nonce, pending.id))
            })
            .collect::<Vec<_>>()
    };
    let removed_scrolls = {
        let mut state = shared
            .interaction
            .scrolls
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        let keys = state
            .pending
            .iter()
            .filter_map(|(nonce, pending)| {
                (pending.request.browser == browser).then_some(nonce.clone())
            })
            .collect::<Vec<_>>();
        keys.into_iter()
            .filter_map(|nonce| {
                state
                    .pending
                    .remove(&nonce)
                    .map(|pending| (nonce, pending.id))
            })
            .collect::<Vec<_>>()
    };
    if removed_handles.is_empty() && removed_outlines.is_empty() && removed_scrolls.is_empty() {
        return;
    }
    let mut state = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    for (nonce, id) in removed_handles {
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
    let mut state = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    for (nonce, id) in removed_outlines {
        state.ids.remove(&id);
        let error = if document_changed {
            CefError::Native("page document changed during DOM outline read".into())
        } else {
            CefError::Native("browser closed during DOM outline read".into())
        };
        state.results.insert(id, Err(error));
        drop(nonce);
    }
    drop(state);
    let mut state = shared
        .interaction
        .scrolls
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    for (_nonce, id) in removed_scrolls {
        state.ids.remove(&id);
        let error = if document_changed {
            CefError::PageScrollDocumentChanged(id)
        } else {
            CefError::Native("browser closed during page scroll".into())
        };
        state.results.insert(id, Err(error));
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
    if has_sentinel(message_ptr, api::DOM_OUTLINE_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::DOM_OUTLINE_SENTINEL) else {
            return true;
        };
        let pending = shared
            .interaction
            .dom_outlines
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .pending
            .get(&nonce)
            .filter(|pending| pending.request.browser == browser)
            .map(|pending| {
                (
                    pending.id,
                    pending.start_url.clone(),
                    pending.start_frame_identifier.clone(),
                    pending.request.expected_document_version,
                    pending.request.max_nodes,
                )
            });
        let Some((id, start_url, start_frame, document_version, max_nodes)) = pending else {
            return true;
        };
        let Some(message) = (unsafe { message_ptr.as_ref() }) else {
            return true;
        };
        if message.length > ((max_nodes * 3_200) + 4_096) {
            finish_dom_outline(
                shared,
                browser,
                id,
                &nonce,
                Err(CefError::Native(
                    "DOM outline report exceeded its complete-message bound".into(),
                )),
            );
            return true;
        }
        let current = unsafe { super::browser_main_frame_identity(shared, browser_ptr) };
        let snapshot_version = shared
            .snapshots
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&browser)
            .map(|snapshot| snapshot.document_version);
        if current
            .as_ref()
            .is_none_or(|(url, frame)| url != &start_url || frame != &start_frame)
            || snapshot_version != Some(document_version)
        {
            finish_dom_outline(
                shared,
                browser,
                id,
                &nonce,
                Err(CefError::Native(
                    "page document changed during DOM outline read".into(),
                )),
            );
            return true;
        }
        let text = super::utf16_from_cef(message_ptr);
        let result = match api::parse_dom_outline_report(
            &text,
            &nonce,
            max_nodes,
            browser,
            document_version,
        ) {
            Some(report) if report.url.as_deref().is_none_or(|url| url == start_url) => Ok(report),
            _ => Err(CefError::Native(
                "DOM outline report was malformed or changed its URL".into(),
            )),
        };
        finish_dom_outline(shared, browser, id, &nonce, result);
        return true;
    }
    if has_sentinel(message_ptr, api::SCROLL_INTO_VIEW_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::SCROLL_INTO_VIEW_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_scroll_into_view_report(&text, &nonce);
        let mut state = shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if let Some(id) = state
            .pending
            .values()
            .find(|pending| pending.nonce == nonce && pending.request.browser == browser)
            .map(|pending| pending.id)
        {
            state
                .scroll_into_view_reports
                .insert(nonce, parsed.ok_or(CefError::MalformedPageActionReport(id)));
        }
        drop(state);
        shared.wake();
        return true;
    }
    if has_sentinel(message_ptr, api::SCROLL_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::SCROLL_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_scroll_report(&text, &nonce);
        let mut state = shared
            .interaction
            .scrolls
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if let Some(id) = state
            .pending
            .values()
            .find(|pending| pending.nonce == nonce && pending.request.browser == browser)
            .map(|pending| pending.id)
        {
            state
                .reports
                .insert(nonce, parsed.ok_or(CefError::MalformedPageScrollReport(id)));
        }
        drop(state);
        shared.wake();
        return true;
    }
    if has_sentinel(message_ptr, api::SELECT_OPTION_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::SELECT_OPTION_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_select_option_report(&text, &nonce);
        let mut state = shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if let Some(id) = state
            .pending
            .values()
            .find(|pending| pending.nonce == nonce && pending.request.browser == browser)
            .map(|pending| pending.id)
        {
            state
                .selection_reports
                .insert(nonce, parsed.ok_or(CefError::MalformedPageActionReport(id)));
        }
        drop(state);
        shared.wake();
        return true;
    }
    if has_sentinel(message_ptr, api::DIFF_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::DIFF_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_action_snapshot_report(&text, &nonce);
        let mut state = shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if let Some(id) = state
            .pending
            .values()
            .find(|pending| pending.nonce == nonce && pending.request.browser == browser)
            .map(|pending| pending.id)
        {
            state
                .diff_reports
                .insert(nonce, parsed.ok_or(CefError::MalformedPageActionReport(id)));
        }
        drop(state);
        shared.wake();
        return true;
    }
    if has_sentinel(message_ptr, api::BOX_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::BOX_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_box_report(&text, &nonce);
        let mut state = shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if let Some(id) = state
            .pending
            .values()
            .find(|pending| pending.nonce == nonce)
            .map(|pending| pending.id)
        {
            state
                .reports
                .insert(nonce, parsed.ok_or(CefError::MalformedPageActionReport(id)));
        }
        drop(state);
        shared.wake();
        return true;
    }
    if !has_handles_sentinel(message_ptr) {
        return false;
    }
    let Some(nonce) = report_nonce(message_ptr, api::HANDLES_SENTINEL) else {
        return true;
    };
    let pending = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .get(&nonce)
        .filter(|pending| pending.request.browser == browser)
        .map(|pending| {
            (
                pending.id,
                pending.start_url.clone(),
                pending.start_frame_identifier.clone(),
                pending.request.expected_document_version,
            )
        });
    let Some((id, start_url, start_frame, document_version)) = pending else {
        return true;
    };
    let Some(message) = (unsafe { message_ptr.as_ref() }) else {
        return true;
    };
    if message.length > ((api::MAX_ELEMENT_HANDLES * 3200) + 256) {
        finish_handles(
            shared,
            browser,
            id,
            &nonce,
            Err(CefError::MalformedElementHandlesReport(id)),
        );
        return true;
    }
    let current = unsafe { super::browser_main_frame_identity(shared, browser_ptr) };
    let snapshot_version = shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&browser)
        .map(|s| s.document_version);
    if current
        .as_ref()
        .is_none_or(|(url, frame)| url != &start_url || frame != &start_frame)
        || snapshot_version != Some(document_version)
    {
        finish_handles(
            shared,
            browser,
            id,
            &nonce,
            Err(CefError::ElementHandlesDocumentChanged(id)),
        );
        return true;
    }
    let text = super::utf16_from_cef(message_ptr);
    let parsed =
        api::parse_handles_report(&text, &nonce).ok_or(CefError::MalformedElementHandlesReport(id));
    let result = parsed.and_then(|parsed| {
        if parsed.invalid_selector {
            return Err(CefError::InvalidElementSelector(id));
        }
        let snapshot = shared
            .snapshots
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .get(&browser)
            .cloned()
            .ok_or(CefError::UnknownBrowser(browser))?;
        Ok(api::ElementHandlesResult {
            browser,
            document_version,
            url: snapshot.url,
            mutation_gen: parsed.mutation_gen,
            viewport_css: parsed.viewport_css,
            elements: parsed.elements,
            is_truncated: parsed.is_truncated,
        })
    });
    finish_handles(shared, browser, id, &nonce, result);
    true
}

fn finish_handles(
    shared: &RuntimeShared,
    browser: BrowserId,
    id: api::ElementHandlesRequestId,
    nonce: &str,
    result: Result<api::ElementHandlesResult, CefError>,
) {
    let pending = {
        let mut state = shared
            .interaction
            .handles
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if state
            .pending
            .get(nonce)
            .is_none_or(|p| p.id != id || p.request.browser != browser)
        {
            return;
        }
        state.pending.remove(nonce)
    };
    let Some(pending) = pending else {
        return;
    };
    let result = if Instant::now() >= pending.deadline {
        Err(CefError::ElementHandlesTimedOut(id))
    } else {
        result
    };
    let mut state = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    state.ids.remove(&id);
    state.results.insert(id, result);
    drop(state);
    shared.wake();
}

fn finish_dom_outline(
    shared: &RuntimeShared,
    browser: BrowserId,
    id: api::DomOutlineRequestId,
    nonce: &str,
    result: Result<api::DomOutlineResult, CefError>,
) {
    let pending = {
        let mut state = shared
            .interaction
            .dom_outlines
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if state
            .pending
            .get(nonce)
            .is_none_or(|pending| pending.id != id || pending.request.browser != browser)
        {
            return;
        }
        state.pending.remove(nonce)
    };
    let Some(pending) = pending else {
        return;
    };
    let result = if Instant::now() >= pending.deadline {
        Err(CefError::Native("DOM outline report timed out".into()))
    } else {
        result
    };
    let mut state = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    state.ids.remove(&id);
    state.results.insert(id, result);
    drop(state);
    shared.wake();
}

fn cancel_dom_outline_nonce(
    shared: &RuntimeShared,
    browser: BrowserId,
    id: api::DomOutlineRequestId,
    nonce: &str,
    error: CefError,
) {
    let mut state = shared
        .interaction
        .dom_outlines
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    if state
        .pending
        .get(nonce)
        .is_none_or(|pending| pending.id != id || pending.request.browser != browser)
    {
        return;
    }
    state.pending.remove(nonce);
    state.ids.remove(&id);
    state.results.insert(id, Err(error));
    drop(state);
    shared.wake();
}

fn cancel_handles_nonce(
    shared: &RuntimeShared,
    browser: BrowserId,
    id: api::ElementHandlesRequestId,
    nonce: &str,
    error: CefError,
) {
    let mut state = shared
        .interaction
        .handles
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    if state
        .pending
        .get(nonce)
        .is_none_or(|pending| pending.id != id || pending.request.browser != browser)
    {
        return;
    }
    state.pending.remove(nonce);
    state.ids.remove(&id);
    state.results.insert(id, Err(error));
    drop(state);
    shared.wake();
}

enum BrowserRefusal {
    Closed,
    Loading,
    Closing,
    DocumentChanged,
}

fn validate_browser(
    core: &RuntimeCore,
    browser: BrowserId,
    version: u64,
    snapshot: &super::BrowserSnapshot,
) -> Result<(), BrowserRefusal> {
    if snapshot.closed {
        return Err(BrowserRefusal::Closed);
    }
    if core
        .shared
        .close_requested
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .contains(&browser)
        || core.shared.is_close_ready(browser)
    {
        return Err(BrowserRefusal::Closing);
    }
    // A stale handle is a document-identity refusal even while the next document loads; only a
    // handle that belongs to this document waits on the load.
    if snapshot.document_version != version {
        return Err(BrowserRefusal::DocumentChanged);
    }
    if snapshot.loading {
        return Err(BrowserRefusal::Loading);
    }
    Ok(())
}

fn has_sentinel(value: *const cef150::cef_string_t, sentinel: &str) -> bool {
    if value.is_null() {
        return false;
    }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < sentinel.len() {
        return false;
    }
    let units = unsafe { std::slice::from_raw_parts(value.str_, sentinel.len()) };
    units
        .iter()
        .zip(sentinel.bytes())
        .all(|(&unit, byte)| unit == u16::from(byte))
}

fn has_handles_sentinel(value: *const cef150::cef_string_t) -> bool {
    if value.is_null() {
        return false;
    }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < api::HANDLES_SENTINEL.len() {
        return false;
    }
    let units = unsafe { std::slice::from_raw_parts(value.str_, api::HANDLES_SENTINEL.len()) };
    units
        .iter()
        .zip(api::HANDLES_SENTINEL.bytes())
        .all(|(&unit, byte)| unit == u16::from(byte))
}

fn report_nonce(value: *const cef150::cef_string_t, sentinel: &str) -> Option<String> {
    if value.is_null() {
        return None;
    }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < sentinel.len() + 2 {
        return None;
    }
    let units = unsafe { std::slice::from_raw_parts(value.str_, value.length) };
    if !units
        .iter()
        .take(sentinel.len())
        .zip(sentinel.bytes())
        .all(|(&unit, byte)| unit == u16::from(byte))
    {
        return None;
    }
    let rest = &units[sentinel.len()..];
    let end = rest
        .iter()
        .take(65)
        .position(|unit| *unit == u16::from(b':'))?;
    if end == 0 || end > 64 || rest[..end].iter().any(|unit| *unit > 0x7f) {
        return None;
    }
    Some(String::from_utf16_lossy(&rest[..end]))
}

// MARK: - Runtime helper layer

fn execute_script(
    frame: *mut cef150::_cef_frame_t,
    script: &str,
    url: &str,
) -> Result<(), CefError> {
    let Some(frame_ref) = (unsafe { frame.as_ref() }) else {
        return Err(CefError::BrowserCreationFailed);
    };
    let Some(execute) = frame_ref.execute_java_script else {
        return Err(CefError::BrowserCreationFailed);
    };
    let mut code = super::Utf16::new(script);
    let mut source = super::Utf16::new(url);
    let mut code_raw = code.raw();
    let mut source_raw = source.raw();
    unsafe { execute(frame, &mut code_raw, &mut source_raw, 1) };
    Ok(())
}

fn action_handle(action: &api::PageAction) -> &str {
    match action {
        api::PageAction::Click { handle, .. }
        | api::PageAction::Fill { handle, .. }
        | api::PageAction::PressKey { handle, .. } => handle,
        api::PageAction::ScrollIntoView { handle } => handle,
        api::PageAction::SelectOption { target, .. } => match target {
            api::SelectOptionTarget::Handle(handle) => handle,
            api::SelectOptionTarget::Selector(_) => "",
        },
    }
}

fn set_action_stage(shared: &RuntimeShared, id: api::PageActionRequestId, stage: ActionStage) {
    if let Some(pending) = shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .get_mut(&id)
    {
        pending.stage = stage;
    }
}

fn fail_action(core: &mut RuntimeCore, id: api::PageActionRequestId, error: CefError) {
    let shared = &core.shared;
    shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .remove(&id);
    complete_action(shared, id, Err(error));
}

fn complete_action(
    shared: &RuntimeShared,
    id: api::PageActionRequestId,
    result: Result<api::PageActionResult, CefError>,
) {
    let mut state = shared
        .interaction
        .actions
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    state.pending.remove(&id);
    state.results.insert(id, result);
    drop(state);
    shared.wake();
}

impl super::CefRuntime {
    pub fn begin_dom_outline(
        &mut self,
        request: api::DomOutlineRequest,
    ) -> Result<api::DomOutlineRequestId, CefError> {
        let _main_thread = super::main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        begin_dom_outline(core, request)
    }

    pub fn poll_dom_outline(
        &mut self,
        id: api::DomOutlineRequestId,
    ) -> Result<Option<api::DomOutlineResult>, CefError> {
        let _main_thread = super::main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        expire(&core.shared, Instant::now());
        poll_dom_outline(&core.shared, id)
    }

    pub fn cancel_dom_outline(&mut self, id: api::DomOutlineRequestId) -> Result<(), CefError> {
        let _main_thread = super::main_thread()?;
        let core = self.core.as_mut().ok_or(CefError::NotInitialized)?;
        cancel_dom_outline(&core.shared, id)
    }
}
