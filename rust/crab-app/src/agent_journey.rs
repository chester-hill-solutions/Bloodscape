//! Connection-owned background tab effects and nonblocking renderer/navigation work.
use super::*;
use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use crab_agent::{
    interaction::{
        DiffMode, InteractionRequest, ScreenshotOutput, SelectionChoice, SelectionTarget,
    },
    journey::{self, JourneyRequest, NavigationObservation, TabOwnership, ValidatedPageText},
    provider::{
        ApprovalSubject, BrowserProvider, ProviderCall, ProviderError, ProviderResult,
        ProviderStart,
    },
    reads::{self, ReadContext},
};
use crab_cef::{
    ConsoleSnapshot, OsrMouseButton, OsrMouseEvent,
    page_interaction::{
        DomOutlineRequest, DomOutlineRequestId, SelectOptionChoice, SelectOptionTarget,
    },
    page_text::{PageTextRequest, PageTextRequestId, PageTextStatus},
    runtime::{
        CefError, ElementHandlesRequest, ElementHandlesRequestId, FrameSnapshot, OsrUploadOutcome,
        PageAction, PageActionDiff, PageActionRefusal, PageActionRequest, PageActionRequestId,
        ScreenshotRequest, ScreenshotRequestId, ScrollRequest, ScrollRequestId,
    },
};
use crab_protocol::{
    grant::Capability,
    tool::{
        PageChange, PageChangeCounts, PageChangeEntry, ToolCallOutcome, ToolProvenance, ToolResult,
        Verification,
    },
};
use serde_json::{Value, json};
use std::{collections::BTreeSet, sync::OnceLock, time::Instant};

const TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "search_history",
    "list_downloads",
    "list_bookmarks",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_dom_outline",
    "get_console",
    "list_frames",
];
const INTERACTION_TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "search_history",
    "list_downloads",
    "list_bookmarks",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "get_dom_outline",
    "get_console",
    "list_frames",
    "get_element_handles",
    "click",
    "fill",
    "scroll",
    "scroll_into_view",
    "screenshot",
    "select_option",
    "press_key",
];

/// Tools that only the windowless agent path implements.
///
/// A windowed agent tab keeps its existing tool set; these five do not exist
/// there. Gating the advertised list keeps `CRAB_CEF_OSR` unset byte-for-byte
/// unchanged.
const OSR_ONLY_TOOLS: &[&str] = &[
    "wait_for_selector",
    "wait_for_content_quiet",
    "click_at",
    "close_tab",
    "upload_file",
];

/// The interaction list with the OSR-only tools appended once.
fn osr_interaction_tools() -> &'static [&'static str] {
    static LIST: OnceLock<Vec<&'static str>> = OnceLock::new();
    LIST.get_or_init(|| {
        INTERACTION_TOOLS
            .iter()
            .copied()
            .chain(OSR_ONLY_TOOLS.iter().copied())
            .collect()
    })
}

/// The own-tab journey list plus `close_tab`, which needs only act:tabs(own).
fn osr_journey_tools() -> &'static [&'static str] {
    static LIST: OnceLock<Vec<&'static str>> = OnceLock::new();
    LIST.get_or_init(|| {
        TOOLS
            .iter()
            .copied()
            .chain(std::iter::once("close_tab"))
            .collect()
    })
}

#[derive(Default)]
pub(super) struct JourneyState {
    pub enabled: bool,
    pub interaction_enabled: bool,
    owners: TabOwnership,
    pending: BTreeMap<u64, Pending>,
    next_ticket: u64,
    navigation: BTreeMap<SidebarItemID, NavigationFence>,
    /// Background agent browsers live on the primary window's shell state even
    /// though their tab belongs to a connection. They are either hidden native
    /// views on the primary AppKit host or, with `CRAB_CEF_OSR` on, windowless
    /// browsers with no AppKit parent; both close through the same path. The
    /// bool records whether the close request has already been sent.
    pub(super) background_browsers: BTreeMap<BrowserId, bool>,
    pub timeouts: BTreeMap<SidebarItemID, String>,
    pub timeout_versions: BTreeMap<SidebarItemID, u64>,
}
struct NavigationFence {
    version: u64,
    observed: bool,
}
enum Pending {
    Navigation {
        item: SidebarItemID,
        browser: BrowserId,
        deadline: Instant,
    },
    Text {
        item: SidebarItemID,
        browser: BrowserId,
        native: PageTextRequestId,
    },
    DomOutline {
        item: SidebarItemID,
        browser: BrowserId,
        native: DomOutlineRequestId,
        document_version: u64,
        url: String,
    },
    ElementHandles {
        item: SidebarItemID,
        browser: BrowserId,
        native: ElementHandlesRequestId,
        document_version: u64,
        url: String,
    },
    PageAction {
        item: SidebarItemID,
        browser: BrowserId,
        native: PageActionRequestId,
        document_version: u64,
        tool: String,
    },
    /// A `click`, `fill` or `press_key` on a windowless agent tab. It resolves
    /// the element through the same JavaScript handles and then delivers
    /// trusted native input, so it never enters the CDP page-action path.
    OsrAction {
        item: SidebarItemID,
        browser: BrowserId,
        native: ElementHandlesRequestId,
        document_version: u64,
        url: String,
        action: PageAction,
    },
    /// An `upload_file` on a windowless agent tab. One ticket spans three
    /// reports: resolve the file input, wait for the armed CEF file chooser, then
    /// read the input's `files` back.
    OsrUpload {
        item: SidebarItemID,
        browser: BrowserId,
        document_version: u64,
        url: String,
        selector: String,
        name: String,
        stage: UploadStage,
    },
    Scroll {
        item: SidebarItemID,
        browser: BrowserId,
        native: ScrollRequestId,
        document_version: u64,
    },
    Screenshot {
        item: SidebarItemID,
        browser: BrowserId,
        native: ScreenshotRequestId,
        document_version: u64,
        full_page: bool,
        output: ScreenshotOutput,
        call_id: String,
    },
    /// A viewport PNG taken from the windowless browser's latest frame.
    OsrScreenshot {
        item: SidebarItemID,
        browser: BrowserId,
        document_version: u64,
        url: String,
        max_pixel_size: u32,
        output: ScreenshotOutput,
        call_id: String,
        deadline: Instant,
    },
    /// A non-blocking poll for a visible element matching a CSS selector.
    WaitSelector {
        item: SidebarItemID,
        browser: BrowserId,
        selector: String,
        deadline: Instant,
        next_probe: Instant,
        native: Option<ElementHandlesRequestId>,
    },
    /// A non-blocking poll of rendered text and its mutation generation.
    WaitQuiet {
        item: SidebarItemID,
        browser: BrowserId,
        quiet: Duration,
        deadline: Instant,
        next_probe: Instant,
        native: Option<PageTextRequestId>,
        last: Option<(usize, u64)>,
        stable_since: Instant,
    },
    /// The connection-owned tab has been asked to close; wait for CEF to
    /// report it and then clear the tab, ownership and background entries.
    Close {
        item: SidebarItemID,
        browser: BrowserId,
        deadline: Instant,
    },
}

/// Which report an `upload_file` ticket is waiting for.
enum UploadStage {
    /// The scoped element-handle report that must name one displayed file input.
    Resolve(ElementHandlesRequestId),
    /// The armed CEF chooser's answer; the deadline bounds a chooser that never
    /// opens at all.
    AwaitDialog { deadline: Instant },
    /// The scoped element-handle report that reads the input's `files` back.
    /// The renderer applies a chooser answer asynchronously, so this keeps
    /// probing every 100 ms until the input reports the file or the deadline
    /// expires.
    Verify {
        native: Option<ElementHandlesRequestId>,
        deadline: Instant,
        next_probe: Instant,
    },
}
pub(super) struct JourneyProvider<'a> {
    pub state: &'a mut State,
}
fn failed(code: &str, message: impl Into<String>) -> ProviderError {
    ProviderError::new(code, message)
}
fn contract_error(e: journey::JourneyError) -> ProviderError {
    ProviderError::new(e.code(), e.to_string())
}

/// The tab id shared by the OSR-only tools, with the wire's two tab prefixes.
fn interaction_tab_id(args: &serde_json::Map<String, Value>) -> Result<String, ProviderError> {
    match args.get("tab_id") {
        None => Err(failed("missing", "tab_id is required.")),
        Some(Value::String(value)) if value.trim().is_empty() => {
            Err(failed("missing", "tab_id is required."))
        }
        Some(Value::String(value)) => {
            let value = value.trim();
            if (value.starts_with("si_") || value.starts_with("tb_")) && value.len() > 3 {
                Ok(value.to_owned())
            } else {
                Err(failed(
                    "not_an_id",
                    "tab_id must be a si_ or tb_ identifier.",
                ))
            }
        }
        Some(_) => Err(failed("unknown_value", "tab_id must be a string.")),
    }
}

/// A required non-empty string argument.
fn required_argument(
    args: &serde_json::Map<String, Value>,
    field: &'static str,
) -> Result<String, ProviderError> {
    match args.get(field) {
        None => Err(failed("missing", format!("{field} is required."))),
        Some(Value::String(value)) if value.trim().is_empty() => {
            Err(failed("missing", format!("{field} is required.")))
        }
        Some(Value::String(value)) => Ok(value.trim().to_owned()),
        Some(_) => Err(failed(
            "unknown_value",
            format!("{field} must be a string."),
        )),
    }
}

/// An unsigned scalar argument that tolerates the wire's string form.
fn scalar_uint(args: &serde_json::Map<String, Value>, field: &'static str) -> Option<u64> {
    match args.get(field)? {
        Value::Number(number) => number.as_u64(),
        Value::String(value) => value.trim().parse().ok(),
        _ => None,
    }
}

/// A required numeric argument that tolerates the wire's string form.
fn number_argument(
    args: &serde_json::Map<String, Value>,
    field: &'static str,
) -> Result<f64, ProviderError> {
    let parsed = match args.get(field) {
        None => return Err(failed("missing", format!("{field} is required."))),
        Some(Value::Number(number)) => number.as_f64(),
        Some(Value::String(value)) => value.trim().parse().ok(),
        Some(_) => None,
    };
    parsed.ok_or_else(|| failed("unknown_value", format!("{field} must be a finite number.")))
}

/// The shared wait budget: 10 s by default, clamped to the endpoint's bound.
fn wait_timeout(args: &serde_json::Map<String, Value>) -> Duration {
    Duration::from_millis(
        scalar_uint(args, "timeout_ms")
            .unwrap_or(10_000)
            .clamp(1, 120_000),
    )
}
/// Provider codes for CEF page-work failures.
fn native_error(e: CefError) -> ProviderError {
    let code = match e {
        CefError::PageTextTimedOut(_) => "timed_out",
        CefError::PageDocumentChanged(_) => "document_changed",
        CefError::PageActionDocumentChanged(_) => "document_changed",
        CefError::PageScrollDocumentChanged(_) => "document_changed",
        CefError::PageScrollTimedOut(_) => "timed_out",
        CefError::ScreenshotTimedOut(_) => "timed_out",
        CefError::ScreenshotDocumentChanged(_) => "document_changed",
        CefError::ScreenshotUnavailable(_) => "not_displayed",
        CefError::InvalidScreenshotRequest => "out_of_range",
        CefError::InvalidPageScrollRequest => "out_of_range",
        CefError::UnknownPageScroll(_) => "no_such_tab",
        CefError::InvalidElementSelector(_) => "invalid_selector",
        CefError::PageBrowserClosed(_) => "no_such_tab",
        CefError::PageActionNoSuchHandle(_) => "no_such_handle",
        CefError::PageActionNotActionable(_) => "not_actionable",
        CefError::PageActionRefused(_, reason) => match reason {
            PageActionRefusal::NotDisplayed => "not_displayed",
            PageActionRefusal::NotEditable => "not_editable",
            PageActionRefusal::OutsideViewport => "outside_viewport",
            PageActionRefusal::NotActionable => "not_actionable",
        },
        CefError::InvalidPageTextRequest => "out_of_range",
        _ => "state_unavailable",
    };
    ProviderError::new(code, e.to_string())
}

/// What one delivered OSR action reports about itself.
struct OsrDelivery {
    click_count: u8,
    characters: usize,
    key: Option<String>,
    modifiers: u32,
}

/// The element handle a page action addresses.
fn action_handle(action: &PageAction) -> &str {
    match action {
        PageAction::Click { handle, .. }
        | PageAction::Fill { handle, .. }
        | PageAction::PressKey { handle, .. } => handle,
        PageAction::ScrollIntoView { handle } => handle,
        PageAction::SelectOption { .. } => "",
    }
}

/// The tool name for a page action that reached the OSR path.
fn page_action_tool(action: &PageAction) -> &'static str {
    match action {
        PageAction::Click { .. } => "click",
        PageAction::Fill { .. } => "fill",
        PageAction::PressKey { .. } => "press_key",
        PageAction::ScrollIntoView { .. } => "scroll_into_view",
        PageAction::SelectOption { .. } => "select_option",
    }
}

/// How long one wait probe is allowed to spend in the renderer before the
/// stage treats it as a miss and tries again. The overall tool deadline is the
/// caller's `timeout_ms`.
const WAIT_PROBE_TIMEOUT: Duration = Duration::from_secs(2);
/// Delay between re-issuing a wait probe. Polls are driven by the app loop, so
/// this is a throttle, not a timer thread.
const WAIT_PROBE_INTERVAL: Duration = Duration::from_millis(100);
/// Whether a completed selector poll is a match for the current document.
fn selector_matched(
    browser: BrowserId,
    report: &crab_cef::runtime::ElementHandlesResult,
    document_version: u64,
) -> bool {
    report.browser == browser
        && report.document_version == document_version
        && !report.elements.is_empty()
}

/// Whether the rendered text key changed between two quiet probes.
fn quiet_key_changed(previous: Option<(usize, u64)>, current: (usize, u64)) -> bool {
    previous != Some(current)
}

/// Whether an unchanged text key has been stable for at least `quiet`.
fn quiet_settled(
    previous: Option<(usize, u64)>,
    current: (usize, u64),
    stable_for: Duration,
    quiet: Duration,
) -> bool {
    previous == Some(current) && stable_for >= quiet
}

/// CEF surface a connection-owned agent tab is created on.
///
/// An agent tab has no pane in the shell's layout, so it cannot borrow a pane
/// rectangle the way a tab the person opened can.
#[derive(Clone, Copy, Debug, PartialEq)]
enum AgentBrowserSurface {
    /// A hidden native view on the primary AppKit host (the default).
    Windowed,
    /// A windowless browser painting into a latest-wins frame slot at a fixed
    /// view. It has no AppKit parent, so it needs no attached host window.
    Windowless(crab_cef::OsrViewport),
}

/// The view an agent's windowless page paints at when the shell has no usable
/// page rectangle yet: the OSR probe's default, not CEF's one-point minimum.
const DEFAULT_AGENT_OSR_VIEWPORT: (f64, f64) = (1_280.0, 800.0);

/// Choose the surface for one agent tab.
///
/// `osr` is the same `CRAB_CEF_OSR` switch `crab-cef` reads at initialize, so
/// the app only asks for windowless browsers when CEF is painting them. A
/// windowless browser needs its view before the tab exists, and an agent tab is
/// never laid out in a pane, so the active page area stands in for one; an
/// unset (non-positive or non-finite) area uses [`DEFAULT_AGENT_OSR_VIEWPORT`].
fn agent_browser_surface(
    osr: bool,
    viewport: Rect,
    device_scale: f64,
) -> Result<AgentBrowserSurface, crab_cef::OsrError> {
    if !osr {
        return Ok(AgentBrowserSurface::Windowed);
    }
    let (width, height) = match (usable_side(viewport.width), usable_side(viewport.height)) {
        (Some(width), Some(height)) => (width, height),
        _ => DEFAULT_AGENT_OSR_VIEWPORT,
    };
    osr_surface::viewport_for(width, height, device_scale).map(AgentBrowserSurface::Windowless)
}

/// A page-area side that can size a view, or `None` when it has not been laid
/// out (or reports a value no viewport can use).
fn usable_side(points: f64) -> Option<f64> {
    (points.is_finite() && points > 0.0).then_some(points)
}

