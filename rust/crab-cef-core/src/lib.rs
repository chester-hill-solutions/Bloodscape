//! The windowed CEF engine behind [`BrowserCore`].
//!
//! The shell keeps native CEF rendering and input; this adapter is only the
//! engine seam. It owns the tab identities and the document versions the core
//! request model needs, and it turns CEF's asynchronous begin/poll requests into
//! the synchronous answers `BrowserCore` promises.
//!
//! It deliberately has no opinion about windows, spaces or profiles: a shell
//! that already has a displayed browser can adopt it, and a caller with no
//! window can create one.

#![cfg(all(target_os = "macos", feature = "native-host"))]

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine as _;
use crab_browser_core::{BrowserCore, CoreError, CoreResult, Request, TabInfo};
use crab_cef::page_interaction::{
    ElementHandlesRequest, PageAction, PageActionRequest, ScreenshotRequest,
};
use crab_cef::page_text::PageTextRequest;
use crab_cef::runtime::{BrowserId, CefError, CefRuntime, HostWindowId, ProfileSpec, Rect};
use serde_json::{json, Value};

const DEFAULT_TIMEOUT: Duration = Duration::from_secs(10);

#[derive(Clone, Copy)]
enum HistoryStep {
    Back,
    Forward,
    Reload,
}

/// One CEF engine as `BrowserCore` sees it.
pub struct CefBrowser<'a> {
    runtime: &'a mut CefRuntime,
    host_window: HostWindowId,
    bounds: Rect,
    tabs: BTreeMap<String, BrowserId>,
    versions: BTreeMap<String, u64>,
    active: Option<String>,
    next_id: u64,
    timeout: Duration,
}

impl<'a> CefBrowser<'a> {
    /// An engine that creates its own tabs inside `bounds`.
    pub fn new(runtime: &'a mut CefRuntime, bounds: Rect) -> Self {
        Self::new_in_window(runtime, HostWindowId::PRIMARY, bounds)
    }

    /// An engine that creates its tabs inside one selected native host window.
    pub fn new_in_window(
        runtime: &'a mut CefRuntime,
        host_window: HostWindowId,
        bounds: Rect,
    ) -> Self {
        Self {
            runtime,
            host_window,
            bounds,
            tabs: BTreeMap::new(),
            versions: BTreeMap::new(),
            active: None,
            next_id: 1,
            timeout: DEFAULT_TIMEOUT,
        }
    }

    /// An engine whose tab already exists and is displayed by the shell.
    ///
    /// `adopt` answers `active_tab` with the existing browser so a shared
    /// journey can run against a real windowed tab instead of opening one.
    pub fn adopt(runtime: &'a mut CefRuntime, browser: BrowserId, bounds: Rect) -> Self {
        let mut adapter = Self::new(runtime, bounds);
        adapter.tabs.insert("cef_tab_1".into(), browser);
        adapter.active = Some("cef_tab_1".into());
        adapter
    }

    /// Register a tab the shell already created, so its id can be used on the
    /// core surface without creating a second browser.
    pub fn attach(&mut self, tab: impl Into<String>, browser: BrowserId) {
        self.tabs.insert(tab.into(), browser);
    }

    pub fn with_timeout(mut self, timeout: Duration) -> Self {
        self.timeout = timeout;
        self
    }

    fn browser(&self, tab: &str) -> CoreResult<BrowserId> {
        self.tabs
            .get(tab)
            .copied()
            .ok_or_else(|| CoreError::new("no_such_tab", "The tab is gone."))
    }

    fn tab_arg(&self, request: &Request) -> CoreResult<(String, BrowserId)> {
        let tab = request
            .arguments
            .get("tab_id")
            .and_then(Value::as_str)
            .ok_or_else(|| CoreError::new("missing", "tab_id is required"))?
            .to_owned();
        let browser = self.browser(&tab)?;
        Ok((tab, browser))
    }

    /// The document identity CEF wants on every page request.
    fn document_version(&mut self, tab: &str, browser: BrowserId) -> CoreResult<u64> {
        if let Some(version) = self.versions.get(tab) {
            return Ok(*version);
        }
        let version = self
            .runtime
            .browser_state(browser)
            .map_err(map_error)?
            .document_version;
        self.versions.insert(tab.to_owned(), version);
        Ok(version)
    }

