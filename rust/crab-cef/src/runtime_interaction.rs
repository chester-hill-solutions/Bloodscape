//! Runtime-owned correlation and cancellation for fixed page reports/actions.

use base64::{engine::general_purpose::STANDARD as BASE64, Engine as _};
use std::collections::HashMap;
use std::io::Cursor;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::cef150;
use crate::page_interaction as api;
use crate::runtime::{BrowserId, CefError, PageActionRefusal, RuntimeCore, RuntimeShared};

static NEXT_HANDLES_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_DOM_OUTLINE_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_SCROLL_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_ACTION_ID: AtomicU64 = AtomicU64::new(1);
static NEXT_SCREENSHOT_ID: AtomicU64 = AtomicU64::new(1);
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

#[derive(Clone, Debug)]
struct DevToolsResult {
    success: bool,
    body: Vec<u8>,
}

#[derive(Clone)]
struct PendingScreenshot {
    id: api::ScreenshotRequestId,
    request: api::ScreenshotRequest,
    nonce: String,
    start_url: String,
    deadline: Instant,
    stage: ScreenshotStage,
}

#[derive(Clone)]
enum ScreenshotStage {
    Metrics,
    Capture {
        message_id: i32,
        metrics: api::ScreenshotMetrics,
    },
}

#[derive(Default)]
struct ScreenshotsState {
    pending: HashMap<api::ScreenshotRequestId, PendingScreenshot>,
    metrics: HashMap<String, Result<api::ScreenshotMetrics, CefError>>,
    results: HashMap<api::ScreenshotRequestId, Result<api::ScreenshotResult, CefError>>,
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
    Wheel {
        message_id: i32,
    },
    /// Chrome may apply the wheel on the compositor after the DevTools ack, so
    /// the position is read after one bounded settle instead of immediately.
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
    EnableFocus {
        message_id: i32,
    },
    ResolveHandle {
        nonce: String,
    },
    CaptureBefore {
        nonce: String,
        element: api::ElementHandle,
        point_css: (f64, f64),
        press: bool,
    },
    FocusTarget {
        nonce: String,
        element: api::ElementHandle,
        point_css: (f64, f64),
        before: Option<api::ParsedActionSnapshot>,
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
    Input {
        message_ids: Vec<i32>,
        result: api::PageActionResult,
        before: Option<api::ParsedActionSnapshot>,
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
    focus_reports: HashMap<String, Result<bool, CefError>>,
    scroll_into_view_reports: HashMap<String, Result<api::ParsedScrollIntoView, CefError>>,
    results: HashMap<api::PageActionRequestId, Result<api::PageActionResult, CefError>>,
}

struct Registration(NonNull<cef150::_cef_registration_t>);
unsafe impl Send for Registration {}
impl Drop for Registration {
    fn drop(&mut self) {
        unsafe { super::release_base(self.0.as_ptr().cast()) };
    }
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
    dom_outlines: Mutex<DomOutlinesState>,
    scrolls: Mutex<ScrollsState>,
    screenshots: Mutex<ScreenshotsState>,
    actions: Mutex<ActionsState>,
    devtools_results: Mutex<HashMap<(BrowserId, i32), DevToolsResult>>,
    registrations: Mutex<HashMap<BrowserId, Registration>>,
    /// Our own reference to each observer; CEF holds another for the
    /// registration's lifetime.
    observers:
        Mutex<HashMap<BrowserId, super::OwnedCef<cef150::_cef_dev_tools_message_observer_t>>>,
}

impl Default for InteractionShared {
    fn default() -> Self {
        Self {
            handles: Mutex::new(HandlesState::default()),
            dom_outlines: Mutex::new(DomOutlinesState::default()),
            scrolls: Mutex::new(ScrollsState::default()),
            screenshots: Mutex::new(ScreenshotsState::default()),
            actions: Mutex::new(ActionsState::default()),
            devtools_results: Mutex::new(HashMap::new()),
            registrations: Mutex::new(HashMap::new()),
            observers: Mutex::new(HashMap::new()),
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
            if shared.is_osr_browser(pending.request.browser) {
                // A windowless tab has no DevTools session. The script measured
                // the point in CSS pixels, so zoom maps it and the deltas to
                // view DIP, then `SendMouseWheelEvent` delivers one wheel.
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
                // The compositor may apply the wheel after the input returns,
                // so read the position after the same bounded settle the
                // DevTools acknowledgment path uses.
                let until = Instant::now() + Duration::from_millis(120);
                set_scroll_stage(shared, id, ScrollStage::Settle { until });
                shared.schedule_work(121);
                return Ok(None);
            }
            let message_id = next_devtools_id();
            if !send_devtools(
                shared,
                pending.request.browser,
                host.as_ptr(),
                message_id,
                FixedCommand::Wheel(x, y, pending.request.delta_x, pending.request.delta_y),
            ) {
                fail_scroll(
                    shared,
                    id,
                    CefError::Native("CEF rejected the page scroll".into()),
                );
                return Err(CefError::Native("CEF rejected the page scroll".into()));
            }
            set_scroll_stage(shared, id, ScrollStage::Wheel { message_id });
            shared.schedule_work(0);
            Ok(None)
        }
        ScrollStage::Wheel { message_id } => {
            let Some(success) = take_devtools_result(shared, pending.request.browser, message_id)
            else {
                return Ok(None);
            };
            if !success.success {
                fail_scroll(
                    shared,
                    id,
                    CefError::Native("CEF rejected the page scroll".into()),
                );
                return Err(CefError::Native("CEF rejected the page scroll".into()));
            }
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

pub(super) fn begin_screenshot(
    core: &mut RuntimeCore,
    request: api::ScreenshotRequest,
) -> Result<api::ScreenshotRequestId, CefError> {
    if !api::validate_screenshot_request(&request) {
        return Err(CefError::InvalidScreenshotRequest);
    }
    if core.shared.browser_hidden(request.browser) {
        return Err(CefError::ScreenshotUnavailable(request.browser));
    }
    let snapshot = core
        .shared
        .snapshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .get(&request.browser)
        .cloned()
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let id = api::ScreenshotRequestId(NEXT_SCREENSHOT_ID.fetch_add(1, Ordering::Relaxed));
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
        BrowserRefusal::DocumentChanged => CefError::ScreenshotDocumentChanged(id),
    })?;
    let browser = core
        .browsers
        .get(&request.browser)
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let get_host = browser
        .cef_browser
        .as_ref()
        .get_host
        .ok_or(CefError::BrowserCreationFailed)?;
    let host = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
        .ok_or(CefError::BrowserCreationFailed)?;
    ensure_observer(&core.shared, request.browser, host.as_ptr())?;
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
        "shot-{:x}-{:x}-{:x}",
        std::process::id(),
        request.browser.0,
        id.0
    );
    core.shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .insert(
            id,
            PendingScreenshot {
                id,
                request,
                nonce: nonce.clone(),
                start_url,
                deadline: Instant::now() + Duration::from_secs(7),
                stage: ScreenshotStage::Metrics,
            },
        );
    let script = api::screenshot_metrics_script(&nonce);
    execute_script(
        frame.as_ptr(),
        &script,
        "crab-cef-internal://screenshot-metrics",
    )?;
    core.shared.schedule_work(0);
    Ok(id)
}

pub(super) fn poll_screenshot(
    core: &mut RuntimeCore,
    id: api::ScreenshotRequestId,
) -> Result<Option<api::ScreenshotResult>, CefError> {
    let shared = core.shared.clone();
    let shared = &*shared;
    if let Some(result) = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .results
        .remove(&id)
    {
        return result.map(Some);
    }
    let pending = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .get(&id)
        .cloned()
        .ok_or(CefError::UnknownScreenshot(id))?;
    if Instant::now() >= pending.deadline {
        fail_screenshot(shared, id, CefError::ScreenshotTimedOut(id));
        return Err(CefError::ScreenshotTimedOut(id));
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
        fail_screenshot(shared, id, CefError::ScreenshotDocumentChanged(id));
        return Err(CefError::ScreenshotDocumentChanged(id));
    }
    match pending.stage.clone() {
        ScreenshotStage::Metrics => {
            let report = shared
                .interaction
                .screenshots
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .metrics
                .remove(&pending.nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            let metrics = report?;
            let browser = core
                .browsers
                .get(&pending.request.browser)
                .ok_or(CefError::UnknownBrowser(pending.request.browser))?;
            let get_host = browser
                .cef_browser
                .as_ref()
                .get_host
                .ok_or(CefError::BrowserCreationFailed)?;
            let host = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
                .ok_or(CefError::BrowserCreationFailed)?;
            let message_id = next_devtools_id();
            let bytes = screenshot_message(message_id, metrics, &pending.request);
            if !send_devtools_raw(host.as_ptr(), &bytes) {
                fail_screenshot(
                    shared,
                    id,
                    CefError::Native("CEF rejected the screenshot request".into()),
                );
                return Err(CefError::Native(
                    "CEF rejected the screenshot request".into(),
                ));
            }
            set_screenshot_stage(
                shared,
                id,
                ScreenshotStage::Capture {
                    message_id,
                    metrics,
                },
            );
            shared.schedule_work(0);
            Ok(None)
        }
        ScreenshotStage::Capture {
            message_id,
            metrics,
        } => {
            let Some(result) = take_devtools_result(shared, pending.request.browser, message_id)
            else {
                return Ok(None);
            };
            if !result.success {
                fail_screenshot(
                    shared,
                    id,
                    CefError::Native("CEF rejected the screenshot request".into()),
                );
                return Err(CefError::Native(
                    "CEF rejected the screenshot request".into(),
                ));
            }
            let value: serde_json::Value = serde_json::from_slice(&result.body)
                .map_err(|_| CefError::MalformedScreenshotReport(id))?;
            let data = value
                .get("data")
                .and_then(serde_json::Value::as_str)
                .ok_or(CefError::MalformedScreenshotReport(id))?;
            let encoded = BASE64
                .decode(data)
                .map_err(|_| CefError::MalformedScreenshotReport(id))?;
            let (png, width, height) =
                normalize_screenshot(&encoded, pending.request.max_pixel_size)
                    .ok_or(CefError::MalformedScreenshotReport(id))?;
            let captured_height = if pending.request.full_page {
                metrics.scroll_height.min(api::MAX_CAPTURE_CSS_HEIGHT)
            } else {
                metrics.inner_height
            };
            let result = api::ScreenshotResult {
                browser: pending.request.browser,
                document_version: pending.request.expected_document_version,
                url: pending.start_url.clone(),
                width,
                height,
                png,
                css_width: if pending.request.full_page {
                    metrics.scroll_width
                } else {
                    metrics.inner_width
                },
                css_height: captured_height,
                page_height: pending.request.full_page.then_some(metrics.scroll_height),
                captured_height: pending.request.full_page.then_some(captured_height),
                is_truncated: pending.request.full_page
                    && metrics.scroll_height > api::MAX_CAPTURE_CSS_HEIGHT,
            };
            complete_screenshot(shared, id, Ok(result));
            Ok(Some(
                shared
                    .interaction
                    .screenshots
                    .lock()
                    .unwrap_or_else(|p| p.into_inner())
                    .results
                    .remove(&id)
                    .expect("completed screenshot result")
                    .unwrap(),
            ))
        }
    }
}

pub(super) fn cancel_screenshot(
    core: &mut RuntimeCore,
    id: api::ScreenshotRequestId,
) -> Result<(), CefError> {
    let shared = core.shared.clone();
    let pending = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .remove(&id);
    if pending.is_none() {
        if shared
            .interaction
            .screenshots
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .results
            .remove(&id)
            .is_some()
        {
            return Ok(());
        }
        return Err(CefError::UnknownScreenshot(id));
    }
    complete_screenshot(&shared, id, Err(CefError::ScreenshotCancelled(id)));
    Ok(())
}

fn set_screenshot_stage(
    shared: &RuntimeShared,
    id: api::ScreenshotRequestId,
    stage: ScreenshotStage,
) {
    let mut state = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    if let Some(pending) = state.pending.get_mut(&id) {
        pending.stage = stage;
    }
    drop(state);
    shared.wake();
}

fn complete_screenshot(
    shared: &RuntimeShared,
    id: api::ScreenshotRequestId,
    result: Result<api::ScreenshotResult, CefError>,
) {
    let mut state = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    state.pending.remove(&id);
    state.results.insert(id, result);
    drop(state);
    shared.wake();
}

fn fail_screenshot(shared: &RuntimeShared, id: api::ScreenshotRequestId, error: CefError) {
    complete_screenshot(shared, id, Err(error));
}

/// Keep the PNG within the long-edge bound without enlarging it. The original
/// bytes are returned unchanged when no downscale is needed.
fn normalize_screenshot(png: &[u8], max_pixel_size: u32) -> Option<(Vec<u8>, u32, u32)> {
    let image = image::load_from_memory_with_format(png, image::ImageFormat::Png).ok()?;
    let longest = image.width().max(image.height());
    if longest <= max_pixel_size {
        return Some((png.to_vec(), image.width(), image.height()));
    }
    let scale = f64::from(max_pixel_size) / f64::from(longest);
    let width = ((f64::from(image.width()) * scale).round() as u32).max(1);
    let height = ((f64::from(image.height()) * scale).round() as u32).max(1);
    let resized = image.resize_exact(width, height, image::imageops::FilterType::Triangle);
    let mut out = Vec::new();
    resized
        .write_to(&mut Cursor::new(&mut out), image::ImageFormat::Png)
        .ok()?;
    Some((out, resized.width(), resized.height()))
}

fn screenshot_message(
    message_id: i32,
    metrics: api::ScreenshotMetrics,
    request: &api::ScreenshotRequest,
) -> Vec<u8> {
    let mut params = serde_json::json!({
        "format": "png",
        "fromSurface": true,
        "captureBeyondViewport": request.full_page,
    });
    if request.full_page {
        let height = metrics
            .scroll_height
            .max(1.0)
            .min(api::MAX_CAPTURE_CSS_HEIGHT);
        let width = metrics.scroll_width.max(1.0);
        params["clip"] = serde_json::json!({
            "x": 0.0,
            "y": 0.0,
            "width": width,
            "height": height,
            "scale": 1.0,
        });
    }
    serde_json::to_vec(&serde_json::json!({
        "id": message_id,
        "method": "Page.captureScreenshot",
        "params": params,
    }))
    .expect("screenshot message serializes")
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
    let windowless = core.shared.is_osr_browser(request.browser);
    let browser = core
        .browsers
        .get(&request.browser)
        .ok_or(CefError::UnknownBrowser(request.browser))?;
    let get_host = browser
        .cef_browser
        .as_ref()
        .get_host
        .ok_or(CefError::BrowserCreationFailed)?;
    let host = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
        .ok_or(CefError::BrowserCreationFailed)?;
    // A windowless tab has no DevTools session. `select_option` and
    // `scroll_into_view` are CEF JavaScript reports, so they need neither the
    // DevTools observer nor focus emulation.
    if !windowless {
        ensure_observer(&core.shared, request.browser, host.as_ptr())?;
    }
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
    let message_id = next_devtools_id();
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
        } else if matches!(request.action, api::PageAction::ScrollIntoView { .. }) {
            ActionStage::ResolveHandle {
                nonce: nonce.clone(),
            }
        } else {
            ActionStage::EnableFocus { message_id }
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
    } else if !windowless
        && !send_devtools(
            &core.shared,
            request.browser,
            host.as_ptr(),
            message_id,
            FixedCommand::Focus(true),
        )
    {
        core.shared
            .interaction
            .actions
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .pending
            .remove(&id);
        return Err(CefError::Native(
            "CEF rejected focus emulation request".into(),
        ));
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
        ActionStage::EnableFocus { message_id } => {
            let Some(success) = take_devtools_result(shared, pending.request.browser, message_id)
            else {
                return Ok(None);
            };
            if !success.success {
                fail_action(
                    core,
                    id,
                    CefError::Native("CEF rejected focus emulation".into()),
                );
                return Err(CefError::Native("CEF rejected focus emulation".into()));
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
            let script =
                api::resolve_handle_script(&pending.nonce, action_handle(&pending.request.action));
            execute_script(
                frame.as_ptr(),
                &script,
                "crab-cef-internal://page-action-target",
            )?;
            set_action_stage(
                shared,
                id,
                ActionStage::ResolveHandle {
                    nonce: pending.nonce.clone(),
                },
            );
            shared.schedule_work(0);
            Ok(None)
        }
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
            let click = matches!(pending.request.action, api::PageAction::Click { .. });
            let press = matches!(pending.request.action, api::PageAction::PressKey { .. });
            let scroll_into_view = matches!(
                pending.request.action,
                api::PageAction::ScrollIntoView { .. }
            );
            let refusal = if scroll_into_view {
                None
            } else if !element.visible {
                Some(PageActionRefusal::NotDisplayed)
            } else if !element.in_viewport {
                Some(PageActionRefusal::OutsideViewport)
            } else if !element.enabled
                || element.native_control.is_some()
                || !element.receives_events
                || !element.is_stable
            {
                Some(PageActionRefusal::NotActionable)
            } else if !click && !press && !element.editable {
                Some(PageActionRefusal::NotEditable)
            } else {
                None
            };
            if let Some(reason) = refusal {
                let error = CefError::PageActionRefused(id, reason);
                fail_action(core, id, error.clone());
                return Err(error);
            }
            if scroll_into_view {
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
                return Ok(None);
            }
            let point = (
                element.box_css.x + element.box_css.width / 2.0,
                element.box_css.y + element.box_css.height / 2.0,
            );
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
                let script = api::action_snapshot_script(&nonce);
                execute_script(
                    frame.as_ptr(),
                    &script,
                    "crab-cef-internal://page-action-diff-before",
                )?;
                set_action_stage(
                    shared,
                    id,
                    ActionStage::CaptureBefore {
                        nonce,
                        element,
                        point_css: point,
                        press,
                    },
                );
                shared.schedule_work(0);
                return Ok(None);
            }
            if press {
                begin_focus(core, &pending, element, point, None)?;
                shared.schedule_work(0);
                return Ok(None);
            }
            dispatch_input(core, &pending, element, point, None)?;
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
        ActionStage::FocusTarget {
            nonce,
            element,
            point_css,
            before,
        } => {
            let report = shared
                .interaction
                .actions
                .lock()
                .unwrap_or_else(|p| p.into_inner())
                .focus_reports
                .remove(&nonce);
            let Some(report) = report else {
                return Ok(None);
            };
            if !report? {
                let error = CefError::PageActionRefused(id, PageActionRefusal::NotActionable);
                fail_action(core, id, error.clone());
                return Err(error);
            }
            dispatch_input(core, &pending, element, point_css, before)?;
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::CaptureBefore {
            nonce,
            element,
            point_css,
            press,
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
            if press {
                begin_focus(core, &pending, element, point_css, Some(snapshot))?;
            } else {
                dispatch_input(core, &pending, element, point_css, Some(snapshot))?;
            }
            shared.schedule_work(0);
            Ok(None)
        }
        ActionStage::Input {
            message_ids,
            mut result,
            before,
        } => {
            let acknowledgements = {
                let mut results = shared
                    .interaction
                    .devtools_results
                    .lock()
                    .unwrap_or_else(|p| p.into_inner());
                take_devtools_results(&mut results, pending.request.browser, &message_ids)
            };
            let Some(acknowledgements) = acknowledgements else {
                return Ok(None);
            };
            let success = acknowledgements.into_iter().all(|accepted| accepted);
            if !success {
                fail_action(
                    core,
                    id,
                    CefError::Native("CEF rejected one or more page input events".into()),
                );
                return Err(CefError::Native(
                    "CEF rejected one or more page input events".into(),
                ));
            }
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
                    "crab-cef-internal://page-action-diff-after",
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
    let Some(pending) = pending else {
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
    if let Some(browser) = core.browsers.get(&pending.request.browser) {
        if let Some(get_host) = browser.cef_browser.as_ref().get_host {
            if let Some(host) =
                super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) })
            {
                let _ = send_devtools(
                    &core.shared,
                    pending.request.browser,
                    host.as_ptr(),
                    next_devtools_id(),
                    FixedCommand::Focus(false),
                );
                if let ActionStage::Input { result, .. } = pending.stage {
                    let _ = send_devtools(
                        &core.shared,
                        pending.request.browser,
                        host.as_ptr(),
                        next_devtools_id(),
                        FixedCommand::MouseUp(result.point_css.0, result.point_css.1, 1),
                    );
                }
            }
        }
    }
    complete_action(&core.shared, id, Err(CefError::PageActionCancelled(id)));
    Ok(())
}

fn begin_focus(
    core: &mut RuntimeCore,
    pending: &PendingAction,
    element: api::ElementHandle,
    point_css: (f64, f64),
    before: Option<api::ParsedActionSnapshot>,
) -> Result<(), CefError> {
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
    let script = api::focus_handle_script(&pending.nonce, action_handle(&pending.request.action));
    execute_script(
        frame.as_ptr(),
        &script,
        "crab-cef-internal://page-action-focus",
    )?;
    set_action_stage(
        &core.shared,
        pending.id,
        ActionStage::FocusTarget {
            nonce: pending.nonce.clone(),
            element,
            point_css,
            before,
        },
    );
    Ok(())
}

fn dispatch_input(
    core: &mut RuntimeCore,
    pending: &PendingAction,
    element: api::ElementHandle,
    point_css: (f64, f64),
    before: Option<api::ParsedActionSnapshot>,
) -> Result<(), CefError> {
    let Some(browser) = core.browsers.get(&pending.request.browser) else {
        let error = CefError::UnknownBrowser(pending.request.browser);
        fail_action(core, pending.id, error);
        return Err(CefError::UnknownBrowser(pending.request.browser));
    };
    let Some(get_host) = browser.cef_browser.as_ref().get_host else {
        let error = CefError::BrowserCreationFailed;
        fail_action(core, pending.id, error);
        return Err(CefError::BrowserCreationFailed);
    };
    let Some(host) = super::OwnedCef::new(unsafe { get_host(browser.cef_browser.as_ptr()) }) else {
        let error = CefError::BrowserCreationFailed;
        fail_action(core, pending.id, error);
        return Err(CefError::BrowserCreationFailed);
    };
    let mut commands = vec![
        FixedCommand::MouseMove(point_css.0, point_css.1),
        FixedCommand::MouseDown(point_css.0, point_css.1, 1),
    ];
    match &pending.request.action {
        api::PageAction::Click { click_count, .. } => {
            commands[1] =
                FixedCommand::MouseDown(point_css.0, point_css.1, i32::from(*click_count));
            commands.push(FixedCommand::MouseUp(
                point_css.0,
                point_css.1,
                i32::from(*click_count),
            ));
        }
        api::PageAction::Fill { text, .. } => {
            commands.push(FixedCommand::MouseUp(point_css.0, point_css.1, 1));
            commands.push(FixedCommand::SelectAll);
            commands.push(FixedCommand::SelectAllUp);
            if text.is_empty() {
                commands.push(FixedCommand::Backspace);
                commands.push(FixedCommand::BackspaceUp);
            } else {
                commands.push(FixedCommand::InsertText(text.clone()));
            }
        }
        api::PageAction::PressKey { key, modifiers, .. } => {
            // Focus was established by the focus script; send only the trusted key pair.
            commands.clear();
            // Shifted printable keys report their produced character, as a real keyboard does.
            let mut shifted = key.clone();
            if modifiers & 0b1000 != 0 && shifted.chars().count() == 1 {
                shifted = shifted.to_uppercase();
            }
            let (key, code, vk, text) = fixed_key(&shifted);
            // A command/control shortcut must not also insert its character text.
            let text = if modifiers & 0b0110 != 0 {
                None
            } else {
                text.map(|text| {
                    if modifiers & 0b1000 != 0 {
                        text.to_uppercase()
                    } else {
                        text
                    }
                })
            };
            commands.push(FixedCommand::KeyDown {
                key: key.clone(),
                code: code.clone(),
                vk,
                text,
                modifiers: *modifiers,
            });
            commands.push(FixedCommand::KeyUp {
                key,
                code,
                vk,
                modifiers: *modifiers,
            });
        }
        api::PageAction::SelectOption { .. } | api::PageAction::ScrollIntoView { .. } => {
            // These verbs never go through pointer input.
            unreachable!("this action has its own script path")
        }
    }
    let shared = core.shared.clone();
    let shared = &*shared;
    let mut message_ids = Vec::new();
    for command in commands {
        let message_id = next_devtools_id();
        if !send_devtools(
            shared,
            pending.request.browser,
            host.as_ptr(),
            message_id,
            command,
        ) {
            let error = CefError::Native("CEF rejected page input".into());
            fail_action(core, pending.id, error);
            return Err(CefError::Native("CEF rejected page input".into()));
        }
        message_ids.push(message_id);
    }
    let focus_id = next_devtools_id();
    if !send_devtools(
        shared,
        pending.request.browser,
        host.as_ptr(),
        focus_id,
        FixedCommand::Focus(false),
    ) {
        let error = CefError::Native("CEF rejected focus cleanup".into());
        fail_action(core, pending.id, error);
        return Err(CefError::Native("CEF rejected focus cleanup".into()));
    }
    message_ids.push(focus_id);
    let (click_count, character_count, key, modifiers) = match &pending.request.action {
        api::PageAction::Click { click_count, .. } => (*click_count, 0, None, 0),
        api::PageAction::Fill { text, .. } => (1, text.chars().count(), None, 0),
        api::PageAction::PressKey { key, modifiers, .. } => (0, 0, Some(key.clone()), *modifiers),
        api::PageAction::SelectOption { .. } | api::PageAction::ScrollIntoView { .. } => {
            (0, 0, None, 0)
        }
    };
    let result = api::PageActionResult {
        browser: pending.request.browser,
        document_version: pending.request.expected_document_version,
        url: pending.start_url.clone(),
        handle: action_handle(&pending.request.action).to_owned(),
        role: element.role,
        point_css,
        click_count,
        character_count,
        key,
        modifiers,
        selection: None,
        box_css: None,
        in_viewport: None,
        scroll: None,
        delivered: false,
        diff: None,
    };
    set_action_stage(
        shared,
        pending.id,
        ActionStage::Input {
            message_ids,
            result,
            before,
        },
    );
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
    let expired = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .filter_map(|pending| (pending.deadline <= now).then_some(pending.id))
        .collect::<Vec<_>>();
    for id in expired {
        fail_screenshot(shared, id, CefError::ScreenshotTimedOut(id));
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
    let screenshots = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .pending
        .values()
        .map(|pending| pending.deadline.saturating_duration_since(now))
        .min();
    handles
        .into_iter()
        .chain(outlines)
        .chain(scrolls)
        .chain(screenshots)
        .min()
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
    let removed_screenshots = {
        let state = shared
            .interaction
            .screenshots
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        state
            .pending
            .iter()
            .filter_map(|(id, pending)| (pending.request.browser == browser).then_some(*id))
            .collect::<Vec<_>>()
    };
    if removed_handles.is_empty()
        && removed_outlines.is_empty()
        && removed_scrolls.is_empty()
        && removed_screenshots.is_empty()
    {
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
    let mut state = shared
        .interaction
        .screenshots
        .lock()
        .unwrap_or_else(|p| p.into_inner());
    for id in removed_screenshots {
        state.pending.remove(&id);
        let error = if document_changed {
            CefError::ScreenshotDocumentChanged(id)
        } else {
            CefError::ScreenshotUnavailable(browser)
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
    if has_sentinel(message_ptr, api::SCREENSHOT_METRICS_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::SCREENSHOT_METRICS_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_screenshot_metrics(&text, &nonce);
        let mut state = shared
            .interaction
            .screenshots
            .lock()
            .unwrap_or_else(|p| p.into_inner());
        if let Some(id) = state
            .pending
            .values()
            .find(|pending| pending.nonce == nonce && pending.request.browser == browser)
            .map(|pending| pending.id)
        {
            state
                .metrics
                .insert(nonce, parsed.ok_or(CefError::MalformedScreenshotReport(id)));
        }
        drop(state);
        shared.wake();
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
    if has_sentinel(message_ptr, api::FOCUS_SENTINEL) {
        let Some(nonce) = report_nonce(message_ptr, api::FOCUS_SENTINEL) else {
            return true;
        };
        let text = super::utf16_from_cef(message_ptr);
        let parsed = api::parse_focus_report(&text, &nonce);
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
                .focus_reports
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

/// The key/code/virtual-key mapping for one named key or printable character.
fn fixed_key(key: &str) -> (String, String, i32, Option<String>) {
    let named = match key {
        "Enter" => Some(("Enter", "Enter", 13)),
        "Tab" => Some(("Tab", "Tab", 9)),
        "Escape" => Some(("Escape", "Escape", 27)),
        "Backspace" => Some(("Backspace", "Backspace", 8)),
        "ArrowUp" => Some(("ArrowUp", "ArrowUp", 38)),
        "ArrowDown" => Some(("ArrowDown", "ArrowDown", 40)),
        "ArrowLeft" => Some(("ArrowLeft", "ArrowLeft", 37)),
        "ArrowRight" => Some(("ArrowRight", "ArrowRight", 39)),
        "Home" => Some(("Home", "Home", 36)),
        "End" => Some(("End", "End", 35)),
        "PageUp" => Some(("PageUp", "PageUp", 33)),
        "PageDown" => Some(("PageDown", "PageDown", 34)),
        " " => Some((" ", "Space", 32)),
        _ => None,
    };
    if let Some((key, code, vk)) = named {
        return (
            key.to_owned(),
            code.to_owned(),
            vk,
            (key == " ").then(|| " ".to_owned()),
        );
    }
    let ch = key.chars().next().unwrap_or(' ');
    let upper = ch.to_ascii_uppercase();
    let code = if upper.is_ascii_uppercase() {
        format!("Key{upper}")
    } else if upper.is_ascii_digit() {
        format!("Digit{upper}")
    } else {
        String::new()
    };
    (key.to_owned(), code, upper as i32, Some(key.to_owned()))
}

/// Fixed command set for page input. The JSON is built here so every message is
/// a known shape; the engine never receives caller-authored protocol text.
#[derive(Clone, Debug, PartialEq)]
enum FixedCommand {
    Focus(bool),
    MouseMove(f64, f64),
    MouseDown(f64, f64, i32),
    MouseUp(f64, f64, i32),
    SelectAll,
    SelectAllUp,
    Backspace,
    BackspaceUp,
    InsertText(String),
    Wheel(f64, f64, f64, f64),
    KeyDown {
        key: String,
        code: String,
        vk: i32,
        text: Option<String>,
        modifiers: u32,
    },
    KeyUp {
        key: String,
        code: String,
        vk: i32,
        modifiers: u32,
    },
}

impl FixedCommand {
    fn message(&self, id: i32) -> Vec<u8> {
        use serde_json::json;
        let (method, params) = match self {
            Self::Focus(enabled) => (
                "Emulation.setFocusEmulationEnabled",
                json!({ "enabled": enabled }),
            ),
            Self::MouseMove(x, y) => (
                "Input.dispatchMouseEvent",
                json!({ "type": "mouseMoved", "x": x, "y": y, "button": "none", "buttons": 0 }),
            ),
            Self::MouseDown(x, y, click_count) => (
                "Input.dispatchMouseEvent",
                json!({
                    "type": "mousePressed", "x": x, "y": y, "button": "left",
                    "buttons": 1, "clickCount": click_count
                }),
            ),
            Self::MouseUp(x, y, click_count) => (
                "Input.dispatchMouseEvent",
                json!({
                    "type": "mouseReleased", "x": x, "y": y, "button": "left",
                    "buttons": 0, "clickCount": click_count
                }),
            ),
            // DevTools modifier bits: Alt=1, Ctrl=2, Meta=4, Shift=8. The shell
            // is macOS, so select-all is Command-A.
            Self::SelectAll => (
                "Input.dispatchKeyEvent",
                json!({
                    "type": "keyDown", "modifiers": 4, "key": "a", "code": "KeyA",
                    "commands": ["selectAll"],
                    "windowsVirtualKeyCode": 65, "nativeVirtualKeyCode": 0
                }),
            ),
            Self::SelectAllUp => (
                "Input.dispatchKeyEvent",
                json!({
                    "type": "keyUp", "modifiers": 4, "key": "a", "code": "KeyA",
                    "windowsVirtualKeyCode": 65, "nativeVirtualKeyCode": 0
                }),
            ),
            Self::Backspace => (
                "Input.dispatchKeyEvent",
                json!({
                    "type": "keyDown", "modifiers": 0, "key": "Backspace",
                    "code": "Backspace", "windowsVirtualKeyCode": 8,
                    "nativeVirtualKeyCode": 0
                }),
            ),
            Self::BackspaceUp => (
                "Input.dispatchKeyEvent",
                json!({
                    "type": "keyUp", "modifiers": 0, "key": "Backspace",
                    "code": "Backspace", "windowsVirtualKeyCode": 8,
                    "nativeVirtualKeyCode": 0
                }),
            ),
            Self::InsertText(text) => ("Input.insertText", json!({ "text": text })),
            Self::Wheel(x, y, delta_x, delta_y) => (
                "Input.dispatchMouseEvent",
                json!({
                    "type": "mouseWheel", "x": x, "y": y,
                    "deltaX": delta_x, "deltaY": delta_y,
                    "button": "none", "buttons": 0
                }),
            ),
            Self::KeyDown {
                key,
                code,
                vk,
                text,
                modifiers,
            } => {
                let mut params = json!({
                    "type": "keyDown", "modifiers": modifiers, "key": key, "code": code,
                    "windowsVirtualKeyCode": vk, "nativeVirtualKeyCode": 0
                });
                if let Some(text) = text {
                    params["text"] = json!(text);
                    params["unmodifiedText"] = json!(text);
                }
                ("Input.dispatchKeyEvent", params)
            }
            Self::KeyUp {
                key,
                code,
                vk,
                modifiers,
            } => (
                "Input.dispatchKeyEvent",
                json!({
                    "type": "keyUp", "modifiers": modifiers, "key": key, "code": code,
                    "windowsVirtualKeyCode": vk, "nativeVirtualKeyCode": 0
                }),
            ),
        };
        serde_json::to_vec(&json!({ "id": id, "method": method, "params": params }))
            .expect("fixed command serialises")
    }
}

fn next_devtools_id() -> i32 {
    NEXT_DEVTOOLS_ID.fetch_add(1, Ordering::Relaxed) as i32
}

fn take_devtools_result(
    shared: &RuntimeShared,
    browser: BrowserId,
    message_id: i32,
) -> Option<DevToolsResult> {
    shared
        .interaction
        .devtools_results
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .remove(&(browser, message_id))
}

fn take_devtools_results(
    results: &mut HashMap<(BrowserId, i32), DevToolsResult>,
    browser: BrowserId,
    message_ids: &[i32],
) -> Option<Vec<bool>> {
    if message_ids
        .iter()
        .any(|message_id| !results.contains_key(&(browser, *message_id)))
    {
        return None;
    }
    Some(
        message_ids
            .iter()
            .map(|message_id| {
                results
                    .remove(&(browser, *message_id))
                    .expect("all DevTools results were checked before removal")
                    .success
            })
            .collect(),
    )
}

fn send_devtools(
    _shared: &RuntimeShared,
    browser: BrowserId,
    host: *mut cef150::_cef_browser_host_t,
    message_id: i32,
    command: FixedCommand,
) -> bool {
    let Some(host_ref) = (unsafe { host.as_ref() }) else {
        return false;
    };
    let Some(send) = host_ref.send_dev_tools_message else {
        return false;
    };
    let bytes = command.message(message_id);
    // The function name/params carry no caller data beyond the fixed set above,
    // and the command has no secrets: recording it is safe for diagnostics.
    eprintln!(
        "crab-cef: page action dispatch browser={} id={message_id} bytes={}",
        browser.0,
        bytes.len()
    );
    (unsafe { send(host, bytes.as_ptr().cast(), bytes.len()) }) != 0
}

fn send_devtools_raw(host: *mut cef150::_cef_browser_host_t, bytes: &[u8]) -> bool {
    let Some(host_ref) = (unsafe { host.as_ref() }) else {
        return false;
    };
    let Some(send) = host_ref.send_dev_tools_message else {
        return false;
    };
    (unsafe { send(host, bytes.as_ptr().cast(), bytes.len()) }) != 0
}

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

// MARK: - DevTools observer

unsafe extern "C" fn observer_add_ref(base: *mut cef150::cef_base_ref_counted_t) {
    if base.is_null() {
        return;
    }
    let observer = base.cast::<InteractionObserver>();
    unsafe { (*observer).refs.fetch_add(1, Ordering::SeqCst) };
}

unsafe extern "C" fn observer_release(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
    if base.is_null() {
        return 0;
    }
    let observer = base.cast::<InteractionObserver>();
    if unsafe { (*observer).refs.fetch_sub(1, Ordering::SeqCst) } == 1 {
        drop(unsafe { Box::from_raw(observer) });
        return 1;
    }
    0
}

unsafe extern "C" fn observer_has_one_ref(base: *mut cef150::cef_base_ref_counted_t) -> i32 {
    if base.is_null() {
        return 0;
    }
    let observer = base.cast::<InteractionObserver>();
    (unsafe { (*observer).refs.load(Ordering::SeqCst) } == 1) as i32
}

unsafe extern "C" fn observer_has_at_least_one_ref(_: *mut cef150::cef_base_ref_counted_t) -> i32 {
    1
}

unsafe extern "C" fn observer_on_message(
    _: *mut cef150::_cef_dev_tools_message_observer_t,
    _: *mut cef150::_cef_browser_t,
    _: *const core::ffi::c_void,
    _: usize,
) -> core::ffi::c_int {
    0
}

unsafe extern "C" fn observer_on_method_result(
    self_: *mut cef150::_cef_dev_tools_message_observer_t,
    _: *mut cef150::_cef_browser_t,
    message_id: core::ffi::c_int,
    success: core::ffi::c_int,
    result: *const core::ffi::c_void,
    result_size: usize,
) {
    if self_.is_null() {
        return;
    }
    // Screenshot bodies are the only result payloads we need; everything else
    // ignores the bytes. Cap the copy so a malformed peer cannot exhaust memory.
    const MAX_RESULT_BODY: usize = 64 * 1024 * 1024;
    let body = if result.is_null() || result_size == 0 || result_size > MAX_RESULT_BODY {
        Vec::new()
    } else {
        unsafe { std::slice::from_raw_parts(result.cast::<u8>(), result_size) }.to_vec()
    };
    let observer = unsafe { &*(self_.cast::<InteractionObserver>()) };
    observer
        .shared
        .interaction
        .devtools_results
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .insert(
            (observer.browser, message_id),
            DevToolsResult {
                success: success != 0,
                body,
            },
        );
    observer.shared.schedule_work(0);
}

unsafe extern "C" fn observer_on_event(
    _: *mut cef150::_cef_dev_tools_message_observer_t,
    _: *mut cef150::_cef_browser_t,
    _: *const cef150::cef_string_t,
    _: *const core::ffi::c_void,
    _: usize,
) {
}

unsafe extern "C" fn observer_on_attached(
    _: *mut cef150::_cef_dev_tools_message_observer_t,
    _: *mut cef150::_cef_browser_t,
) {
}

unsafe extern "C" fn observer_on_detached(
    _: *mut cef150::_cef_dev_tools_message_observer_t,
    _: *mut cef150::_cef_browser_t,
) {
}

fn new_observer(browser: BrowserId, shared: Arc<RuntimeShared>) -> *mut InteractionObserver {
    let mut observer = Box::new(InteractionObserver {
        interface: cef150::_cef_dev_tools_message_observer_t::default(),
        refs: AtomicUsize::new(1),
        browser,
        shared,
    });
    unsafe {
        super::setup_ref_base(
            &mut observer.interface.base,
            core::mem::size_of::<cef150::_cef_dev_tools_message_observer_t>(),
            observer_add_ref,
            observer_release,
            observer_has_one_ref,
            observer_has_at_least_one_ref,
        );
    }
    observer.interface.on_dev_tools_message = Some(observer_on_message);
    observer.interface.on_dev_tools_method_result = Some(observer_on_method_result);
    observer.interface.on_dev_tools_event = Some(observer_on_event);
    observer.interface.on_dev_tools_agent_attached = Some(observer_on_attached);
    observer.interface.on_dev_tools_agent_detached = Some(observer_on_detached);
    Box::into_raw(observer)
}

fn ensure_observer(
    shared: &Arc<RuntimeShared>,
    browser: BrowserId,
    host: *mut cef150::_cef_browser_host_t,
) -> Result<(), CefError> {
    if shared
        .interaction
        .registrations
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .contains_key(&browser)
    {
        return Ok(());
    }
    let Some(host_ref) = (unsafe { host.as_ref() }) else {
        return Err(CefError::BrowserCreationFailed);
    };
    let Some(add) = host_ref.add_dev_tools_message_observer else {
        return Err(CefError::Native(
            "CEF host has no DevTools observer support".into(),
        ));
    };
    let observer = new_observer(browser, shared.clone());
    let registration = unsafe { add(host, observer.cast()) };
    if registration.is_null() {
        // Our reference is the only one; drop it.
        unsafe {
            super::release_base(
                &mut (*observer).interface.base as *mut cef150::cef_base_ref_counted_t,
            )
        };
        return Err(CefError::Native(
            "CEF rejected the DevTools message observer".into(),
        ));
    }
    shared
        .interaction
        .registrations
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .insert(
            browser,
            Registration(NonNull::new(registration).expect("checked registration is non-null")),
        );
    shared
        .interaction
        .observers
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .insert(
            browser,
            super::OwnedCef::new(observer.cast::<cef150::_cef_dev_tools_message_observer_t>())
                .expect("observer is non-null"),
        );
    eprintln!(
        "crab-cef: devtools observer registered browser={} registration={registration:p}",
        browser.0
    );
    Ok(())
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

#[cfg(test)]
mod tests {
    use super::{take_devtools_results, BrowserId, DevToolsResult, FixedCommand};
    use std::collections::HashMap;

    #[test]
    fn input_ack_poll_keeps_early_results_until_the_full_batch_is_ready() {
        let browser = BrowserId(7);
        let mut results = HashMap::from([(
            (browser, 10),
            DevToolsResult {
                success: true,
                body: Vec::new(),
            },
        )]);

        assert_eq!(
            take_devtools_results(&mut results, browser, &[10, 11]),
            None
        );
        assert_eq!(
            results.get(&(browser, 10)).map(|result| result.success),
            Some(true)
        );

        results.insert(
            (browser, 11),
            DevToolsResult {
                success: false,
                body: Vec::new(),
            },
        );
        assert_eq!(
            take_devtools_results(&mut results, browser, &[10, 11]),
            Some(vec![true, false])
        );
        assert!(results.is_empty());
    }

    #[test]
    fn fill_shortcuts_use_native_select_all_and_release_events() {
        let select_down: serde_json::Value =
            serde_json::from_slice(&FixedCommand::SelectAll.message(1)).unwrap();
        let select_up: serde_json::Value =
            serde_json::from_slice(&FixedCommand::SelectAllUp.message(2)).unwrap();
        let backspace_down: serde_json::Value =
            serde_json::from_slice(&FixedCommand::Backspace.message(3)).unwrap();
        let backspace_up: serde_json::Value =
            serde_json::from_slice(&FixedCommand::BackspaceUp.message(4)).unwrap();

        assert_eq!(select_down["params"]["type"], "keyDown");
        assert_eq!(select_down["params"]["modifiers"], 4);
        assert_eq!(select_down["params"]["commands"][0], "selectAll");
        assert_eq!(select_up["params"]["type"], "keyUp");
        assert_eq!(backspace_down["params"]["type"], "keyDown");
        assert_eq!(backspace_up["params"]["type"], "keyUp");
    }
}

#[cfg(test)]
mod screenshot_tests {
    use super::normalize_screenshot;
    use std::io::Cursor;

    #[test]
    fn downscale_preserves_aspect_ratio_and_png_format() {
        let source = image::RgbaImage::from_fn(40, 20, |x, y| {
            image::Rgba([(x * 6) as u8, (y * 12) as u8, 200, 255])
        });
        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgba8(source)
            .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
            .expect("encode fixture");
        let (out, width, height) = normalize_screenshot(&bytes, 10).expect("normalize");
        assert_eq!((width, height), (10, 5));
        assert_eq!(&out[..8], b"\x89PNG\r\n\x1a\n");
        let decoded =
            image::load_from_memory_with_format(&out, image::ImageFormat::Png).expect("decode");
        assert_eq!((decoded.width(), decoded.height()), (10, 5));
    }

    #[test]
    fn already_small_images_keep_their_bytes() {
        let source = image::RgbaImage::from_fn(8, 4, |_, _| image::Rgba([1, 2, 3, 255]));
        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgba8(source)
            .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
            .expect("encode fixture");
        let (out, width, height) = normalize_screenshot(&bytes, 100).expect("normalize");
        assert_eq!((width, height), (8, 4));
        assert_eq!(out, bytes);
    }
}