impl JourneyProvider<'_> {
    fn read_library(&self, call: &ProviderCall) -> Result<ToolResult, ProviderError> {
        self.verify_profile(call)?;
        if let Some(profile) = call.arguments.get("profile_id") {
            let Some(profile) = profile.as_str().map(str::trim) else {
                return Err(failed("not_an_id", "Send a well-formed profile_id (pf_*)."));
            };
            if !profile.starts_with("pf_") || profile.len() <= 3 {
                return Err(failed("not_an_id", "Send a well-formed profile_id (pf_*)."));
            }
            if profile != call.grant.profile_id.raw_value {
                return Err(failed(
                    "foreign_item",
                    "This session may only read its own profile's Library rows.",
                ));
            }
        }

        let limit = call
            .arguments
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(50)
            .clamp(1, 200) as usize;
        let profile = crab_state::EngineProfileID::new(call.grant.profile_id.raw_value.clone());
        let app = self.state.app.borrow();
        let result = match call.tool.as_str() {
            "search_history" => {
                let query = call
                    .arguments
                    .get("query")
                    .and_then(Value::as_str)
                    .unwrap_or_default();
                let matches = app.history.search_in_profile(&profile, query, usize::MAX);
                let truncated = matches.len() > limit;
                let history = matches
                    .into_iter()
                    .take(limit)
                    .map(|entry| {
                        json!({
                            "id": entry.id,
                            "title": entry.title,
                            "url": entry.url,
                            "visited_at": entry.visited_at,
                            "visit_count": entry.visit_count,
                        })
                    })
                    .collect::<Vec<_>>();
                let count = history.len();
                ToolResult {
                    tool: call.tool.clone(),
                    provenance: ToolProvenance::PageContent,
                    data: json!({"entries":history,"count":count,"truncated":truncated})
                        .to_string(),
                    note: Some("Titles and URLs are page-authored; timestamps and visit counts are browser state.".into()),
                    call_id: None,
                    outcome: None,
                    change: None,
                    injection_signal: None,
                }
            }
            "list_downloads" => {
                let matches = app.downloads.recent_in_profile(&profile, usize::MAX);
                let truncated = matches.len() > limit;
                let downloads = matches
                    .into_iter()
                    .take(limit)
                    .map(|download| {
                        json!({
                            "id": download.id,
                            "file_name": download.file_name,
                            "source_url": download.source_url,
                            "destination": download.destination,
                            "received_bytes": download.received_bytes,
                            "total_bytes": download.total_bytes,
                            "state": download.state.as_str(),
                            "started_at": download.started_at,
                        })
                    })
                    .collect::<Vec<_>>();
                let count = downloads.len();
                ToolResult {
                    tool: call.tool.clone(),
                    provenance: ToolProvenance::PageContent,
                    data: json!({"downloads":downloads,"count":count,"truncated":truncated})
                        .to_string(),
                    note: Some("The filename and source URL may be page-authored; the remaining fields are browser state.".into()),
                    call_id: None,
                    outcome: None,
                    change: None,
                    injection_signal: None,
                }
            }
            "list_bookmarks" => {
                let matches = app.bookmarks.recent_in_profile(&profile, usize::MAX);
                let truncated = matches.len() > limit;
                let bookmarks = matches
                    .into_iter()
                    .take(limit)
                    .map(|bookmark| {
                        json!({
                            "id": bookmark.id,
                            "title": bookmark.display_title(),
                            "url": bookmark.url,
                            "created_at": bookmark.created_at,
                        })
                    })
                    .collect::<Vec<_>>();
                let count = bookmarks.len();
                ToolResult {
                    tool: call.tool.clone(),
                    provenance: ToolProvenance::PageContent,
                    data: json!({"bookmarks":bookmarks,"count":count,"truncated":truncated})
                        .to_string(),
                    note: Some("Bookmark titles and URLs are page-authored; the saved time is browser state.".into()),
                    call_id: None,
                    outcome: None,
                    change: None,
                    injection_signal: None,
                }
            }
            _ => {
                return Err(failed(
                    "state_unavailable",
                    "This Library read is unavailable.",
                ));
            }
        };
        Ok(result)
    }

    fn get_console(&self, call: &ProviderCall) -> Result<ToolResult, ProviderError> {
        let tab_id = call
            .arguments
            .get("tab_id")
            .and_then(Value::as_str)
            .ok_or_else(|| failed("missing", "tab_id is required."))?;
        let (item, browser) = self.owned(call, tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ReadPage) {
            return Err(failed("denied", "Missing read:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let limit = console_limit(&call.arguments);
        let level = call
            .arguments
            .get("level")
            .and_then(Value::as_str)
            .unwrap_or("all");
        if !matches!(level, "all" | "debug" | "info" | "warning" | "error") {
            return Err(failed(
                "unknown_value",
                "level must be all, debug, info, warning, or error.",
            ));
        }
        // Read fresh from CEF on every call; its per-browser history is cleared on navigation.
        let snapshot = self
            .state
            .engine
            .borrow()
            .as_ref()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .console_messages(browser, None, None)
            .map_err(native_error)?;
        Ok(console_result(&item, snapshot, limit, level))
    }

    fn list_frames(&self, call: &ProviderCall) -> Result<ToolResult, ProviderError> {
        let tab_id = call
            .arguments
            .get("tab_id")
            .and_then(Value::as_str)
            .ok_or_else(|| failed("missing", "tab_id is required."))?;
        let (item, browser) = self.owned(call, tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ReadPage) {
            return Err(failed("denied", "Missing read:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let max_frames = call
            .arguments
            .get("max_frames")
            .and_then(Value::as_u64)
            .unwrap_or(32)
            .clamp(1, 128) as usize;
        let frames = self
            .state
            .engine
            .borrow()
            .as_ref()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .frames(browser, max_frames)
            .map_err(native_error)?;
        Ok(frame_result(&item, frames))
    }

    fn verify_profile(&self, call: &ProviderCall) -> Result<(), ProviderError> {
        if self.state.app.borrow().shutdown || self.state.ui.close_flow.window_closing() {
            return Err(failed("state_unavailable", "The browser is closing."));
        }
        if profiles::agent_profile_id(self.state).as_deref()
            != Some(call.grant.profile_id.raw_value.as_str())
        {
            return Err(failed(
                "no_agent_profile",
                "The grant is not bound to this app's dedicated agent profile.",
            ));
        }
        let profile_is_valid = {
            let app = self.state.app.borrow();
            app.document.workspace().profiles.iter().any(|profile| {
                profile
                    .pointer("/id/rawValue")
                    .and_then(serde_json::Value::as_str)
                    == Some(call.grant.profile_id.raw_value.as_str())
                    && profile["isAgentProfile"].as_bool() == Some(true)
                    && profile["isIncognito"].as_bool() == Some(false)
            })
        };
        if !profile_is_valid {
            return Err(failed(
                "no_agent_profile",
                "The grant is not bound to a nonprivate agent profile.",
            ));
        }
        Ok(())
    }
    fn owned(
        &self,
        call: &ProviderCall,
        raw: &str,
        action: bool,
    ) -> Result<(SidebarItemID, BrowserId), ProviderError> {
        self.verify_profile(call)?;
        let item = SidebarItemID::new(raw);
        let item_profile = {
            let app = self.state.app.borrow();
            let location = app
                .document
                .workspace()
                .item_location(&item)
                .ok_or_else(|| {
                    failed(
                        "no_such_tab",
                        "No such tab. Call list_tabs for current IDs.",
                    )
                })?;
            let window = app
                .document
                .workspace()
                .window(location.0)
                .ok_or_else(|| failed("no_such_tab", "The tab's window is gone."))?;
            let space = window
                .spaces
                .iter()
                .find(|space| &space.id == location.1)
                .ok_or_else(|| failed("no_such_tab", "The tab's space is gone."))?;
            space.profile_id.as_str().to_owned()
        };
        if item_profile != call.grant.profile_id.raw_value {
            return Err(failed(
                "foreign_item",
                "The tab is outside this session's profile.",
            ));
        }
        self.state
            .app
            .borrow_mut()
            .journey
            .owners
            .require_owner(&call.session_id, raw)
            .map_err(contract_error)?;
        if action && self.state.active_id().as_ref() == Some(&item) {
            return Err(failed(
                "foreign_item",
                "This preview does not navigate a foreground tab. Use a background tab opened by this connection.",
            ));
        }
        let browser = *self.state.ui.browsers.get(&item).ok_or_else(|| {
            failed(
                "state_unavailable",
                "The tab has no existing browser. A read never creates one.",
            )
        })?;
        Ok((item, browser))
    }
    fn snapshot(
        &self,
        browser: BrowserId,
    ) -> Result<crab_cef::runtime::BrowserSnapshot, ProviderError> {
        self.state
            .engine
            .borrow()
            .as_ref()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .browser_state(browser)
            .map_err(native_error)
    }

    fn cancel_native(&mut self, pending: &Pending) {
        let engine = self.state.engine.clone();
        let mut slot = engine.borrow_mut();
        let Some(runtime) = slot.as_mut() else {
            return;
        };
        match pending {
            Pending::Text { native, .. } => {
                let _ = runtime.cancel_page_text(*native);
            }
            Pending::DomOutline { native, .. } => {
                let _ = runtime.cancel_dom_outline(*native);
            }
            Pending::ElementHandles { native, .. } => {
                let _ = runtime.cancel_element_handles(*native);
            }
            Pending::PageAction { native, .. } => {
                let _ = runtime.cancel_page_action(*native);
            }
            Pending::OsrAction { native, .. } => {
                let _ = runtime.cancel_element_handles(*native);
            }
            Pending::OsrUpload { browser, stage, .. } => {
                match stage {
                    UploadStage::Resolve(native) => {
                        let _ = runtime.cancel_element_handles(*native);
                    }
                    UploadStage::Verify { native, .. } => {
                        if let Some(native) = native {
                            let _ = runtime.cancel_element_handles(*native);
                        }
                    }
                    UploadStage::AwaitDialog { .. } => {}
                }
                runtime.disarm_osr_upload(*browser);
            }
            Pending::Scroll { native, .. } => {
                let _ = runtime.cancel_page_scroll(*native);
            }
            Pending::Screenshot { native, .. } => {
                let _ = runtime.cancel_screenshot(*native);
            }
            Pending::WaitSelector { native, .. } => {
                if let Some(native) = native {
                    let _ = runtime.cancel_element_handles(*native);
                }
            }
            Pending::WaitQuiet { native, .. } => {
                if let Some(native) = native {
                    let _ = runtime.cancel_page_text(*native);
                }
            }
            Pending::OsrScreenshot { .. } | Pending::Close { .. } => {}
            Pending::Navigation { .. } => {}
        }
    }

    fn pending_target(
        &self,
        call: &ProviderCall,
        item: &SidebarItemID,
        browser: BrowserId,
    ) -> Result<(), ProviderError> {
        let (_, current_browser) = self.owned(call, item.as_str(), false)?;
        if current_browser != browser {
            return Err(failed(
                "state_unavailable",
                "The tab's browser changed during the operation.",
            ));
        }
        let slot = self.state.engine.borrow();
        let runtime = slot
            .as_ref()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
        let profile = runtime.browser_profile(browser).map_err(native_error)?;
        if profile.id.as_str() != call.grant.profile_id.raw_value {
            return Err(failed(
                "foreign_item",
                "The browser profile changed during the operation.",
            ));
        }
        let snapshot = runtime.browser_state(browser).map_err(native_error)?;
        if snapshot.closed {
            return Err(failed(
                "no_such_tab",
                "The tab closed during the operation.",
            ));
        }
        Ok(())
    }

    fn blocked_dialog(&self, browser: BrowserId) -> Option<ProviderError> {
        self.state.engine.borrow().as_ref().and_then(|runtime|runtime.pending_dialogs().ok())
            .filter(|dialogs|dialogs.iter().any(|dialog|dialog.browser_id==browser))
            .map(|_|failed("dialog_open","This page needs a deliberate response. Review its page request before continuing."))
    }
    fn navigation_started(&mut self, item: &SidebarItemID, version: u64) -> bool {
        let mut app = self.state.app.borrow_mut();
        let Some(fence) = app.journey.navigation.get_mut(item) else {
            return true;
        };
        fence.observed |= version > fence.version;
        fence.observed
    }
    fn ticket(&mut self, pending: Pending) -> ProviderStart {
        let mut app = self.state.app.borrow_mut();
        app.journey.next_ticket = app
            .journey
            .next_ticket
            .checked_add(1)
            .expect("provider ticket sequence exhausted");
        let id = app.journey.next_ticket;
        app.journey.pending.insert(id, pending);
        ProviderStart::Pending(id)
    }
    fn begin_journey(
        &mut self,
        call: &ProviderCall,
        request: JourneyRequest,
    ) -> Result<ProviderStart, ProviderError> {
        self.verify_profile(call)?;
        match request {
            JourneyRequest::OpenTab { url, space_id } => {
                if !call.grant.capabilities.contains(&Capability::ActTabsOwn) {
                    return Err(failed("denied", "Missing act:tabs(own)."));
                }
                let agent_space = profiles::agent_space_id(self.state).ok_or_else(|| {
                    failed(
                        "state_unavailable",
                        "The dedicated agent space is unavailable.",
                    )
                })?;
                if space_id
                    .as_deref()
                    .is_some_and(|id| id != agent_space.as_str())
                {
                    return Err(failed(
                        "foreign_item",
                        "This preview opens only in its dedicated agent space.",
                    ));
                }
                let own_space_is_valid = {
                    let app = self.state.app.borrow();
                    app.document
                        .workspace()
                        .window(&self.state.ui.window)
                        .and_then(|window| {
                            window.spaces.iter().find(|space| space.id == agent_space)
                        })
                        .is_some_and(|space| {
                            space.profile_id.as_str() == call.grant.profile_id.raw_value
                        })
                };
                if !own_space_is_valid {
                    return Err(failed(
                        "foreign_item",
                        "The selected space is outside the session profile.",
                    ));
                }
                if self.state.app.borrow_mut().next_id > 999_999_999_997 {
                    return Err(failed(
                        "state_unavailable",
                        "The tab ID sequence is exhausted.",
                    ));
                }
                let item =
                    SidebarItemID::new(agent::new_id("si", self.state.app.borrow_mut().next_id));
                let pane =
                    PaneID::new(agent::new_id("pn", self.state.app.borrow_mut().next_id + 1));
                let mut staged = self.state.app.borrow_mut().document.clone();
                staged
                    .open_tab(
                        &self.state.ui.window,
                        &agent_space,
                        pane,
                        item.clone(),
                        None,
                        url.clone(),
                        false,
                    )
                    .map_err(|e| failed("state_unavailable", e.to_string()))?;
                let actual = url.as_deref().unwrap_or("about:blank");
                let profile = profiles::spec_for_space(self.state, &agent_space)
                    .map_err(|error| failed("state_unavailable", error))?;
                if profile.id.as_str() != call.grant.profile_id.raw_value {
                    return Err(failed(
                        "foreign_item",
                        "The browser profile differs from this session.",
                    ));
                }
                let osr = osr_surface::requested();
                // Reading the window scale only matters for a windowless view;
                // the windowed path must not touch it (or log about it).
                let device_scale = if osr {
                    window_device_scale(self.state)
                } else {
                    1.0
                };
                let surface = agent_browser_surface(osr, self.state.ui.viewport, device_scale)
                    .map_err(|error| {
                        failed(
                            "state_unavailable",
                            format!("Off-screen viewport is invalid: {error}"),
                        )
                    })?;
                let browser = {
                    let mut engine = self.state.engine.borrow_mut();
                    let runtime = engine
                        .as_mut()
                        .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
                    match surface {
                        AgentBrowserSurface::Windowed => runtime
                            .create_background_browser_in_profile(
                                &profile,
                                self.state.ui.viewport,
                                actual,
                            ),
                        AgentBrowserSurface::Windowless(viewport) => {
                            runtime.create_windowless_browser(&profile, viewport, actual)
                        }
                    }
                    .map_err(native_error)?
                };
                if let Err(e) = self
                    .state
                    .app
                    .borrow_mut()
                    .journey
                    .owners
                    .claim_new(&call.session_id, item.as_str())
                {
                    if let Some(runtime) = self.state.engine.borrow_mut().as_mut() {
                        let _ = runtime.close(browser);
                    }
                    return Err(contract_error(e));
                }
                self.state.app.borrow_mut().next_id += 2;
                self.state.app.borrow_mut().document = staged;
                self.state.ui.browsers.insert(item.clone(), browser);
                {
                    let mut app = self.state.app.borrow_mut();
                    app.journey.background_browsers.insert(browser, false);
                    app.journey.navigation.insert(
                        item.clone(),
                        NavigationFence {
                            version: 0,
                            observed: false,
                        },
                    );
                }
                eprintln!(
                    "RUST_AGENT_TAB_CREATED item={} browser={browser:?} surface={} profile={}",
                    item.as_str(),
                    match surface {
                        AgentBrowserSurface::Windowed => "windowed",
                        AgentBrowserSurface::Windowless(_) => "windowless",
                    },
                    profile.id.as_str()
                );
                Ok(ProviderStart::Complete(Ok(journey::action_result(
                    "open_tab",
                    item.as_str(),
                    url.as_deref(),
                    "Opened a background tab owned by this connection.",
                ))))
            }
            JourneyRequest::Navigate { tab_id, url, .. } => {
                let (item, browser) = self.owned(call, &tab_id, true)?;
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                if !call.grant.capabilities.contains(&Capability::ActTabsOwn) {
                    return Err(failed("denied", "Missing act:tabs(own)."));
                }
                let before = self.snapshot(browser)?.document_version;
                self.state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .load_url(browser, &url)
                    .map_err(native_error)?;
                self.state.app.borrow_mut().journey.navigation.insert(
                    item.clone(),
                    NavigationFence {
                        version: before,
                        observed: false,
                    },
                );
                Ok(ProviderStart::Complete(Ok(journey::action_result(
                    "navigate",
                    item.as_str(),
                    Some(&url),
                    "Navigating this connection's background tab.",
                ))))
            }
            JourneyRequest::WaitForNavigation { tab_id, timeout } => {
                let (item, browser) = self.owned(call, &tab_id, false)?;
                Ok(self.ticket(Pending::Navigation {
                    item,
                    browser,
                    deadline: Instant::now() + timeout,
                }))
            }
            JourneyRequest::PageText {
                tab_id,
                limit,
                offset,
                mutation_gen,
                include_option_lists,
            } => {
                let (item, browser) = self.owned(call, &tab_id, false)?;
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                if !call.grant.capabilities.contains(&Capability::ReadPage) {
                    return Err(failed("denied", "Missing read:page."));
                }
                let snapshot = self.snapshot(browser)?;
                if !self.navigation_started(&item, snapshot.document_version) {
                    return Err(failed(
                        "state_unavailable",
                        "Navigation has not yet started. Call wait_for_navigation before reading.",
                    ));
                }
                let request = PageTextRequest {
                    browser,
                    max_bytes: limit,
                    offset,
                    mutation_gen,
                    include_option_lists,
                    timeout: Duration::from_secs(5),
                };
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_page_text(request)
                    .map_err(native_error)?;
                Ok(self.ticket(Pending::Text {
                    item,
                    browser,
                    native,
                }))
            }
            JourneyRequest::DomOutline {
                tab_id,
                max_nodes,
                frame_id,
            } => {
                if frame_id.is_some() {
                    return Err(failed(
                        "unavailable",
                        "This preview reads the top document only.",
                    ));
                }
                let (item, browser) = self.owned(call, &tab_id, false)?;
                if !call.grant.capabilities.contains(&Capability::ReadPage) {
                    return Err(failed("denied", "Missing read:page."));
                }
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                let snapshot = self.snapshot(browser)?;
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_dom_outline(DomOutlineRequest {
                        browser,
                        expected_document_version: snapshot.document_version,
                        max_nodes,
                        timeout: Duration::from_secs(5),
                    })
                    .map_err(native_error)?;
                Ok(self.ticket(Pending::DomOutline {
                    item,
                    browser,
                    native,
                    document_version: snapshot.document_version,
                    url: snapshot.url,
                }))
            }
        }
    }

    fn begin_interaction(
        &mut self,
        call: &ProviderCall,
        request: InteractionRequest,
    ) -> Result<ProviderStart, ProviderError> {
        if !self.state.app.borrow_mut().journey.interaction_enabled {
            return Err(failed(
                "state_unavailable",
                "Page interaction is not enabled for this endpoint.",
            ));
        }
        match request {
            InteractionRequest::ElementHandles {
                tab_id,
                max_handles,
                selector,
                frame_id: _,
            } => {
                let (item, browser) = self.owned(call, &tab_id, false)?;
                if !call.grant.capabilities.contains(&Capability::ReadPage) {
                    return Err(failed("denied", "Missing read:page."));
                }
                if let Some(error) = self.blocked_dialog(browser) {
                    return Err(error);
                }
                let snapshot = self.snapshot(browser)?;
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_element_handles(ElementHandlesRequest {
                        browser,
                        expected_document_version: snapshot.document_version,
                        // The wire catalog allows 1000; the native report is deliberately capped
                        // at 200 to keep renderer messages bounded and reports truncation.
                        max_handles: max_handles.min(200),
                        scope_selector: selector,
                        timeout: Duration::from_secs(2),
                    })
                    .map_err(native_error)?;
                Ok(self.ticket(Pending::ElementHandles {
                    item,
                    browser,
                    native,
                    document_version: snapshot.document_version,
                    url: snapshot.url,
                }))
            }
            InteractionRequest::Click {
                tab_id,
                handle,
                click_count,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "click",
                PageAction::Click {
                    handle,
                    click_count,
                },
                diff,
            ),
            InteractionRequest::Fill {
                tab_id,
                handle,
                text,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "fill",
                PageAction::Fill { handle, text },
                diff,
            ),
            InteractionRequest::PressKey {
                tab_id,
                handle,
                key,
                modifiers,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "press_key",
                PageAction::PressKey {
                    handle,
                    key,
                    modifiers,
                },
                diff,
            ),
            InteractionRequest::UploadFile {
                tab_id,
                selector,
                name,
            } => self.begin_upload_file(call, tab_id, selector, name),
            InteractionRequest::SelectOption {
                tab_id,
                target,
                choice,
                diff,
            } => self.begin_page_action(
                call,
                tab_id,
                "select_option",
                PageAction::SelectOption {
                    target: match target {
                        SelectionTarget::Handle(handle) => SelectOptionTarget::Handle(handle),
                        SelectionTarget::Selector(selector) => {
                            SelectOptionTarget::Selector(selector)
                        }
                    },
                    choice: match choice {
                        SelectionChoice::Label(label) => SelectOptionChoice::Label(label),
                        SelectionChoice::Value(value) => SelectOptionChoice::Value(value),
                    },
                },
                diff,
            ),
            InteractionRequest::Scroll {
                tab_id,
                delta_x,
                delta_y,
            } => self.begin_scroll(call, tab_id, delta_x, delta_y),
            InteractionRequest::ScrollIntoView { tab_id, handle } => self.begin_page_action(
                call,
                tab_id,
                "scroll_into_view",
                PageAction::ScrollIntoView { handle },
                DiffMode::None,
            ),
            InteractionRequest::Screenshot {
                tab_id,
                max_pixel_size,
                full_page,
                output,
            } => self.begin_screenshot(call, tab_id, max_pixel_size, full_page, output),
        }
    }

    /// Start one of the four windowless-only tools.
    fn begin_osr_tool(&mut self, call: &ProviderCall) -> Result<ProviderStart, ProviderError> {
        let interaction = matches!(
            call.tool.as_str(),
            "wait_for_selector" | "wait_for_content_quiet" | "click_at"
        );
        if interaction && !self.state.app.borrow_mut().journey.interaction_enabled {
            return Err(failed(
                "state_unavailable",
                "Page interaction is not enabled for this endpoint.",
            ));
        }
        match call.tool.as_str() {
            "wait_for_selector" => self.begin_wait_selector(call),
            "wait_for_content_quiet" => self.begin_wait_quiet(call),
            "click_at" => self.begin_click_at(call),
            "close_tab" => self.begin_close_tab(call),
            tool => Err(failed(
                "state_unavailable",
                format!("{tool} is not an off-screen interaction tool."),
            )),
        }
    }

    fn begin_wait_selector(&mut self, call: &ProviderCall) -> Result<ProviderStart, ProviderError> {
        let tab_id = interaction_tab_id(&call.arguments)?;
        let selector = required_argument(&call.arguments, "selector")?;
        if selector.len() > 8_192 || selector.chars().any(char::is_control) {
            return Err(failed(
                "invalid_selector",
                "The CSS selector must be at most 8192 bytes and contain no control characters.",
            ));
        }
        let (item, browser) = self.owned(call, &tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ReadPage) {
            return Err(failed("denied", "Missing read:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let timeout = wait_timeout(&call.arguments);
        let now = Instant::now();
        Ok(self.ticket(Pending::WaitSelector {
            item,
            browser,
            selector,
            deadline: now + timeout,
            next_probe: now,
            native: None,
        }))
    }

    fn begin_wait_quiet(&mut self, call: &ProviderCall) -> Result<ProviderStart, ProviderError> {
        let tab_id = interaction_tab_id(&call.arguments)?;
        let quiet = Duration::from_millis(
            scalar_uint(&call.arguments, "quiet_ms")
                .unwrap_or(500)
                .clamp(1, 10_000),
        );
        let (item, browser) = self.owned(call, &tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ReadPage) {
            return Err(failed("denied", "Missing read:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let now = Instant::now();
        Ok(self.ticket(Pending::WaitQuiet {
            item,
            browser,
            quiet,
            deadline: now + wait_timeout(&call.arguments),
            next_probe: now,
            native: None,
            last: None,
            stable_since: now,
        }))
    }

    fn begin_click_at(&mut self, call: &ProviderCall) -> Result<ProviderStart, ProviderError> {
        let tab_id = interaction_tab_id(&call.arguments)?;
        let x = number_argument(&call.arguments, "x")?;
        let y = number_argument(&call.arguments, "y")?;
        let (item, browser) = self.owned(call, &tab_id, true)?;
        if !call.grant.capabilities.contains(&Capability::ActPage) {
            return Err(failed("denied", "Missing act:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let snapshot = self.snapshot(browser)?;
        let viewport = {
            let slot = self.state.engine.borrow();
            slot.as_ref()
                .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                .osr_viewport(browser)
        }
        .ok_or_else(|| {
            failed(
                "state_unavailable",
                "This tab has no off-screen view to click in.",
            )
        })?;
        let point = osr_actions::click_at_point(x, y, viewport.width, viewport.height)
            .map_err(|(code, message)| failed(code, message))?;
        let click_count = scalar_uint(&call.arguments, "click_count")
            .unwrap_or(1)
            .clamp(1, 2) as u8;
        let point_event = OsrMouseEvent::new(point.0, point.1);
        let press_event = point_event.with_modifiers(crab_cef::osr::modifiers::LEFT_BUTTON);
        {
            let mut slot = self.state.engine.borrow_mut();
            let runtime = slot
                .as_mut()
                .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
            runtime
                .osr_mouse_move(browser, point_event, false)
                .map_err(native_error)?;
            runtime
                .osr_mouse_click(
                    browser,
                    press_event,
                    OsrMouseButton::Left,
                    false,
                    i32::from(click_count),
                )
                .map_err(native_error)?;
            runtime
                .osr_mouse_click(
                    browser,
                    point_event,
                    OsrMouseButton::Left,
                    true,
                    i32::from(click_count),
                )
                .map_err(native_error)?;
        }
        let outcome = ToolCallOutcome {
            delivered: true,
            changed: false,
            verified: Verification::None,
            evidence: "native_input_delivered".into(),
        };
        Ok(ProviderStart::Complete(Ok(page_content_result(
            "click_at",
            json!({
                "tab_id": item.as_str(),
                "url": snapshot.url,
                "document_version": snapshot.document_version,
                "handle": null,
                "role": null,
                "point": { "x": point.0, "y": point.1 },
                "space": "view_dip",
                "click_count": click_count,
                "characters": 0,
                "character_count": 0,
                "key": null,
                "modifiers": 0,
                "box": null,
                "in_viewport": null,
                "scroll": null,
                "selection": null,
                "delivered": true,
            }),
            "Reports native pointer delivery at a view-DIP point; it does not claim the website accepted or saved the change.",
            None,
            Some(outcome),
        ))))
    }

    fn begin_close_tab(&mut self, call: &ProviderCall) -> Result<ProviderStart, ProviderError> {
        let tab_id = interaction_tab_id(&call.arguments)?;
        let (item, browser) = self.owned(call, &tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ActTabsOwn) {
            return Err(failed("denied", "Missing act:tabs(own)."));
        }
        let is_background = self
            .state
            .app
            .borrow()
            .journey
            .background_browsers
            .contains_key(&browser);
        if !is_background {
            return Err(failed(
                "foreign_item",
                "close_tab only closes a tab opened by this connection.",
            ));
        }
        if !self.state.ui.close_flow.idle() || !self.state.ui.close_flow.request_tab(item.clone()) {
            return Err(failed(
                "state_unavailable",
                "The browser is already closing a tab.",
            ));
        }
        let closed = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .close(browser);
        if let Err(error) = closed {
            self.state.ui.close_flow.cancel(&item);
            return Err(native_error(error));
        }
        Ok(self.ticket(Pending::Close {
            item,
            browser,
            deadline: Instant::now() + Duration::from_secs(3),
        }))
    }

    fn begin_scroll(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        delta_x: f64,
        delta_y: f64,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, true)?;
        if !call.grant.capabilities.contains(&Capability::ActPage) {
            return Err(failed("denied", "Missing act:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        // A windowless tab takes the same request: crab-cef reads the point
        // and the resulting scroll offsets through CEF JavaScript, then sends
        // `SendMouseWheelEvent` at that point instead of DevTools input.
        let snapshot = self.snapshot(browser)?;
        let native = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .begin_page_scroll(ScrollRequest {
                browser,
                expected_document_version: snapshot.document_version,
                delta_x,
                delta_y,
                timeout: Duration::from_secs(5),
            })
            .map_err(native_error)?;
        Ok(self.ticket(Pending::Scroll {
            item,
            browser,
            native,
            document_version: snapshot.document_version,
        }))
    }

    fn begin_screenshot(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        max_pixel_size: u32,
        full_page: bool,
        output: ScreenshotOutput,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, false)?;
        if !call.grant.capabilities.contains(&Capability::ReadPage) {
            return Err(failed("denied", "Missing read:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        if osr_surface::requested() {
            if full_page {
                return Err(failed(
                    "unavailable",
                    "full_page screenshots are not available on off-screen agent tabs; the capture is the viewport only.",
                ));
            }
            let snapshot = self.snapshot(browser)?;
            if self
                .state
                .engine
                .borrow()
                .as_ref()
                .is_none_or(|runtime| runtime.osr_viewport(browser).is_none())
            {
                return Err(failed(
                    "state_unavailable",
                    "This tab has no off-screen view to capture.",
                ));
            }
            return Ok(self.ticket(Pending::OsrScreenshot {
                item,
                browser,
                document_version: snapshot.document_version,
                url: snapshot.url,
                max_pixel_size,
                output,
                call_id: call.call_id.clone(),
                deadline: Instant::now() + Duration::from_secs(7),
            }));
        }
        let snapshot = self.snapshot(browser)?;
        let native = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .begin_screenshot(ScreenshotRequest {
                browser,
                expected_document_version: snapshot.document_version,
                max_pixel_size,
                full_page,
                timeout: Duration::from_secs(7),
            })
            .map_err(native_error)?;
        Ok(self.ticket(Pending::Screenshot {
            item,
            browser,
            native,
            document_version: snapshot.document_version,
            full_page,
            output,
            call_id: call.call_id.clone(),
        }))
    }

    fn begin_page_action(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        tool: &'static str,
        action: PageAction,
        diff: DiffMode,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, true)?;
        if !call.grant.capabilities.contains(&Capability::ActPage) {
            return Err(failed("denied", "Missing act:page."));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let snapshot = self.snapshot(browser)?;
        if osr_surface::requested() {
            if !osr_actions::supports(&action) {
                return Err(failed(
                    "unavailable",
                    format!("{tool} has no off-screen path yet."),
                ));
            }
            if osr_actions::native_input(&action) {
                // Resolve the handle through the same bounded JavaScript report
                // a windowed action uses, then send native input in `poll`. The
                // report is capped at 200 handles, matching the read path.
                let native = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
                    .begin_element_handles(ElementHandlesRequest {
                        browser,
                        expected_document_version: snapshot.document_version,
                        max_handles: 200,
                        scope_selector: None,
                        timeout: Duration::from_secs(2),
                    })
                    .map_err(native_error)?;
                return Ok(self.ticket(Pending::OsrAction {
                    item,
                    browser,
                    native,
                    document_version: snapshot.document_version,
                    url: snapshot.url,
                    action,
                }));
            }
            // `scroll_into_view` and `select_option` use the shared CEF
            // JavaScript reports; crab-cef skips DevTools on a windowless
            // browser, so this stays CDP-free and keeps the windowed shape.
        }
        let native = self
            .state
            .engine
            .borrow_mut()
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?
            .begin_page_action(PageActionRequest {
                browser,
                expected_document_version: snapshot.document_version,
                timeout: Duration::from_secs(5),
                include_diff: diff != DiffMode::None,
                action,
            })
            .map_err(native_error)?;
        Ok(self.ticket(Pending::PageAction {
            item,
            browser,
            native,
            document_version: snapshot.document_version,
            tool: tool.into(),
        }))
    }

    /// Start one `upload_file` on a windowless tab.
    ///
    /// The inbox path is validated before CEF sees it. The chooser is armed
    /// while nothing is open yet; the ticket then resolves the selector's one
    /// displayed file input, sends the trusted click that opens the chooser, and
    /// reads the input's `files` back after the dialog answers.
    fn begin_upload_file(
        &mut self,
        call: &ProviderCall,
        tab_id: String,
        selector: String,
        name: String,
    ) -> Result<ProviderStart, ProviderError> {
        let (item, browser) = self.owned(call, &tab_id, true)?;
        if !call.grant.capabilities.contains(&Capability::UploadFile) {
            return Err(failed("denied", "Missing upload:file."));
        }
        if !osr_surface::requested() {
            return Err(failed(
                "unavailable",
                "upload_file requires windowless agent tabs (CRAB_CEF_OSR=1).",
            ));
        }
        if let Some(error) = self.blocked_dialog(browser) {
            return Err(error);
        }
        let support = self
            .state
            .app
            .borrow()
            .agent_support
            .clone()
            .ok_or_else(|| {
                failed(
                    "state_unavailable",
                    "The agent support directory is unavailable.",
                )
            })?;
        let path = osr_actions::upload_path(&support, &name)
            .map_err(|(code, message)| failed(code, message))?;
        let snapshot = self.snapshot(browser)?;
        let native = {
            let mut slot = self.state.engine.borrow_mut();
            let runtime = slot
                .as_mut()
                .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
            runtime
                .arm_osr_upload(browser, path)
                .map_err(native_error)?;
            match runtime.begin_element_handles(ElementHandlesRequest {
                browser,
                expected_document_version: snapshot.document_version,
                max_handles: 200,
                scope_selector: Some(selector.clone()),
                timeout: Duration::from_secs(2),
            }) {
                Ok(native) => native,
                Err(error) => {
                    runtime.disarm_osr_upload(browser);
                    return Err(native_error(error));
                }
            }
        };
        Ok(self.ticket(Pending::OsrUpload {
            item,
            browser,
            document_version: snapshot.document_version,
            url: snapshot.url,
            selector,
            name,
            stage: UploadStage::Resolve(native),
        }))
    }

    /// Drop an armed chooser and any unread answer for this browser.
    fn disarm_upload(&self, browser: BrowserId) {
        if let Some(runtime) = self.state.engine.borrow().as_ref() {
            runtime.disarm_osr_upload(browser);
        }
    }

    /// Send the trusted left click that opens a file input's chooser.
    ///
    /// This is the same pointer shape `click` uses; it is kept separate because
    /// the upload flow owns its own arm and result rather than a page action.
    fn click_upload_input(
        &mut self,
        browser: BrowserId,
        point: (i32, i32),
    ) -> Result<(), ProviderError> {
        let mut slot = self.state.engine.borrow_mut();
        let runtime = slot
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
        let point_event = OsrMouseEvent::new(point.0, point.1);
        let press_event = point_event.with_modifiers(crab_cef::osr::modifiers::LEFT_BUTTON);
        runtime
            .osr_mouse_move(browser, point_event, false)
            .map_err(native_error)?;
        runtime
            .osr_mouse_click(browser, press_event, OsrMouseButton::Left, false, 1)
            .map_err(native_error)?;
        runtime
            .osr_mouse_click(browser, point_event, OsrMouseButton::Left, true, 1)
            .map_err(native_error)
    }

    /// Deliver an OSR action as trusted native input.
    ///
    /// The element has already been resolved and refused in `poll`; this only
    /// sends the input batch. The pointer click focuses the element for the
    /// following keys or IME commit, so no browser-wide focus change is made.
    /// `replace` is the field's UTF-16 value range for `fill`; one
    /// `ImeCommitText` over that range replaces the value without a Command-A
    /// accelerator that CEF's windowless key path never delivers to Blink.
    fn dispatch_osr_action(
        &mut self,
        browser: BrowserId,
        action: &PageAction,
        point: (i32, i32),
        editable: bool,
        replace: Option<(u32, u32)>,
    ) -> Result<OsrDelivery, ProviderError> {
        let mut slot = self.state.engine.borrow_mut();
        let runtime = slot
            .as_mut()
            .ok_or_else(|| failed("state_unavailable", "CEF is unavailable."))?;
        let point_event = OsrMouseEvent::new(point.0, point.1);
        let press_event = point_event.with_modifiers(crab_cef::osr::modifiers::LEFT_BUTTON);
        let click = |runtime: &mut crab_cef::runtime::CefRuntime, count: i32| {
            runtime
                .osr_mouse_move(browser, point_event, false)
                .map_err(native_error)?;
            runtime
                .osr_mouse_click(browser, press_event, OsrMouseButton::Left, false, count)
                .map_err(native_error)?;
            runtime
                .osr_mouse_click(browser, point_event, OsrMouseButton::Left, true, count)
                .map_err(native_error)
        };
        let delivered = match action {
            PageAction::Click { click_count, .. } => {
                click(runtime, i32::from(*click_count))?;
                OsrDelivery {
                    click_count: *click_count,
                    characters: 0,
                    key: None,
                    modifiers: 0,
                }
            }
            PageAction::Fill { text, .. } => {
                click(runtime, 1)?;
                let (from, to) = replace.expect("fill only starts for an input or textarea");
                runtime
                    .osr_ime_commit_text_replacing(browser, text, from, to)
                    .map_err(native_error)?;
                OsrDelivery {
                    click_count: 1,
                    characters: text.chars().count(),
                    key: None,
                    modifiers: 0,
                }
            }
            PageAction::PressKey { key, modifiers, .. } => {
                // An editable target is clicked to give it DOM focus; a
                // button is not, because the click would activate it before
                // the key.
                if editable {
                    click(runtime, 1)?;
                }
                let events =
                    osr_actions::key_events(key, *modifiers, editable).ok_or_else(|| {
                        failed(
                            "unknown_value",
                            "The key has no trusted off-screen input mapping.",
                        )
                    })?;
                for (phase, event) in events {
                    runtime
                        .osr_key(browser, phase, event)
                        .map_err(native_error)?;
                }
                OsrDelivery {
                    click_count: 0,
                    characters: 0,
                    key: Some(key.clone()),
                    modifiers: *modifiers,
                }
            }
            PageAction::SelectOption { .. } | PageAction::ScrollIntoView { .. } => {
                return Err(failed(
                    "internal",
                    "This verb is delivered as a CEF JavaScript report, not native input.",
                ));
            }
        };
        Ok(delivered)
    }
}

impl JourneyProvider<'_> {
    fn screenshot_path(&self, call_id: &str) -> Option<PathBuf> {
        let safe: String = call_id
            .chars()
            .filter(|ch| ch.is_ascii_alphanumeric() || *ch == '-' || *ch == '_')
            .collect();
        if safe.is_empty() {
            return None;
        }
        let root = self.state.app.borrow_mut().agent_support.clone()?;
        Some(root.join("agent-screenshots").join(format!("{safe}.png")))
    }
}

fn write_screenshot(path: &std::path::Path, png: &[u8]) -> std::io::Result<()> {
    use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
    let parent = path.parent().ok_or_else(|| {
        std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "screenshot path has no parent",
        )
    })?;
    std::fs::create_dir_all(parent)?;
    std::fs::set_permissions(parent, std::fs::Permissions::from_mode(0o700))?;
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)?;
    use std::io::Write as _;
    file.write_all(png)?;
    file.sync_all()
}

impl BrowserProvider for JourneyProvider<'_> {
    fn implemented_tools(&self) -> &[&str] {
        if self.state.app.borrow_mut().journey.interaction_enabled {
            if osr_surface::requested() {
                osr_interaction_tools()
            } else {
                INTERACTION_TOOLS
            }
        } else if osr_surface::requested() {
            osr_journey_tools()
        } else {
            TOOLS
        }
    }
    fn approval_subject(&self, call: &ProviderCall) -> Option<ApprovalSubject> {
        let tab_id = call.arguments.get("tab_id")?.as_str()?;
        let (origin, title) = if call.tool == "navigate" {
            // A foreign or unknown tab must not be able to raise an approval.
            self.owned(call, tab_id, true).ok()?;
            let url = call.arguments.get("url")?.as_str()?;
            (crab_agent::policy::origin_of(url)?, None)
        } else if matches!(
            call.tool.as_str(),
            "click" | "fill" | "press_key" | "select_option" | "scroll" | "click_at"
        ) {
            let (_, browser) = self.owned(call, tab_id, true).ok()?;
            let snapshot = self.snapshot(browser).ok()?;
            (
                crab_agent::policy::origin_of(&snapshot.url)?,
                Some(snapshot.title),
            )
        } else {
            return None;
        };
        let category = crab_agent::policy::sensitive_category(&origin)?;
        Some(ApprovalSubject {
            origin: Some(origin),
            title,
            reason: format!(
                "This is a {category} site. Every agent action here needs the person's approval."
            ),
        })
    }
    fn known_ids(&self) -> BTreeSet<String> {
        let mut known = BTreeSet::new();
        let app = self.state.app.borrow();
        for window in &app.document.workspace().windows {
            known.insert(window.id.as_str().into());
            for space in &window.spaces {
                known.insert(space.id.as_str().into());
                known.insert(space.profile_id.as_str().into());
                for item in space
                    .top_apps
                    .iter()
                    .chain(&space.pinned)
                    .chain(&space.unpinned)
                {
                    known.insert(item.id.as_str().into());
                }
            }
        }
        known
    }
    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        if matches!(
            call.tool.as_str(),
            "search_history" | "list_downloads" | "list_bookmarks"
        ) {
            return ProviderStart::Complete(self.read_library(call));
        }
        if call.tool == "get_console" || call.tool == "list_frames" {
            let result = if call.tool == "get_console" {
                self.get_console(call)
            } else {
                self.list_frames(call)
            };
            return ProviderStart::Complete(result);
        }
        if reads::IMPLEMENTED_TOOLS.contains(&call.tool.as_str()) {
            let live = agent::live(self.state);
            let app = self.state.app.borrow();
            return ProviderStart::Complete(
                reads::read(
                    &call.tool,
                    &call.arguments,
                    &call.grant,
                    &ReadContext {
                        document: &app.document,
                        active_window: &self.state.ui.window,
                        live: &live,
                    },
                )
                .map_err(|e| failed(e.code(), e.to_string())),
            );
        }
        if osr_surface::requested() {
            match call.tool.as_str() {
                "wait_for_selector" | "wait_for_content_quiet" | "click_at" | "close_tab" => {
                    return match self.begin_osr_tool(call) {
                        Ok(value) => value,
                        Err(error) => ProviderStart::Complete(Err(error)),
                    };
                }
                _ => {}
            }
        }
        if matches!(
            call.tool.as_str(),
            "get_element_handles"
                | "click"
                | "fill"
                | "scroll"
                | "scroll_into_view"
                | "screenshot"
                | "select_option"
                | "press_key"
                | "upload_file"
        ) {
            return match InteractionRequest::parse(&call.tool, &call.arguments)
                .map_err(contract_error)
                .and_then(|request| self.begin_interaction(call, request))
            {
                Ok(value) => value,
                Err(error) => ProviderStart::Complete(Err(error)),
            };
        }
        match JourneyRequest::parse(&call.tool, &call.arguments)
            .map_err(contract_error)
            .and_then(|request| self.begin_journey(call, request))
        {
            Ok(value) => value,
            Err(error) => ProviderStart::Complete(Err(error)),
        }
    }
    fn poll(&mut self, call: &ProviderCall, ticket: u64) -> Option<ProviderResult> {
        let pending = self
            .state
            .app
            .borrow_mut()
            .journey
            .pending
            .remove(&ticket)?;
        let (item, browser) = match &pending {
            Pending::Navigation { item, browser, .. }
            | Pending::Text { item, browser, .. }
            | Pending::DomOutline { item, browser, .. }
            | Pending::ElementHandles { item, browser, .. }
            | Pending::PageAction { item, browser, .. }
            | Pending::OsrAction { item, browser, .. }
            | Pending::OsrUpload { item, browser, .. }
            | Pending::Scroll { item, browser, .. }
            | Pending::Screenshot { item, browser, .. }
            | Pending::OsrScreenshot { item, browser, .. }
            | Pending::WaitSelector { item, browser, .. }
            | Pending::WaitQuiet { item, browser, .. }
            | Pending::Close { item, browser, .. } => (item.clone(), *browser),
        };
        if !matches!(pending, Pending::Close { .. }) {
            match self.pending_target(call, &item, browser) {
                Ok(()) => {}
                Err(error) => {
                    self.cancel_native(&pending);
                    let is_action = matches!(
                        &pending,
                        Pending::PageAction { .. } | Pending::OsrAction { .. }
                    );
                    return Some(Err(if is_action {
                        failed(
                            "outcome_unknown",
                            "The page action may have completed before its tab or grant changed. Inspect the current page before retrying.",
                        )
                    } else {
                        error
                    }));
                }
            }
        }
        let blocked = if matches!(&pending, Pending::PageAction { .. } | Pending::Close { .. }) {
            None
        } else {
            self.blocked_dialog(browser)
        };
        if let Some(error) = blocked {
            self.cancel_native(&pending);
            return Some(Err(error));
        }
        match pending {
            Pending::Navigation { deadline, .. } => {
                let observed = match self.snapshot(browser) {
                    Ok(value) => value,
                    Err(error) => return Some(Err(error)),
                };
                let started = self.navigation_started(&item, observed.document_version);
                let timed_out = Instant::now() >= deadline;
                if started && !observed.loading || timed_out {
                    Some(Ok(journey::navigation_wait_result(
                        item.as_str(),
                        &NavigationObservation {
                            url: (!observed.url.is_empty()).then_some(observed.url),
                            title: observed.title,
                            is_loading: observed.loading,
                            timed_out,
                            observed_at: crab_agent::endpoint::iso_now(),
                        },
                    )))
                } else {
                    self.state.app.borrow_mut().journey.pending.insert(
                        ticket,
                        Pending::Navigation {
                            item,
                            browser,
                            deadline,
                        },
                    );
                    None
                }
            }
            Pending::Text { native, .. } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_page_text(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::Text {
                                item,
                                browser,
                                native,
                            },
                        );
                        None
                    }
                    Err(error) => {
                        if matches!(error, CefError::PageTextTimedOut(_)) {
                            if let Ok(snapshot) = self.snapshot(browser) {
                                self.state
                                    .app
                                    .borrow_mut()
                                    .journey
                                    .timeout_versions
                                    .insert(item.clone(), snapshot.document_version);
                            }
                            self.state
                                .app
                                .borrow_mut()
                                .journey
                                .timeouts
                                .insert(item, crab_agent::endpoint::iso_now());
                        }
                        Some(Err(native_error(error)))
                    }
                    Ok(Some(page)) => {
                        self.state.app.borrow_mut().journey.timeouts.remove(&item);
                        self.state
                            .app
                            .borrow_mut()
                            .journey
                            .timeout_versions
                            .remove(&item);
                        let current = match self.snapshot(browser) {
                            Ok(value) => value,
                            Err(error) => return Some(Err(error)),
                        };
                        if current.document_version != page.document_version
                            || current.url != page.url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The document or URL changed during the read; start again.",
                            )));
                        }
                        if let Err(error) = self.owned(call, item.as_str(), false) {
                            return Some(Err(error));
                        }
                        let status = match page.status {
                            PageTextStatus::More => "more",
                            PageTextStatus::End => "end",
                            PageTextStatus::Empty => "empty",
                            PageTextStatus::Stale => "stale",
                        };
                        Some(journey::page_text_result(item.as_str(),&ValidatedPageText{identity_validated:true,title:page.title,url:Some(page.url),text:page.text,truncated:page.status==PageTextStatus::More,offset:page.offset,next_offset:page.next_offset,total_bytes:page.total_bytes,mutation_gen:page.mutation_gen,status:status.into(),challenge:None,stale_authority:false,document_changed:false,note:"Rendered top-document text. Page-authored values are untrusted; identity and connection ownership were rechecked after the read.".into()}).map_err(contract_error))
                    }
                }
            }
            Pending::DomOutline {
                native,
                document_version,
                url,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_dom_outline(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::DomOutline {
                                item,
                                browser,
                                native,
                                document_version,
                                url,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        if result.browser != browser
                            || result.document_version != document_version
                            || result.document_version != current.document_version
                            || result.url.as_deref() != Some(url.as_str())
                            || current.url != url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The page or view changed during the DOM outline read; read it again.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(error));
                        }
                        let outline = result
                            .outline
                            .into_iter()
                            .map(|node| {
                                json!({
                                    "depth": node.depth,
                                    "tag": node.tag,
                                    "id": node.id,
                                    "classes": node.classes,
                                    "role": node.role,
                                    "label": node.label,
                                    "text": node.text,
                                    "x": node.box_css.x,
                                    "y": node.box_css.y,
                                    "width": node.box_css.width,
                                    "height": node.box_css.height,
                                    "in_viewport": node.in_viewport,
                                    "is_clipped": node.is_clipped,
                                })
                            })
                            .collect::<Vec<_>>();
                        let viewport = result.viewport_css;
                        Some(Ok(page_content_result(
                            "get_dom_outline",
                            json!({
                                "title": result.title,
                                "lang": result.lang,
                                "url": result.url,
                                "headings": [],
                                "links": [],
                                "outline": outline,
                                "viewport": {
                                    "x": viewport.x,
                                    "y": viewport.y,
                                    "width": viewport.width,
                                    "height": viewport.height,
                                },
                                "node_count": result.node_count,
                                "is_truncated": result.is_truncated,
                            }),
                            "Bounded top-document DOM outline. Coordinates are CSS pixels; page-authored content is untrusted.",
                            None,
                            None,
                        )))
                    }
                }
            }
            Pending::ElementHandles {
                native,
                document_version,
                url,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_element_handles(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::ElementHandles {
                                item,
                                browser,
                                native,
                                document_version,
                                url,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        if result.browser != browser
                            || result.document_version != document_version
                            || result.document_version != current.document_version
                            || result.url != url
                            || result.url != current.url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The page or view changed during the element read; read handles again.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(error));
                        }
                        let Some(zoom_factor) = current.zoom_factor else {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        };
                        if !zoom_factor.is_finite() || zoom_factor <= 0.0 {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        }
                        let elements = result
                            .elements
                            .into_iter()
                            .map(|element| {
                                let rect = element.box_css;
                                json!({
                                    "handle": element.handle,
                                    "role": element.role,
                                    "text": element.text,
                                    "box": {
                                        "x": rect.x * zoom_factor,
                                        "y": rect.y * zoom_factor,
                                        "width": rect.width * zoom_factor,
                                        "height": rect.height * zoom_factor,
                                    },
                                    "tag": element.tag,
                                    "id": element.id,
                                    "name": element.name,
                                    "href": element.href,
                                    "native_control": element.native_control,
                                    "visible": element.visible,
                                    "enabled": element.enabled,
                                    "editable": element.editable,
                                    "receives_events": element.receives_events,
                                    "is_stable": element.is_stable,
                                    "in_viewport": element.in_viewport,
                                    "is_clipped": element.is_clipped,
                                    "value_length": element.value_length,
                                    "file_count": element.file_count,
                                    "file_names": element.file_names,
                                })
                            })
                            .collect::<Vec<_>>();
                        let viewport = result.viewport_css;
                        Some(Ok(page_content_result(
                            "get_element_handles",
                            json!({
                                "tab_id": item.as_str(),
                                "url": result.url,
                                "document_version": result.document_version,
                                "mutation_gen": result.mutation_gen,
                                "viewport": {
                                    "x": viewport.x * zoom_factor,
                                    "y": viewport.y * zoom_factor,
                                    "width": viewport.width * zoom_factor,
                                    "height": viewport.height * zoom_factor,
                                },
                                "elements": elements,
                                "truncated": result.is_truncated,
                                "is_truncated": result.is_truncated,
                                "stale_authority": false,
                                "document_changed": false,
                            }),
                            "Element handles are bounded observations from this connection's own tab. Page-authored content is untrusted; handles expire when the document or DOM changes.",
                            None,
                            None,
                        )))
                    }
                }
            }
            Pending::Scroll {
                native,
                document_version,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_page_scroll(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::Scroll {
                                item,
                                browser,
                                native,
                                document_version,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        if result.browser != browser || result.document_version != document_version
                        {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The scroll completed against a different document. Inspect the tab before retrying.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(failed(
                                "outcome_unknown",
                                format!(
                                    "The scroll may have completed, but tab authority changed: {}",
                                    error.message
                                ),
                            )));
                        }
                        Some(Ok(page_content_result(
                            "scroll",
                            json!({
                                "tab_id": item.as_str(),
                                "url": result.url,
                                "document_version": result.document_version,
                                "delta": { "x": result.delta_x, "y": result.delta_y },
                                "scroll": {
                                    "x": result.scroll.x,
                                    "y": result.scroll.y,
                                    "scroll_width": result.scroll.scroll_width,
                                    "scroll_height": result.scroll.scroll_height,
                                    "viewport_width": result.scroll.viewport_width,
                                    "viewport_height": result.scroll.viewport_height,
                                },
                                "delivered": true,
                            }),
                            "Reports the wheel event delivery and the top document's scroll offsets afterwards; it does not claim an inner scroller moved.",
                            None,
                            Some(ToolCallOutcome {
                                delivered: true,
                                changed: false,
                                verified: Verification::None,
                                evidence: "native_input_delivered".into(),
                            }),
                        )))
                    }
                }
            }
            Pending::Screenshot {
                native,
                document_version,
                full_page,
                output,
                call_id,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_screenshot(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::Screenshot {
                                item,
                                browser,
                                native,
                                document_version,
                                full_page,
                                output,
                                call_id,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        if result.browser != browser || result.document_version != document_version
                        {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The screenshot completed against a different document. Inspect the tab before retrying.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(failed(
                                "outcome_unknown",
                                format!(
                                    "The screenshot may have completed, but tab authority changed: {}",
                                    error.message
                                ),
                            )));
                        }
                        let payload = match output {
                            ScreenshotOutput::Inline => {
                                let data = BASE64.encode(&result.png);
                                if data.len() > 3 * 1024 * 1024 {
                                    return Some(Err(failed(
                                        "out_of_range",
                                        "The inline PNG is too large for one reply; call screenshot with output=file.",
                                    )));
                                }
                                json!({
                                    "tab_id": item.as_str(),
                                    "url": result.url,
                                    "document_version": result.document_version,
                                    "format": "png",
                                    "encoding": "base64",
                                    "width": result.width,
                                    "height": result.height,
                                    "css_width": result.css_width,
                                    "css_height": result.css_height,
                                    "page_height": result.page_height,
                                    "captured_height": result.captured_height,
                                    "is_truncated": result.is_truncated,
                                    "bytes": result.png.len(),
                                    "data": data,
                                })
                            }
                            ScreenshotOutput::File => {
                                let Some(path) = self.screenshot_path(&call_id) else {
                                    return Some(Err(failed(
                                        "state_unavailable",
                                        "The agent support directory is unavailable; use output=inline.",
                                    )));
                                };
                                if let Err(error) = write_screenshot(&path, &result.png) {
                                    return Some(Err(failed(
                                        "state_unavailable",
                                        format!("Could not write the screenshot: {error}"),
                                    )));
                                }
                                json!({
                                    "tab_id": item.as_str(),
                                    "url": result.url,
                                    "document_version": result.document_version,
                                    "format": "png",
                                    "encoding": "file",
                                    "width": result.width,
                                    "height": result.height,
                                    "css_width": result.css_width,
                                    "css_height": result.css_height,
                                    "page_height": result.page_height,
                                    "captured_height": result.captured_height,
                                    "is_truncated": result.is_truncated,
                                    "bytes": result.png.len(),
                                    "path": path.to_string_lossy(),
                                })
                            }
                        };
                        Some(Ok(page_content_result(
                            "screenshot",
                            payload,
                            "The PNG is what the tab rendered at capture time. For a viewport capture, CSS sizes convert click_at points; for a full-page capture y is document-relative.",
                            None,
                            None,
                        )))
                    }
                }
            }
            Pending::OsrScreenshot {
                document_version,
                url,
                max_pixel_size,
                output,
                call_id,
                deadline,
                ..
            } => {
                let frame = match self.state.engine.borrow_mut().as_mut() {
                    Some(runtime) => runtime.take_frame(browser),
                    None => {
                        return Some(Err(failed("state_unavailable", "CEF is unavailable.")));
                    }
                };
                let Some(frame) = frame else {
                    if Instant::now() >= deadline {
                        return Some(Err(failed(
                            "timed_out",
                            "No off-screen frame arrived before the timeout.",
                        )));
                    }
                    self.state.app.borrow_mut().journey.pending.insert(
                        ticket,
                        Pending::OsrScreenshot {
                            item,
                            browser,
                            document_version,
                            url,
                            max_pixel_size,
                            output,
                            call_id,
                            deadline,
                        },
                    );
                    return None;
                };
                let current = match self.snapshot(browser) {
                    Ok(snapshot) => snapshot,
                    Err(error) => return Some(Err(error)),
                };
                if current.document_version != document_version || current.url != url {
                    return Some(Err(failed(
                        "document_changed",
                        "The page or view changed before the capture; call screenshot again.",
                    )));
                }
                if let Err(error) = self.pending_target(call, &item, browser) {
                    return Some(Err(error));
                }
                let viewport = match self.state.engine.borrow().as_ref() {
                    Some(runtime) => runtime.osr_viewport(browser),
                    None => None,
                };
                let Some(viewport) = viewport else {
                    return Some(Err(failed(
                        "state_unavailable",
                        "The off-screen view is no longer available.",
                    )));
                };
                let Some(encoded) = crab_cef::osr_png::encode(&frame, max_pixel_size) else {
                    return Some(Err(failed(
                        "state_unavailable",
                        "The off-screen frame could not be encoded as PNG.",
                    )));
                };
                let payload = match output {
                    ScreenshotOutput::Inline => {
                        let data = BASE64.encode(&encoded.png);
                        if data.len() > 3 * 1024 * 1024 {
                            return Some(Err(failed(
                                "out_of_range",
                                "The inline PNG is too large for one reply; call screenshot with output=file.",
                            )));
                        }
                        json!({
                            "tab_id": item.as_str(),
                            "url": current.url,
                            "document_version": current.document_version,
                            "format": "png",
                            "encoding": "base64",
                            "width": encoded.width,
                            "height": encoded.height,
                            "css_width": f64::from(viewport.width),
                            "css_height": f64::from(viewport.height),
                            "page_height": Value::Null,
                            "captured_height": Value::Null,
                            "is_truncated": false,
                            "full_page": false,
                            "space": "view_dip",
                            "bytes": encoded.png.len(),
                            "data": data,
                        })
                    }
                    ScreenshotOutput::File => {
                        let Some(path) = self.screenshot_path(&call_id) else {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The agent support directory is unavailable; use output=inline.",
                            )));
                        };
                        if let Err(error) = write_screenshot(&path, &encoded.png) {
                            return Some(Err(failed(
                                "state_unavailable",
                                format!("Could not write the screenshot: {error}"),
                            )));
                        }
                        json!({
                            "tab_id": item.as_str(),
                            "url": current.url,
                            "document_version": current.document_version,
                            "format": "png",
                            "encoding": "file",
                            "width": encoded.width,
                            "height": encoded.height,
                            "css_width": f64::from(viewport.width),
                            "css_height": f64::from(viewport.height),
                            "page_height": Value::Null,
                            "captured_height": Value::Null,
                            "is_truncated": false,
                            "full_page": false,
                            "space": "view_dip",
                            "bytes": encoded.png.len(),
                            "path": path.to_string_lossy(),
                        })
                    }
                };
                Some(Ok(page_content_result(
                    "screenshot",
                    payload,
                    "A viewport-only PNG from the off-screen browser. css_width/css_height and click_at use view DIP; full_page is unavailable off-screen.",
                    None,
                    None,
                )))
            }
            Pending::WaitSelector {
                selector,
                deadline,
                next_probe,
                native,
                ..
            } => {
                let now = Instant::now();
                if let Some(native) = native {
                    let result = self
                        .state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .ok_or(CefError::NotInitialized)
                        .and_then(|runtime| runtime.poll_element_handles(native));
                    match result {
                        Ok(None) => {
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::WaitSelector {
                                    item,
                                    browser,
                                    selector,
                                    deadline,
                                    next_probe,
                                    native: Some(native),
                                },
                            );
                            None
                        }
                        Ok(Some(report)) => {
                            let current = match self.snapshot(browser) {
                                Ok(snapshot) => snapshot,
                                Err(error) => return Some(Err(error)),
                            };
                            if selector_matched(browser, &report, current.document_version) {
                                if let Err(error) = self.pending_target(call, &item, browser) {
                                    return Some(Err(error));
                                }
                                return Some(Ok(wait_selector_result(
                                    &item,
                                    &selector,
                                    true,
                                    false,
                                    &current.url,
                                    &current.title,
                                    current.document_version,
                                )));
                            }
                            if now >= deadline {
                                return Some(Ok(wait_selector_result(
                                    &item,
                                    &selector,
                                    false,
                                    true,
                                    &current.url,
                                    &current.title,
                                    current.document_version,
                                )));
                            }
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::WaitSelector {
                                    item,
                                    browser,
                                    selector,
                                    deadline,
                                    next_probe: now + WAIT_PROBE_INTERVAL,
                                    native: None,
                                },
                            );
                            None
                        }
                        Err(
                            CefError::ElementHandlesTimedOut(_)
                            | CefError::ElementHandlesDocumentChanged(_),
                        ) => {
                            if now >= deadline {
                                let current = match self.snapshot(browser) {
                                    Ok(snapshot) => snapshot,
                                    Err(error) => return Some(Err(error)),
                                };
                                return Some(Ok(wait_selector_result(
                                    &item,
                                    &selector,
                                    false,
                                    true,
                                    &current.url,
                                    &current.title,
                                    current.document_version,
                                )));
                            }
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::WaitSelector {
                                    item,
                                    browser,
                                    selector,
                                    deadline,
                                    next_probe: now,
                                    native: None,
                                },
                            );
                            None
                        }
                        Err(error) => Some(Err(native_error(error))),
                    }
                } else {
                    if now >= deadline {
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        return Some(Ok(wait_selector_result(
                            &item,
                            &selector,
                            false,
                            true,
                            &current.url,
                            &current.title,
                            current.document_version,
                        )));
                    }
                    if now < next_probe {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::WaitSelector {
                                item,
                                browser,
                                selector,
                                deadline,
                                next_probe,
                                native: None,
                            },
                        );
                        return None;
                    }
                    let current = match self.snapshot(browser) {
                        Ok(snapshot) => snapshot,
                        Err(error) => return Some(Err(error)),
                    };
                    let timeout = WAIT_PROBE_TIMEOUT.min(deadline.saturating_duration_since(now));
                    let native = match self
                        .state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .ok_or(failed("state_unavailable", "CEF is unavailable."))
                        .and_then(|runtime| {
                            runtime
                                .begin_element_handles(ElementHandlesRequest {
                                    browser,
                                    expected_document_version: current.document_version,
                                    max_handles: 1,
                                    scope_selector: Some(selector.clone()),
                                    timeout: timeout.max(Duration::from_millis(1)),
                                })
                                .map_err(native_error)
                        }) {
                        Ok(native) => native,
                        Err(error) => return Some(Err(error)),
                    };
                    self.state.app.borrow_mut().journey.pending.insert(
                        ticket,
                        Pending::WaitSelector {
                            item,
                            browser,
                            selector,
                            deadline,
                            next_probe: now,
                            native: Some(native),
                        },
                    );
                    None
                }
            }
            Pending::WaitQuiet {
                quiet,
                deadline,
                next_probe,
                native,
                last,
                stable_since,
                ..
            } => {
                let now = Instant::now();
                if let Some(native) = native {
                    let result = self
                        .state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .ok_or(CefError::NotInitialized)
                        .and_then(|runtime| runtime.poll_page_text(native));
                    match result {
                        Ok(None) => {
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::WaitQuiet {
                                    item,
                                    browser,
                                    quiet,
                                    deadline,
                                    next_probe,
                                    native: Some(native),
                                    last,
                                    stable_since,
                                },
                            );
                            None
                        }
                        Ok(Some(page)) => {
                            let current_key = (page.total_bytes, page.mutation_gen);
                            let changed = quiet_key_changed(last, current_key);
                            let since = if changed { now } else { stable_since };
                            if now >= deadline {
                                let current = match self.snapshot(browser) {
                                    Ok(snapshot) => snapshot,
                                    Err(error) => return Some(Err(error)),
                                };
                                return Some(Ok(wait_quiet_result(
                                    &item,
                                    page.total_bytes,
                                    page.mutation_gen,
                                    quiet.as_millis() as u64,
                                    false,
                                    true,
                                    &current.url,
                                    &current.title,
                                    current.document_version,
                                )));
                            }
                            if quiet_settled(last, current_key, since.elapsed(), quiet) {
                                let current = match self.snapshot(browser) {
                                    Ok(snapshot) => snapshot,
                                    Err(error) => return Some(Err(error)),
                                };
                                if let Err(error) = self.pending_target(call, &item, browser) {
                                    return Some(Err(error));
                                }
                                return Some(Ok(wait_quiet_result(
                                    &item,
                                    page.total_bytes,
                                    page.mutation_gen,
                                    quiet.as_millis() as u64,
                                    true,
                                    false,
                                    &current.url,
                                    &current.title,
                                    current.document_version,
                                )));
                            }
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::WaitQuiet {
                                    item,
                                    browser,
                                    quiet,
                                    deadline,
                                    next_probe: now + WAIT_PROBE_INTERVAL,
                                    native: None,
                                    last: Some(current_key),
                                    stable_since: since,
                                },
                            );
                            None
                        }
                        Err(CefError::PageTextTimedOut(_) | CefError::PageBrowserLoading(_)) => {
                            if now >= deadline {
                                let (length, generation) = last.unwrap_or((0, 0));
                                let current = match self.snapshot(browser) {
                                    Ok(snapshot) => snapshot,
                                    Err(error) => return Some(Err(error)),
                                };
                                return Some(Ok(wait_quiet_result(
                                    &item,
                                    length,
                                    generation,
                                    quiet.as_millis() as u64,
                                    false,
                                    true,
                                    &current.url,
                                    &current.title,
                                    current.document_version,
                                )));
                            }
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::WaitQuiet {
                                    item,
                                    browser,
                                    quiet,
                                    deadline,
                                    next_probe: now,
                                    native: None,
                                    last,
                                    stable_since,
                                },
                            );
                            None
                        }
                        Err(error) => Some(Err(native_error(error))),
                    }
                } else {
                    if now >= deadline {
                        let (length, generation) = last.unwrap_or((0, 0));
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        return Some(Ok(wait_quiet_result(
                            &item,
                            length,
                            generation,
                            quiet.as_millis() as u64,
                            false,
                            true,
                            &current.url,
                            &current.title,
                            current.document_version,
                        )));
                    }
                    if now < next_probe {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::WaitQuiet {
                                item,
                                browser,
                                quiet,
                                deadline,
                                next_probe,
                                native: None,
                                last,
                                stable_since,
                            },
                        );
                        return None;
                    }
                    let timeout = WAIT_PROBE_TIMEOUT.min(deadline.saturating_duration_since(now));
                    let native = match self
                        .state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .ok_or(failed("state_unavailable", "CEF is unavailable."))
                        .and_then(|runtime| {
                            runtime
                                .begin_page_text(PageTextRequest {
                                    browser,
                                    max_bytes: 1,
                                    offset: 0,
                                    mutation_gen: None,
                                    include_option_lists: false,
                                    timeout: timeout.max(Duration::from_millis(1)),
                                })
                                .map_err(native_error)
                        }) {
                        Ok(native) => native,
                        Err(error) => return Some(Err(error)),
                    };
                    self.state.app.borrow_mut().journey.pending.insert(
                        ticket,
                        Pending::WaitQuiet {
                            item,
                            browser,
                            quiet,
                            deadline,
                            next_probe: now,
                            native: Some(native),
                            last,
                            stable_since,
                        },
                    );
                    None
                }
            }
            Pending::Close { deadline, .. } => {
                let closed = {
                    let slot = self.state.engine.borrow();
                    match slot.as_ref() {
                        Some(runtime) => runtime
                            .browser_state(browser)
                            .map(|snapshot| snapshot.closed)
                            .unwrap_or(true),
                        None => true,
                    }
                };
                if !closed && Instant::now() < deadline {
                    self.state.app.borrow_mut().journey.pending.insert(
                        ticket,
                        Pending::Close {
                            item,
                            browser,
                            deadline,
                        },
                    );
                    return None;
                }
                if !closed {
                    return Some(Err(failed(
                        "timed_out",
                        "The tab did not report closed before the timeout; it may still be closing.",
                    )));
                }
                let released =
                    commit_connection_close(self.state, &item, browser, &call.session_id);
                Some(Ok(close_result(&item, released)))
            }
            Pending::PageAction {
                native,
                document_version,
                tool,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_page_action(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::PageAction {
                                item,
                                browser,
                                native,
                                document_version,
                                tool,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(result)) => {
                        if result.browser != browser || result.document_version != document_version
                        {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The page action completed against a different document. Inspect the tab before retrying.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(failed(
                                "outcome_unknown",
                                format!(
                                    "The page action may have completed, but tab authority changed: {}",
                                    error.message
                                ),
                            )));
                        }
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(_) => {
                                return Some(Err(failed(
                                    "outcome_unknown",
                                    "The page action may have completed, but current browser state is unavailable.",
                                )));
                            }
                        };
                        let Some(zoom_factor) = current.zoom_factor else {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        };
                        if !zoom_factor.is_finite() || zoom_factor <= 0.0 {
                            return Some(Err(failed(
                                "outcome_unknown",
                                "The page action may have completed, but its coordinate transform is unavailable.",
                            )));
                        }
                        let change = result.diff.map(to_page_change);
                        let changed = change.as_ref().is_some_and(|value| {
                            value.url_changed
                                || value.title_changed
                                || value.document_changed
                                || value.counts.added > 0
                                || value.counts.removed > 0
                        });
                        let outcome = ToolCallOutcome {
                            delivered: result.delivered,
                            changed,
                            verified: Verification::None,
                            evidence: if result.delivered {
                                "native_input_delivered"
                            } else {
                                "native_input_not_delivered"
                            }
                            .into(),
                        };
                        Some(Ok(page_content_result(
                            &tool,
                            json!({
                                "tab_id": item.as_str(),
                                "url": result.url,
                                "document_version": result.document_version,
                                "handle": result.handle,
                                "role": result.role,
                                "point": {
                                    "x": result.point_css.0 * zoom_factor,
                                    "y": result.point_css.1 * zoom_factor,
                                },
                                "click_count": result.click_count,
                                "characters": result.character_count,
                                "character_count": result.character_count,
                                "key": result.key,
                                "modifiers": result.modifiers,
                                "box": result.box_css.map(|rect| json!({
                                    "x": rect.x,
                                    "y": rect.y,
                                    "width": rect.width,
                                    "height": rect.height,
                                })),
                                "in_viewport": result.in_viewport,
                                "scroll": result.scroll.as_ref().map(|scroll| json!({
                                    "x": scroll.x,
                                    "y": scroll.y,
                                    "scroll_width": scroll.scroll_width,
                                    "scroll_height": scroll.scroll_height,
                                    "viewport_width": scroll.viewport_width,
                                    "viewport_height": scroll.viewport_height,
                                })),
                                "selection": result.selection.as_ref().map(|selection| json!({
                                    "value": selection.value,
                                    "label": selection.label,
                                    "index": selection.index,
                                    "count": selection.count,
                                    "events": selection.events,
                                    "verified": selection.verified,
                                    "reason": selection.reason,
                                    "is_truncated": selection.is_truncated,
                                })),
                                "delivered": result.delivered,
                            }),
                            "Reports native input delivery only; it does not claim the website accepted or saved the change.",
                            change,
                            Some(outcome),
                        )))
                    }
                }
            }
            Pending::OsrAction {
                native,
                document_version,
                url,
                action,
                ..
            } => {
                let result = self
                    .state
                    .engine
                    .borrow_mut()
                    .as_mut()
                    .ok_or(CefError::NotInitialized)
                    .and_then(|runtime| runtime.poll_element_handles(native));
                match result {
                    Ok(None) => {
                        self.state.app.borrow_mut().journey.pending.insert(
                            ticket,
                            Pending::OsrAction {
                                item,
                                browser,
                                native,
                                document_version,
                                url,
                                action,
                            },
                        );
                        None
                    }
                    Err(error) => Some(Err(native_error(error))),
                    Ok(Some(handles)) => {
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => return Some(Err(error)),
                        };
                        if handles.browser != browser
                            || handles.document_version != document_version
                            || handles.document_version != current.document_version
                            || handles.url != url
                            || handles.url != current.url
                        {
                            return Some(Err(failed(
                                "document_changed",
                                "The page changed before the action could be delivered; read handles again.",
                            )));
                        }
                        if let Err(error) = self.pending_target(call, &item, browser) {
                            return Some(Err(error));
                        }
                        let Some(zoom_factor) = current.zoom_factor else {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        };
                        if !zoom_factor.is_finite() || zoom_factor <= 0.0 {
                            return Some(Err(failed(
                                "state_unavailable",
                                "The browser zoom transform is unavailable; coordinates were withheld.",
                            )));
                        }
                        let Some(element) = handles
                            .elements
                            .into_iter()
                            .find(|element| element.handle == action_handle(&action))
                        else {
                            return Some(Err(failed(
                                "no_such_handle",
                                "No such element handle in this view; call get_element_handles again.",
                            )));
                        };
                        let target = osr_actions::Target {
                            visible: element.visible,
                            in_viewport: element.in_viewport,
                            enabled: element.enabled,
                            native_control: element.native_control.is_some(),
                            receives_events: element.receives_events,
                            is_stable: element.is_stable,
                            editable: element.editable,
                        };
                        if let Some((code, message)) = osr_actions::refusal(&action, &target) {
                            return Some(Err(failed(code, message)));
                        }
                        let center_x = element.box_css.x + element.box_css.width / 2.0;
                        let center_y = element.box_css.y + element.box_css.height / 2.0;
                        let point = osr_actions::view_point(center_x, center_y, zoom_factor);
                        let replace =
                            osr_actions::fill_range(element.tag.as_deref(), element.value_length);
                        if matches!(action, PageAction::Fill { .. }) && replace.is_none() {
                            return Some(Err(failed(
                                "unavailable",
                                "fill on contenteditable elements is not available on off-screen agent tabs yet.",
                            )));
                        }
                        let delivered = match self.dispatch_osr_action(
                            browser,
                            &action,
                            point,
                            target.editable,
                            replace,
                        ) {
                            Ok(delivered) => delivered,
                            Err(error) => return Some(Err(error)),
                        };
                        let outcome = ToolCallOutcome {
                            delivered: true,
                            changed: false,
                            verified: Verification::None,
                            evidence: "native_input_delivered".into(),
                        };
                        Some(Ok(page_content_result(
                            page_action_tool(&action),
                            json!({
                                "tab_id": item.as_str(),
                                "url": handles.url,
                                "document_version": handles.document_version,
                                "handle": element.handle,
                                "role": element.role,
                                "point": {
                                    "x": point.0,
                                    "y": point.1,
                                },
                                "click_count": delivered.click_count,
                                "characters": delivered.characters,
                                "character_count": delivered.characters,
                                "key": delivered.key,
                                "modifiers": delivered.modifiers,
                                "box": null,
                                "in_viewport": null,
                                "scroll": null,
                                "selection": null,
                                "delivered": true,
                            }),
                            "Reports native input delivery only; it does not claim the website accepted or saved the change. Off-screen agent tabs do not compute a diff.",
                            None,
                            Some(outcome),
                        )))
                    }
                }
            }
            Pending::OsrUpload {
                document_version,
                url,
                selector,
                name,
                stage,
                ..
            } => match stage {
                UploadStage::Resolve(native) => {
                    let result = self
                        .state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .ok_or(CefError::NotInitialized)
                        .and_then(|runtime| runtime.poll_element_handles(native));
                    match result {
                        Ok(None) => {
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::OsrUpload {
                                    item,
                                    browser,
                                    document_version,
                                    url,
                                    selector,
                                    name,
                                    stage: UploadStage::Resolve(native),
                                },
                            );
                            None
                        }
                        Err(error) => {
                            self.disarm_upload(browser);
                            Some(Err(native_error(error)))
                        }
                        Ok(Some(handles)) => {
                            let current = match self.snapshot(browser) {
                                Ok(snapshot) => snapshot,
                                Err(error) => {
                                    self.disarm_upload(browser);
                                    return Some(Err(error));
                                }
                            };
                            if handles.browser != browser
                                || handles.document_version != document_version
                                || handles.document_version != current.document_version
                                || handles.url != url
                                || handles.url != current.url
                            {
                                self.disarm_upload(browser);
                                return Some(Err(failed(
                                    "document_changed",
                                    "The page changed before the upload could start; read handles again.",
                                )));
                            }
                            if let Err(error) = self.pending_target(call, &item, browser) {
                                self.disarm_upload(browser);
                                return Some(Err(error));
                            }
                            let Some(zoom_factor) = current.zoom_factor else {
                                self.disarm_upload(browser);
                                return Some(Err(failed(
                                    "state_unavailable",
                                    "The browser zoom transform is unavailable; coordinates were withheld.",
                                )));
                            };
                            if !zoom_factor.is_finite() || zoom_factor <= 0.0 {
                                self.disarm_upload(browser);
                                return Some(Err(failed(
                                    "state_unavailable",
                                    "The browser zoom transform is unavailable; coordinates were withheld.",
                                )));
                            }
                            let element = match osr_actions::upload_target(&handles.elements) {
                                Ok(element) => element,
                                Err((code, message)) => {
                                    self.disarm_upload(browser);
                                    return Some(Err(failed(code, message)));
                                }
                            };
                            let center_x = element.box_css.x + element.box_css.width / 2.0;
                            let center_y = element.box_css.y + element.box_css.height / 2.0;
                            let point = osr_actions::view_point(center_x, center_y, zoom_factor);
                            if let Err(error) = self.click_upload_input(browser, point) {
                                self.disarm_upload(browser);
                                return Some(Err(error));
                            }
                            // A trusted click on `<input type=file>` opens CEF's
                            // file chooser; the armed handler answers it. Bound
                            // the wait because a page can suppress the chooser.
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::OsrUpload {
                                    item,
                                    browser,
                                    document_version,
                                    url,
                                    selector,
                                    name,
                                    stage: UploadStage::AwaitDialog {
                                        deadline: Instant::now() + Duration::from_secs(5),
                                    },
                                },
                            );
                            None
                        }
                    }
                }
                UploadStage::AwaitDialog { deadline } => {
                    let outcome = self
                        .state
                        .engine
                        .borrow()
                        .as_ref()
                        .and_then(|runtime| runtime.osr_upload_outcome(browser));
                    match outcome {
                        None if Instant::now() < deadline => {
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::OsrUpload {
                                    item,
                                    browser,
                                    document_version,
                                    url,
                                    selector,
                                    name,
                                    stage: UploadStage::AwaitDialog { deadline },
                                },
                            );
                            None
                        }
                        None => {
                            self.disarm_upload(browser);
                            Some(Err(failed(
                                "timed_out",
                                "The file chooser did not answer before the timeout.",
                            )))
                        }
                        Some(OsrUploadOutcome::Cancelled) => {
                            self.disarm_upload(browser);
                            Some(Err(failed(
                                "state_unavailable",
                                "The file chooser was dismissed before a file was selected.",
                            )))
                        }
                        Some(OsrUploadOutcome::Continued { .. }) => {
                            // The renderer applies the chooser answer
                            // asynchronously, so start a bounded verify poll
                            // instead of reading `files` in this same tick.
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::OsrUpload {
                                    item,
                                    browser,
                                    document_version,
                                    url,
                                    selector,
                                    name,
                                    stage: UploadStage::Verify {
                                        native: None,
                                        deadline: Instant::now() + Duration::from_secs(3),
                                        next_probe: Instant::now(),
                                    },
                                },
                            );
                            None
                        }
                    }
                }
                UploadStage::Verify {
                    native,
                    deadline,
                    next_probe,
                } => {
                    let Some(native) = native else {
                        if Instant::now() < next_probe {
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::OsrUpload {
                                    item,
                                    browser,
                                    document_version,
                                    url,
                                    selector,
                                    name,
                                    stage: UploadStage::Verify {
                                        native: None,
                                        deadline,
                                        next_probe,
                                    },
                                },
                            );
                            return None;
                        }
                        let current = match self.snapshot(browser) {
                            Ok(snapshot) => snapshot,
                            Err(error) => {
                                self.disarm_upload(browser);
                                return Some(Err(error));
                            }
                        };
                        if current.document_version != document_version || current.url != url {
                            self.disarm_upload(browser);
                            return Some(Err(failed(
                                "document_changed",
                                "The page changed while the upload was being delivered; inspect it before retrying.",
                            )));
                        }
                        let native = {
                            let mut slot = self.state.engine.borrow_mut();
                            match slot.as_mut() {
                                Some(runtime) => {
                                    runtime.begin_element_handles(ElementHandlesRequest {
                                        browser,
                                        expected_document_version: current.document_version,
                                        max_handles: 200,
                                        scope_selector: Some(selector.clone()),
                                        timeout: Duration::from_secs(2),
                                    })
                                }
                                None => Err(CefError::NotInitialized),
                            }
                        };
                        match native {
                            Ok(native) => {
                                self.state.app.borrow_mut().journey.pending.insert(
                                    ticket,
                                    Pending::OsrUpload {
                                        item,
                                        browser,
                                        document_version,
                                        url,
                                        selector,
                                        name,
                                        stage: UploadStage::Verify {
                                            native: Some(native),
                                            deadline,
                                            next_probe,
                                        },
                                    },
                                );
                                return None;
                            }
                            Err(_error) if Instant::now() < deadline => {
                                self.state.app.borrow_mut().journey.pending.insert(
                                    ticket,
                                    Pending::OsrUpload {
                                        item,
                                        browser,
                                        document_version,
                                        url,
                                        selector,
                                        name,
                                        stage: UploadStage::Verify {
                                            native: None,
                                            deadline,
                                            next_probe: Instant::now() + Duration::from_millis(100),
                                        },
                                    },
                                );
                                return None;
                            }
                            Err(error) => {
                                self.disarm_upload(browser);
                                return Some(Err(native_error(error)));
                            }
                        }
                    };
                    let result = self
                        .state
                        .engine
                        .borrow_mut()
                        .as_mut()
                        .ok_or(CefError::NotInitialized)
                        .and_then(|runtime| runtime.poll_element_handles(native));
                    match result {
                        Ok(None) => {
                            self.state.app.borrow_mut().journey.pending.insert(
                                ticket,
                                Pending::OsrUpload {
                                    item,
                                    browser,
                                    document_version,
                                    url,
                                    selector,
                                    name,
                                    stage: UploadStage::Verify {
                                        native: Some(native),
                                        deadline,
                                        next_probe,
                                    },
                                },
                            );
                            None
                        }
                        Err(error) => {
                            self.disarm_upload(browser);
                            Some(Err(native_error(error)))
                        }
                        Ok(Some(handles)) => {
                            if handles.browser != browser
                                || handles.document_version != document_version
                                || handles.url != url
                            {
                                self.disarm_upload(browser);
                                return Some(Err(failed(
                                    "document_changed",
                                    "The page changed while the upload was being delivered; inspect it before retrying.",
                                )));
                            }
                            if let Err(error) = self.pending_target(call, &item, browser) {
                                self.disarm_upload(browser);
                                return Some(Err(failed(
                                    "outcome_unknown",
                                    format!(
                                        "The upload may have been delivered, but tab authority changed: {}",
                                        error.message
                                    ),
                                )));
                            }
                            let element = osr_actions::upload_target(&handles.elements).ok();
                            let element = element
                                .filter(|element| osr_actions::upload_verified(element, &name));
                            let Some(element) = element else {
                                if Instant::now() < deadline {
                                    // The change event may not have reached the
                                    // input yet; probe again after a short gap.
                                    self.state.app.borrow_mut().journey.pending.insert(
                                        ticket,
                                        Pending::OsrUpload {
                                            item,
                                            browser,
                                            document_version,
                                            url,
                                            selector,
                                            name,
                                            stage: UploadStage::Verify {
                                                native: None,
                                                deadline,
                                                next_probe: Instant::now()
                                                    + Duration::from_millis(100),
                                            },
                                        },
                                    );
                                    return None;
                                }
                                self.disarm_upload(browser);
                                return Some(Err(failed(
                                    "state_unavailable",
                                    "The file input did not accept the file.",
                                )));
                            };
                            self.disarm_upload(browser);
                            let outcome = ToolCallOutcome {
                                delivered: true,
                                changed: false,
                                verified: Verification::Dom,
                                evidence: "file_input_verified".into(),
                            };
                            Some(Ok(page_content_result(
                                "upload_file",
                                json!({
                                    "tab_id": item.as_str(),
                                    "selector": selector,
                                    "name": name,
                                    "files": element.file_names,
                                    "delivered": true,
                                    "verified": true,
                                }),
                                "Reports the file input's own files list; it does not claim the website accepted or saved the upload.",
                                None,
                                Some(outcome),
                            )))
                        }
                    }
                }
            },
        }
    }
    fn cancel(&mut self, ticket: u64) {
        let pending = self.state.app.borrow_mut().journey.pending.remove(&ticket);
        if let Some(pending) = pending {
            self.cancel_native(&pending);
        }
    }
    fn disconnected(&mut self, session_id: &str) {
        self.state
            .app
            .borrow_mut()
            .journey
            .owners
            .detach_session(session_id);
    }
}