    /// Pump CEF until `poll` produces an answer, or the timeout expires.
    fn wait<T>(
        &mut self,
        mut poll: impl FnMut(&mut CefRuntime) -> Result<Option<T>, CefError>,
    ) -> CoreResult<T> {
        let deadline = Instant::now() + self.timeout;
        loop {
            self.runtime.pump().map_err(map_error)?;
            if let Some(value) = poll(self.runtime).map_err(map_error)? {
                return Ok(value);
            }
            if Instant::now() >= deadline {
                return Err(CoreError::new(
                    "timeout",
                    "CEF did not answer the page request in time.",
                ));
            }
            std::thread::sleep(Duration::from_millis(3));
        }
    }

    /// Pump CEF until the main frame stops loading, so page reads and actions
    /// are not answered for a document that is still being replaced.
    fn wait_loaded(&mut self, browser: BrowserId) -> CoreResult<()> {
        let deadline = Instant::now() + self.timeout;
        loop {
            self.runtime.pump().map_err(map_error)?;
            let snapshot = self.runtime.browser_state(browser).map_err(map_error)?;
            if snapshot.closed {
                return Err(CoreError::new(
                    "no_such_tab",
                    "The tab closed while loading.",
                ));
            }
            if !snapshot.loading {
                return Ok(());
            }
            if Instant::now() >= deadline {
                return Err(CoreError::new(
                    "timeout",
                    "The page did not finish loading in time.",
                ));
            }
            std::thread::sleep(Duration::from_millis(5));
        }
    }

    fn open_tab(&mut self, url: &str) -> CoreResult<Value> {
        let browser = self
            .runtime
            .create_browser_in_window(self.host_window, &ProfileSpec::default(), self.bounds, url)
            .map_err(map_error)?;
        self.wait_loaded(browser)?;
        let tab = format!("cef_tab_{}", self.next_id);
        self.next_id += 1;
        self.tabs.insert(tab.clone(), browser);
        self.active = Some(tab.clone());
        Ok(json!({"tab_id": tab, "url": url}))
    }

    fn page_text(&mut self, request: &Request) -> CoreResult<Value> {
        let (tab, browser) = self.tab_arg(request)?;
        let offset = request
            .arguments
            .get("offset")
            .and_then(Value::as_u64)
            .unwrap_or(0) as usize;
        let max_bytes = request
            .arguments
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(32_768) as usize;
        let id = self
            .runtime
            .begin_page_text(PageTextRequest {
                browser,
                max_bytes,
                offset,
                mutation_gen: None,
                include_option_lists: false,
                timeout: self.timeout,
            })
            .map_err(map_error)?;
        let result = self.wait(|runtime| runtime.poll_page_text(id))?;
        self.versions.insert(tab.clone(), result.document_version);
        Ok(json!({
            "tab_id": tab,
            "url": result.url,
            "title": result.title,
            "text": result.text,
            "offset": result.offset,
            "next_offset": result.next_offset,
            "status": match result.status {
                crab_cef::page_text::PageTextStatus::More => "more",
                crab_cef::page_text::PageTextStatus::End => "end",
                crab_cef::page_text::PageTextStatus::Empty => "empty",
                crab_cef::page_text::PageTextStatus::Stale => "stale",
            },
            "total_bytes": result.total_bytes,
            "mutation_gen": result.mutation_gen,
            "document_changed": false,
            "stale_authority": false,
            "truncated": result.status == crab_cef::page_text::PageTextStatus::More,
        }))
    }

    fn element_handles(&mut self, request: &Request) -> CoreResult<Value> {
        let (tab, browser) = self.tab_arg(request)?;
        let version = self.document_version(&tab, browser)?;
        let max_handles = request
            .arguments
            .get("max_handles")
            .and_then(Value::as_u64)
            .unwrap_or(200)
            .clamp(1, 1_000) as usize;
        let id = self
            .runtime
            .begin_element_handles(ElementHandlesRequest {
                browser,
                expected_document_version: version,
                max_handles,
                scope_selector: None,
                timeout: self.timeout,
            })
            .map_err(map_error)?;
        let result = self.wait(|runtime| runtime.poll_element_handles(id))?;
        self.versions.insert(tab.clone(), result.document_version);
        let elements: Vec<Value> = result
            .elements
            .iter()
            .map(|element| {
                json!({
                    "handle": element.handle,
                    "role": element.role,
                    "text": element.text,
                    "tag": element.tag,
                    "id": element.id,
                    "name": element.name,
                    "href": element.href,
                    "native_control": element.native_control,
                    "box": {
                        "x": element.box_css.x,
                        "y": element.box_css.y,
                        "width": element.box_css.width,
                        "height": element.box_css.height,
                    },
                    "point": {
                        "x": element.box_css.x + element.box_css.width / 2.0,
                        "y": element.box_css.y + element.box_css.height / 2.0,
                    },
                    "visible": element.visible,
                    "enabled": element.enabled,
                    "editable": element.editable,
                    "receives_events": element.receives_events,
                    "is_stable": element.is_stable,
                    "in_viewport": element.in_viewport,
                    "is_clipped": element.is_clipped,
                })
            })
            .collect();
        Ok(json!({
            "tab_id": tab,
            "url": result.url,
            "document_version": result.document_version,
            "mutation_gen": result.mutation_gen,
            "elements": elements,
            "is_truncated": result.is_truncated,
            "stale_authority": false,
            "document_changed": false,
            "coordinates": "page",
        }))
    }

    fn click(&mut self, request: &Request) -> CoreResult<Value> {
        let (tab, browser) = self.tab_arg(request)?;
        let handle = request
            .arguments
            .get("handle")
            .and_then(Value::as_str)
            .ok_or_else(|| CoreError::new("missing", "handle is required"))?
            .to_owned();
        let click_count = request
            .arguments
            .get("click_count")
            .and_then(Value::as_u64)
            .unwrap_or(1)
            .clamp(1, 2) as u8;
        let version = self.document_version(&tab, browser)?;
        let id = self
            .runtime
            .begin_page_action(PageActionRequest {
                browser,
                expected_document_version: version,
                timeout: self.timeout,
                include_diff: false,
                action: PageAction::Click {
                    handle,
                    click_count,
                },
            })
            .map_err(map_error)?;
        let result = self.wait(|runtime| runtime.poll_page_action(id))?;
        self.versions.insert(tab.clone(), result.document_version);
        Ok(json!({
            "tab_id": tab,
            "url": result.url,
            "handle": result.handle,
            "role": result.role,
            "point": {"x": result.point_css.0, "y": result.point_css.1},
            "click_count": result.click_count,
            "delivered": result.delivered,
        }))
    }

    fn screenshot(&mut self, request: &Request) -> CoreResult<Value> {
        let (tab, browser) = self.tab_arg(request)?;
        let version = self.document_version(&tab, browser)?;
        let max_pixel_size = request
            .arguments
            .get("max_pixel_size")
            .and_then(Value::as_u64)
            .unwrap_or(1_200)
            .clamp(1, 4_000) as u32;
        let full_page = request
            .arguments
            .get("full_page")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let id = self
            .runtime
            .begin_screenshot(ScreenshotRequest {
                browser,
                expected_document_version: version,
                max_pixel_size,
                full_page,
                timeout: self.timeout,
            })
            .map_err(map_error)?;
        let result = self.wait(|runtime| runtime.poll_screenshot(id))?;
        self.versions.insert(tab.clone(), result.document_version);
        Ok(json!({
            "tab_id": tab,
            "url": result.url,
            "format": "png",
            "encoding": "base64",
            "width": result.width,
            "height": result.height,
            "css_width": result.css_width,
            "css_height": result.css_height,
            "is_truncated": result.is_truncated,
            "bytes": result.png.len(),
            "data": BASE64.encode(&result.png),
        }))
    }

    fn close_tab(&mut self, request: &Request) -> CoreResult<Value> {
        let (tab, browser) = self.tab_arg(request)?;
        self.runtime.close(browser).map_err(map_error)?;
        self.tabs.remove(&tab);
        self.versions.remove(&tab);
        if self.active.as_deref() == Some(tab.as_str()) {
            self.active = self.tabs.keys().next().cloned();
        }
        Ok(json!({"tab_id": tab, "closed": true}))
    }