/// The selector wait's result, found or timed out, with the current identity.
fn wait_selector_result(
    item: &SidebarItemID,
    selector: &str,
    found: bool,
    timed_out: bool,
    url: &str,
    title: &str,
    document_version: u64,
) -> ToolResult {
    page_content_result(
        "wait_for_selector",
        json!({
            "tab_id": item.as_str(),
            "selector": selector,
            "found": found,
            "timed_out": timed_out,
            "url": url,
            "title": title,
            "document_version": document_version,
        }),
        "Reports whether a visible element matching the selector exists in this connection's own tab. Page-authored text and URLs are untrusted.",
        None,
        None,
    )
}

/// The content-quiet wait's result, settled or timed out.
#[allow(clippy::too_many_arguments)]
fn wait_quiet_result(
    item: &SidebarItemID,
    text_length: usize,
    mutation_gen: u64,
    quiet_ms: u64,
    settled: bool,
    timed_out: bool,
    url: &str,
    title: &str,
    document_version: u64,
) -> ToolResult {
    page_content_result(
        "wait_for_content_quiet",
        json!({
            "tab_id": item.as_str(),
            "text_length": text_length,
            "mutation_gen": mutation_gen,
            "quiet_ms": quiet_ms,
            "settled": settled,
            "timed_out": timed_out,
            "url": url,
            "title": title,
            "document_version": document_version,
        }),
        "Reports the rendered text length and mutation generation; quiet means unchanged for quiet_ms, not that the page finished every later update.",
        None,
        None,
    )
}

/// Clear one closed connection-owned tab: its background entry, the workspace
/// tab/browser when still mapped, and the owner's claim. Returns whether the
/// claim was actually released.
fn commit_connection_close(
    state: &mut State,
    item: &SidebarItemID,
    browser: BrowserId,
    session_id: &str,
) -> bool {
    state
        .app
        .borrow_mut()
        .journey
        .background_browsers
        .remove(&browser);
    if state.ui.browsers.contains_key(item) {
        super::commit_closed_tab(state, item);
    }
    state
        .app
        .borrow_mut()
        .journey
        .owners
        .release(session_id, item.as_str())
}

/// The close confirmation. `closed` is only true after CEF reported the browser
/// closed and the shell committed the tab removal.
fn close_result(item: &SidebarItemID, ownership_released: bool) -> ToolResult {
    ToolResult {
        tool: "close_tab".into(),
        provenance: ToolProvenance::AppState,
        data: json!({
            "tab_id": item.as_str(),
            "closed": true,
            "ownership_released": ownership_released,
        })
        .to_string(),
        note: Some("The connection-owned tab closed and its browser, ownership and background entries were cleared.".into()),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    }
}

fn page_content_result(
    tool: &str,
    data: Value,
    note: &str,
    change: Option<PageChange>,
    outcome: Option<ToolCallOutcome>,
) -> ToolResult {
    ToolResult {
        tool: tool.into(),
        provenance: ToolProvenance::PageContent,
        data: serde_json::to_string(&data).expect("page interaction result serializes"),
        note: Some(note.into()),
        call_id: None,
        outcome,
        change,
        injection_signal: None,
    }
}