    /// Run one engine navigation and wait for the document that follows it.
    fn navigate_history(&mut self, tab: &str, step: HistoryStep) -> CoreResult<()> {
        let browser = self.browser(tab)?;
        match step {
            HistoryStep::Back => self.runtime.back(browser).map_err(map_error)?,
            HistoryStep::Forward => self.runtime.forward(browser).map_err(map_error)?,
            HistoryStep::Reload => self.runtime.reload(browser).map_err(map_error)?,
        }
        self.wait_loaded(browser)?;
        self.versions.remove(tab);
        Ok(())
    }
}

impl BrowserCore for CefBrowser<'_> {
    fn execute(&mut self, request: &Request) -> CoreResult<Value> {
        match request.tool.as_str() {
            "open_tab" => {
                let url = request
                    .arguments
                    .get("url")
                    .and_then(Value::as_str)
                    .unwrap_or("about:blank")
                    .to_owned();
                self.open_tab(&url)
            }
            "navigate" => {
                let (tab, browser) = self.tab_arg(request)?;
                let url = request
                    .arguments
                    .get("url")
                    .and_then(Value::as_str)
                    .ok_or_else(|| CoreError::new("missing", "url is required"))?
                    .to_owned();
                self.runtime.load_url(browser, &url).map_err(map_error)?;
                self.versions.remove(&tab);
                self.wait_loaded(browser)?;
                Ok(json!({"tab_id": tab, "url": url}))
            }
            "get_page_text" => self.page_text(request),
            "get_element_handles" => self.element_handles(request),
            "click" => self.click(request),
            "screenshot" => self.screenshot(request),
            "close_tab" => self.close_tab(request),
            other => Err(CoreError::new(
                "state_unavailable",
                format!("{other} is not implemented by the CEF adapter"),
            )),
        }
    }

    fn tabs(&self) -> Vec<TabInfo> {
        self.tabs
            .iter()
            .map(|(tab, id)| {
                let snapshot = self.runtime.browser_state(*id).ok();
                TabInfo {
                    id: tab.clone(),
                    target: format!("{:?}", id),
                    title: snapshot
                        .as_ref()
                        .map(|snapshot| snapshot.title.clone())
                        .unwrap_or_default(),
                    url: snapshot
                        .as_ref()
                        .map(|snapshot| snapshot.url.clone())
                        .unwrap_or_default(),
                    loading: snapshot
                        .as_ref()
                        .map(|snapshot| snapshot.loading)
                        .unwrap_or(false),
                }
            })
            .collect()
    }

    fn active_tab(&self) -> Option<String> {
        self.active.clone()
    }

    fn back(&mut self, tab: &str) -> CoreResult<()> {
        self.navigate_history(tab, HistoryStep::Back)
    }

    fn forward(&mut self, tab: &str) -> CoreResult<()> {
        self.navigate_history(tab, HistoryStep::Forward)
    }

    fn reload(&mut self, tab: &str) -> CoreResult<()> {
        self.navigate_history(tab, HistoryStep::Reload)
    }

    fn close_tab(&mut self, tab: &str) -> CoreResult<()> {
        let browser = self.browser(tab)?;
        self.runtime.close(browser).map_err(map_error)?;
        self.tabs.remove(tab);
        self.versions.remove(tab);
        if self.active.as_deref() == Some(tab) {
            self.active = self.tabs.keys().next().cloned();
        }
        Ok(())
    }
}

fn map_error(error: CefError) -> CoreError {
    let code = match error {
        CefError::PageActionTimedOut(_)
        | CefError::PageTextTimedOut(_)
        | CefError::ElementHandlesTimedOut(_)
        | CefError::ScreenshotTimedOut(_) => "timeout",
        CefError::PageActionRefused(_, _) => "not_actionable",
        CefError::UnknownBrowser(_)
        | CefError::BrowserCreationFailed
        | CefError::PageBrowserClosed(_) => "no_such_tab",
        _ => "state_unavailable",
    };
    CoreError::new(code, error.to_string())
}