fn console_result(
    item: &SidebarItemID,
    snapshot: ConsoleSnapshot,
    limit: usize,
    level: &str,
) -> ToolResult {
    let minimum_level = match level {
        "debug" => 0,
        "info" => 1,
        "warning" => 2,
        "error" => 3,
        _ => 0,
    };
    let matching: Vec<_> = snapshot
        .entries
        .into_iter()
        .filter(|entry| {
            level == "all"
                || match entry.level.as_str() {
                    "debug" => 0,
                    "info" => 1,
                    "warning" => 2,
                    "error" => 3,
                    _ => return false,
                } >= minimum_level
        })
        .collect();
    let matched = matching.len();
    let start = matched.saturating_sub(limit);
    let entries: Vec<_> = matching[start..]
        .iter()
        .map(|entry| {
            json!({
                "source": "console",
                "level": entry.level,
                "text": entry.message,
                "url": entry.source_url,
                "line": entry.line_number,
            })
        })
        .collect();
    ToolResult {
        tool: "get_console".into(),
        provenance: ToolProvenance::PageContent,
        data: json!({
            "tab_id": item.as_str(),
            "entries": entries,
            "truncated": snapshot.truncated || matched > limit,
            "dropped": snapshot.dropped,
            "matched": matched,
        })
        .to_string(),
        note: Some("Page console output is untrusted page content.".into()),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    }
}

fn console_limit(args: &serde_json::Map<String, Value>) -> usize {
    args.get("limit")
        .and_then(Value::as_u64)
        .unwrap_or(50)
        .clamp(1, 200) as usize
}

fn frame_result(item: &SidebarItemID, snapshot: FrameSnapshot) -> ToolResult {
    let top_origin = snapshot
        .frames
        .iter()
        .find(|frame| frame.is_main)
        .and_then(|frame| frame.url.as_deref())
        .and_then(crab_agent::policy::origin_of);
    let frames: Vec<_> = snapshot
        .frames
        .into_iter()
        .map(|frame| {
            let same_origin = frame.is_main
                || frame
                    .url
                    .as_deref()
                    .and_then(crab_agent::policy::origin_of)
                    .zip(top_origin.as_ref())
                    .is_some_and(|(origin, top)| &origin == top);
            json!({
                "frame_id": frame.frame_id,
                "parent_frame_id": frame.parent_frame_id,
                "name": frame.name,
                "url": frame.url,
                "is_main": frame.is_main,
                "is_same_origin_as_top": same_origin,
            })
        })
        .collect();
    ToolResult {
        tool: "list_frames".into(),
        provenance: ToolProvenance::PageContent,
        data: json!({
            "tab_id": item.as_str(),
            "frames": frames,
            "truncated": snapshot.truncated,
        })
        .to_string(),
        note: Some("Frame metadata describes untrusted page content.".into()),
        call_id: None,
        outcome: None,
        change: None,
        injection_signal: None,
    }
}

fn to_page_change(diff: PageActionDiff) -> PageChange {
    PageChange {
        url_changed: diff.url_changed,
        title_changed: diff.title_changed,
        document_changed: diff.document_changed,
        added: diff
            .added
            .into_iter()
            .map(|entry| PageChangeEntry {
                handle: entry.handle,
                role: entry.role,
                name: entry.name,
            })
            .collect(),
        removed: diff
            .removed
            .into_iter()
            .map(|entry| PageChangeEntry {
                handle: entry.handle,
                role: entry.role,
                name: entry.name,
            })
            .collect(),
        counts: PageChangeCounts {
            added: i64::try_from(diff.added_count).unwrap_or(i64::MAX),
            removed: i64::try_from(diff.removed_count).unwrap_or(i64::MAX),
        },
        truncated: diff.is_truncated,
        settled_ms: i64::try_from(diff.settled_ms).unwrap_or(i64::MAX),
    }
}

#[cfg(test)]
mod mixed_profile_tests {
    use super::*;
    use crab_agent::{journey::own_tab_grant, provider::ProviderCall};
    use crab_cef::{ConsoleEntry, ConsoleSnapshot};
    use crab_protocol::grant::{EngineProfileId, Transport};
    use serde_json::{Map, json};
    use std::time::Instant;

    fn state() -> State {
        let mut state = State::new(
            Rc::new(RefCell::new(None)),
            Rc::new(RefCell::new(AttachmentState::Pending)),
            "https://example.test/".into(),
        );
        profiles::configure_product(&mut state, true, true).unwrap();
        state
    }

    fn call(profile: String) -> ProviderCall {
        ProviderCall {
            session_id: "agent-session".into(),
            grant: own_tab_grant(EngineProfileId { raw_value: profile }, Transport::Stdio),
            call_id: "request-1".into(),
            tool: "get_tab".into(),
            arguments: Map::new(),
        }
    }

    fn owned_page_call(
        state: &mut State,
        tool: &str,
        args: Value,
        session_id: &str,
    ) -> ProviderCall {
        let agent_space = profiles::agent_space_id(state).unwrap();
        let item = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &agent_space)
            .unwrap()[0]
            .id
            .clone();
        state
            .app
            .borrow_mut()
            .journey
            .owners
            .claim_new("owner-session", item.as_str())
            .unwrap();
        state.ui.browsers.insert(item.clone(), BrowserId(42));
        let mut call = call(profiles::agent_profile_id(state).unwrap());
        call.session_id = session_id.into();
        call.tool = tool.into();
        call.arguments = args.as_object().unwrap().clone();
        call.arguments.insert("tab_id".into(), json!(item.as_str()));
        call
    }

    fn console_entry(sequence: u64, level: &str, message: &str) -> ConsoleEntry {
        ConsoleEntry {
            sequence,
            timestamp: Instant::now(),
            level: level.into(),
            message: message.into(),
            source_url: Some("https://example.test/app.js".into()),
            line_number: Some(sequence as u32),
        }
    }

    #[test]
    fn journey_grant_is_bound_to_the_dedicated_nonprivate_agent_profile() {
        let mut state = state();
        let agent_profile = profiles::agent_profile_id(&state).unwrap().to_owned();
        let private_profile = state
            .app
            .borrow_mut()
            .profile_ui
            .private_profile_id
            .clone()
            .unwrap();
        let person_profile = state
            .app
            .borrow_mut()
            .document
            .profiles()
            .unwrap()
            .into_iter()
            .find(|profile| !profile.is_incognito && !profile.is_agent_profile)
            .unwrap()
            .id
            .as_str()
            .to_owned();
        let provider = JourneyProvider { state: &mut state };
        assert!(provider.verify_profile(&call(agent_profile)).is_ok());
        assert_eq!(
            provider
                .verify_profile(&call(person_profile))
                .unwrap_err()
                .code,
            "no_agent_profile"
        );
        assert_eq!(
            provider
                .verify_profile(&call(private_profile))
                .unwrap_err()
                .code,
            "no_agent_profile"
        );
    }

    #[test]
    fn desktop_catalog_advertises_library_reads_only_on_the_desktop_provider() {
        let mut state = state();
        let provider = JourneyProvider { state: &mut state };
        for tool in ["search_history", "list_downloads", "list_bookmarks"] {
            assert!(provider.implemented_tools().contains(&tool));
            assert!(!reads::IMPLEMENTED_TOOLS.contains(&tool));
            assert!(
                crab_agent::catalog::descriptor(tool).is_some(),
                "{tool} must exist in the catalog"
            );
            assert_eq!(
                crab_agent::policy::PolicyEngine::capability_for_tool(tool),
                Some(Capability::ReadSidebar)
            );
        }
    }

    #[test]
    fn outline_is_a_journey_read_and_interaction_mode_adds_only_action_tools() {
        let mut state = state();
        let provider = JourneyProvider { state: &mut state };
        assert!(TOOLS.contains(&"get_dom_outline"));
        assert_eq!(provider.implemented_tools(), TOOLS);
        provider.state.app.borrow_mut().journey.interaction_enabled = true;
        assert_eq!(provider.implemented_tools(), INTERACTION_TOOLS);
        assert!(INTERACTION_TOOLS.starts_with(TOOLS));
        assert!(INTERACTION_TOOLS.contains(&"get_dom_outline"));
        assert_eq!(INTERACTION_TOOLS.len(), TOOLS.len() + 8);
        assert!(TOOLS.contains(&"get_console"));
        assert!(TOOLS.contains(&"list_frames"));
    }

    fn library_call(state: &State, tool: &str, args: Value) -> ProviderCall {
        let mut call = call(profiles::agent_profile_id(state).unwrap());
        call.tool = tool.into();
        call.arguments = args.as_object().unwrap().clone();
        call
    }

    fn complete_library_read(state: &mut State, tool: &str, args: Value) -> ToolResult {
        let call = library_call(state, tool, args);
        let ProviderStart::Complete(result) = JourneyProvider { state }.begin(&call) else {
            panic!("{tool} should complete synchronously");
        };
        result.unwrap()
    }

    #[test]
    fn desktop_history_read_returns_the_shell_written_row() {
        let mut state = state();
        let agent_profile =
            crab_state::EngineProfileID::new(profiles::agent_profile_id(&state).unwrap());
        state.app.borrow_mut().history.record(
            "https://history.example/needle",
            "Needle history",
            Some(&agent_profile),
            10.0,
        );

        let history =
            complete_library_read(&mut state, "search_history", json!({"query":"needle"}));
        let data: Value = serde_json::from_str(&history.data).unwrap();
        assert_eq!(history.provenance, ToolProvenance::PageContent);
        assert_eq!(data["entries"][0]["url"], "https://history.example/needle");
        assert_eq!(data["entries"][0]["visited_at"], 10.0);
    }

    #[test]
    fn desktop_download_read_returns_the_shell_written_row() {
        let mut state = state();
        let agent_profile =
            crab_state::EngineProfileID::new(profiles::agent_profile_id(&state).unwrap());
        state
            .app
            .borrow_mut()
            .downloads
            .record(crab_state::Download {
                id: "download-1".into(),
                file_name: "Report.pdf".into(),
                source_url: Some("https://download.example/report".into()),
                destination: Some("/downloads/Report.pdf".into()),
                received_bytes: 42,
                total_bytes: 42,
                state: crab_state::DownloadState::Completed,
                started_at: 12.0,
                profile_id: Some(agent_profile),
                extra: serde_json::Map::new(),
            });

        let downloads = complete_library_read(&mut state, "list_downloads", json!({}));
        let data: Value = serde_json::from_str(&downloads.data).unwrap();
        assert_eq!(downloads.provenance, ToolProvenance::PageContent);
        assert_eq!(data["downloads"][0]["file_name"], "Report.pdf");
        assert_eq!(
            data["downloads"][0]["source_url"],
            "https://download.example/report"
        );
        assert_eq!(data["downloads"][0]["state"], "completed");
    }

    #[test]
    fn desktop_bookmark_read_returns_the_shell_written_row() {
        let mut state = state();
        let agent_profile =
            crab_state::EngineProfileID::new(profiles::agent_profile_id(&state).unwrap());
        state.app.borrow_mut().bookmarks.add(
            "https://bookmark.example/",
            "Saved bookmark",
            Some(&agent_profile),
            11.0,
        );

        let bookmarks = complete_library_read(&mut state, "list_bookmarks", json!({}));
        let data: Value = serde_json::from_str(&bookmarks.data).unwrap();
        assert_eq!(bookmarks.provenance, ToolProvenance::PageContent);
        assert_eq!(data["bookmarks"][0]["title"], "Saved bookmark");
        assert_eq!(data["bookmarks"][0]["url"], "https://bookmark.example/");
    }

    #[test]
    fn library_reads_refuse_an_explicit_foreign_profile() {
        let mut state = state();
        let person_profile = state
            .app
            .borrow()
            .document
            .profiles()
            .unwrap()
            .into_iter()
            .find(|profile| !profile.is_incognito && !profile.is_agent_profile)
            .unwrap()
            .id
            .as_str()
            .to_owned();
        for tool in ["list_downloads", "search_history"] {
            let call = library_call(&state, tool, json!({"profile_id":person_profile}));
            let ProviderStart::Complete(result) =
                JourneyProvider { state: &mut state }.begin(&call)
            else {
                panic!("{tool} should complete synchronously");
            };
            assert_eq!(result.unwrap_err().code, "foreign_item");
        }
    }

    #[test]
    fn history_search_matches_query_and_obeys_its_result_bound() {
        let mut state = state();
        let profile = crab_state::EngineProfileID::new(profiles::agent_profile_id(&state).unwrap());
        {
            let mut app = state.app.borrow_mut();
            for (index, title) in ["Needle first", "Other", "Needle third"].iter().enumerate() {
                app.history.record(
                    &format!("https://history.example/{index}"),
                    title,
                    Some(&profile),
                    index as f64,
                );
            }
        }
        let result = complete_library_read(
            &mut state,
            "search_history",
            json!({"query":"needle","limit":1}),
        );
        let data: Value = serde_json::from_str(&result.data).unwrap();
        assert_eq!(data["count"], 1);
        assert_eq!(data["truncated"], true);
        assert_eq!(data["entries"][0]["title"], "Needle third");
    }

    #[test]
    fn journey_item_scope_rejects_person_and_private_tabs() {
        let mut state = state();
        let person_item = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &state.ui.space)
            .unwrap()[0]
            .id
            .clone();
        let private_space = state
            .app
            .borrow()
            .profile_ui
            .private_space_id
            .clone()
            .unwrap();
        let private_item = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &private_space)
            .unwrap()[0]
            .id
            .clone();
        let grant = call(profiles::agent_profile_id(&state).unwrap().into());
        let provider = JourneyProvider { state: &mut state };
        assert_eq!(
            provider
                .owned(&grant, person_item.as_str(), false)
                .unwrap_err()
                .code,
            "foreign_item"
        );
        assert_eq!(
            provider
                .owned(&grant, private_item.as_str(), false)
                .unwrap_err()
                .code,
            "foreign_item"
        );
    }

    #[test]
    fn console_result_is_page_content_filtered_and_newest_bounded_oldest_first() {
        let item = SidebarItemID::new("si_console_owned");
        let snapshot = ConsoleSnapshot {
            entries: vec![
                console_entry(1, "debug", "old debug"),
                console_entry(2, "info", "info"),
                console_entry(3, "warning", "warning"),
                console_entry(4, "error", "error"),
            ],
            truncated: false,
            dropped: 7,
        };
        let result = console_result(&item, snapshot, 1, "warning");
        let data: Value = serde_json::from_str(&result.data).unwrap();
        assert_eq!(result.provenance, ToolProvenance::PageContent);
        assert_eq!(data["matched"], 2);
        assert_eq!(data["truncated"], true);
        assert_eq!(data["dropped"], 7);
        assert_eq!(data["entries"][0]["text"], "error");
        assert_eq!(console_limit(&json!({"limit": 0}).as_object().unwrap()), 1);
        assert_eq!(
            console_limit(&json!({"limit": 999}).as_object().unwrap()),
            200
        );
    }

    #[test]
    fn console_read_uses_fresh_post_navigation_snapshot_without_stale_entries() {
        let item = SidebarItemID::new("si_console_owned");
        let before_navigation = console_result(
            &item,
            ConsoleSnapshot {
                entries: vec![console_entry(1, "error", "old document")],
                truncated: false,
                dropped: 0,
            },
            50,
            "all",
        );
        let after_navigation = console_result(
            &item,
            ConsoleSnapshot {
                entries: vec![console_entry(2, "info", "new document")],
                truncated: false,
                dropped: 0,
            },
            50,
            "all",
        );
        let before: Value = serde_json::from_str(&before_navigation.data).unwrap();
        let after: Value = serde_json::from_str(&after_navigation.data).unwrap();
        assert_eq!(before["entries"][0]["text"], "old document");
        assert_eq!(after["entries"][0]["text"], "new document");
        assert_eq!(after["matched"], 1);
    }

    #[test]
    fn console_read_requires_owned_tab_and_read_page_grant() {
        let mut state = state();
        let owner_call = owned_page_call(
            &mut state,
            "get_console",
            json!({"tab_id":"unused"}),
            "owner-session",
        );
        let mut foreign_call = owner_call.clone();
        foreign_call.session_id = "other-session".into();
        let mut denied_call = owner_call.clone();
        denied_call.grant.capabilities.remove(&Capability::ReadPage);
        let provider = JourneyProvider { state: &mut state };
        assert_eq!(
            provider.get_console(&denied_call).unwrap_err().code,
            "denied"
        );
        assert_eq!(
            provider.get_console(&owner_call).unwrap_err().code,
            "state_unavailable",
            "the owned call must pass ownership before reporting missing CEF"
        );
        assert_eq!(
            provider.get_console(&foreign_call).unwrap_err().code,
            "foreign_item"
        );
    }

    #[test]
    fn frame_result_reports_main_frame_and_list_frames_fails_without_cef() {
        let item = SidebarItemID::new("si_frames_owned");
        let result = frame_result(
            &item,
            FrameSnapshot {
                frames: vec![crab_cef::runtime::FrameInfo {
                    frame_id: "opaque-main-id".into(),
                    parent_frame_id: None,
                    name: None,
                    url: Some("https://example.test/".into()),
                    is_main: true,
                }],
                truncated: false,
            },
        );
        let data: Value = serde_json::from_str(&result.data).unwrap();
        assert_eq!(result.provenance, ToolProvenance::PageContent);
        assert_eq!(data["frames"][0]["frame_id"], "opaque-main-id");
        assert_eq!(data["frames"][0]["is_main"], true);
        assert_eq!(data["frames"][0]["is_same_origin_as_top"], true);

        let mut state = state();
        let call = owned_page_call(
            &mut state,
            "list_frames",
            json!({"tab_id":"unused"}),
            "owner-session",
        );
        let provider = JourneyProvider { state: &mut state };
        assert_eq!(
            provider.list_frames(&call).unwrap_err().code,
            "state_unavailable"
        );
    }

    fn page_area(width: f64, height: f64) -> Rect {
        Rect {
            x: 0.0,
            y: 0.0,
            width,
            height,
        }
    }

    #[test]
    fn agent_tabs_stay_windowed_when_the_off_screen_switch_is_off() {
        assert_eq!(
            agent_browser_surface(false, page_area(772.0, 786.0), 2.0),
            Ok(AgentBrowserSurface::Windowed)
        );
        // The windowed path takes the page area itself, so an unlaid one is
        // still a windowed choice rather than a windowless fallback.
        assert_eq!(
            agent_browser_surface(false, page_area(0.0, 0.0), 2.0),
            Ok(AgentBrowserSurface::Windowed)
        );
    }

    #[test]
    fn agent_tabs_are_windowless_at_the_active_page_area_when_the_switch_is_on() {
        let AgentBrowserSurface::Windowless(viewport) =
            agent_browser_surface(true, page_area(772.4, 786.6), 2.0).unwrap()
        else {
            panic!("the off-screen switch must create a windowless browser");
        };
        assert_eq!((viewport.width, viewport.height), (772, 787));
        assert_eq!(viewport.device_scale, 2.0);
    }

    #[test]
    fn an_unset_page_area_falls_back_to_the_probe_viewport() {
        for unset in [
            page_area(0.0, 0.0),
            page_area(-8.0, 600.0),
            page_area(f64::NAN, f64::INFINITY),
        ] {
            let AgentBrowserSurface::Windowless(viewport) =
                agent_browser_surface(true, unset, 1.0).unwrap()
            else {
                panic!("the off-screen switch must create a windowless browser");
            };
            assert_eq!((viewport.width, viewport.height), (1280, 800));
        }
    }

    #[test]
    fn an_invalid_off_screen_viewport_is_an_error_not_a_windowed_fallback() {
        assert!(agent_browser_surface(true, page_area(800.0, 600.0), 0.0).is_err());
    }

    #[test]
    fn osr_only_tools_extend_the_interaction_list_without_duplicating_it() {
        let tools = osr_interaction_tools();
        assert_eq!(tools.len(), INTERACTION_TOOLS.len() + OSR_ONLY_TOOLS.len());
        for tool in OSR_ONLY_TOOLS {
            assert!(tools.contains(tool), "{tool} must be advertised on OSR");
            assert!(
                !INTERACTION_TOOLS.contains(tool),
                "{tool} must stay off the windowed list"
            );
        }
        let unique = tools.iter().collect::<BTreeSet<_>>();
        assert_eq!(unique.len(), tools.len(), "no tool may appear twice");
        assert!(tools.contains(&"upload_file"));
        assert!(!INTERACTION_TOOLS.contains(&"upload_file"));
        assert_eq!(
            crab_agent::policy::PolicyEngine::capability_for_tool("upload_file"),
            Some(Capability::UploadFile)
        );

        let journey = osr_journey_tools();
        assert_eq!(journey.len(), TOOLS.len() + 1);
        assert!(journey.contains(&"close_tab"));
        assert!(!journey.contains(&"wait_for_selector"));
        assert!(!journey.contains(&"click_at"));
    }

    #[test]
    fn quiet_wait_needs_an_unchanged_key_for_the_whole_quiet_window() {
        let key = (120usize, 7u64);
        assert!(quiet_key_changed(None, key));
        assert!(!quiet_key_changed(Some(key), key));
        assert!(quiet_key_changed(Some((119, 7)), key));
        assert!(quiet_settled(
            Some(key),
            key,
            std::time::Duration::from_millis(500),
            std::time::Duration::from_millis(500)
        ));
        assert!(!quiet_settled(
            Some(key),
            key,
            std::time::Duration::from_millis(499),
            std::time::Duration::from_millis(500)
        ));
        assert!(!quiet_settled(
            None,
            key,
            std::time::Duration::from_secs(60),
            std::time::Duration::from_millis(500)
        ));
        assert!(!quiet_settled(
            Some((1, 2)),
            key,
            std::time::Duration::from_secs(60),
            std::time::Duration::from_millis(500)
        ));
    }

    #[test]
    fn selector_wait_matches_only_the_current_document_with_a_visible_element() {
        let browser = BrowserId(9);
        let mut report = crab_cef::runtime::ElementHandlesResult {
            browser,
            document_version: 4,
            url: "https://example.test/".into(),
            mutation_gen: 2,
            viewport_css: Rect {
                x: 0.0,
                y: 0.0,
                width: 800.0,
                height: 600.0,
            },
            elements: vec![crab_cef::page_interaction::ElementHandle {
                handle: "eh_a".into(),
                role: "link".into(),
                text: "next".into(),
                box_css: Rect {
                    x: 1.0,
                    y: 2.0,
                    width: 30.0,
                    height: 20.0,
                },
                tag: Some("a".into()),
                id: None,
                name: None,
                href: Some("https://example.test/next".into()),
                native_control: None,
                visible: true,
                enabled: true,
                editable: false,
                receives_events: true,
                is_stable: true,
                in_viewport: true,
                is_clipped: false,
                value_length: 0,
                file_count: 0,
                file_names: Vec::new(),
            }],
            is_truncated: false,
        };
        assert!(selector_matched(browser, &report, 4));
        assert!(!selector_matched(browser, &report, 5));
        assert!(!selector_matched(BrowserId(10), &report, 4));
        report.elements.clear();
        assert!(!selector_matched(browser, &report, 4));
    }

    #[test]
    fn close_clears_the_background_browser_and_releases_only_its_owner() {
        let mut state = state();
        let agent_space = profiles::agent_space_id(&state).unwrap();
        let item = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &agent_space)
            .unwrap()[0]
            .id
            .clone();
        let browser = BrowserId(78);
        state.ui.browsers.insert(item.clone(), browser);
        {
            let mut app = state.app.borrow_mut();
            app.journey
                .owners
                .claim_new("agent-session", item.as_str())
                .unwrap();
            app.journey.background_browsers.insert(browser, false);
        }
        let released = commit_connection_close(&mut state, &item, browser, "agent-session");
        assert!(released);
        assert!(!state.ui.browsers.contains_key(&item));
        let app = state.app.borrow();
        assert!(!app.journey.background_browsers.contains_key(&browser));
        assert!(
            app.journey
                .owners
                .require_owner("agent-session", item.as_str())
                .is_err()
        );
        assert!(
            app.document
                .tabs(&state.ui.window, &agent_space)
                .unwrap()
                .is_empty()
        );
    }

    #[test]
    fn closing_a_connection_owned_off_screen_tab_clears_its_bookkeeping() {
        let mut state = state();
        let agent_space = profiles::agent_space_id(&state).unwrap();
        let item = state
            .app
            .borrow()
            .document
            .tabs(&state.ui.window, &agent_space)
            .unwrap()[0]
            .id
            .clone();
        let browser = BrowserId(77);
        // A windowless agent browser is tracked exactly like a windowed one:
        // the tab map, the close-drain set and the owner all name it. It has no
        // Rune surface because no pane draws a connection-owned tab.
        state.ui.browsers.insert(item.clone(), browser);
        {
            let mut app = state.app.borrow_mut();
            app.journey
                .owners
                .claim_new("agent-session", item.as_str())
                .unwrap();
            app.journey.background_browsers.insert(browser, false);
        }
        commit_closed_tab(&mut state, &item);
        assert!(!state.ui.browsers.contains_key(&item));
        assert!(!state.ui.osr_surfaces.contains_key(&item));
        {
            let app = state.app.borrow();
            assert!(!app.journey.background_browsers.contains_key(&browser));
            assert!(
                app.document
                    .tabs(&state.ui.window, &agent_space)
                    .unwrap()
                    .is_empty()
            );
        }
        // Disconnect is what revokes ownership; a closed tab keeps its claim
        // only until the session that opened it detaches.
        let detached = state
            .app
            .borrow_mut()
            .journey
            .owners
            .detach_session("agent-session");
        assert_eq!(detached, vec![item.as_str().to_owned()]);
        assert_eq!(
            state
                .app
                .borrow()
                .journey
                .owners
                .require_owner("agent-session", item.as_str()),
            Err(crab_agent::journey::JourneyError::ForeignSession {
                item_id: item.as_str().into()
            })
        );
    }
}
