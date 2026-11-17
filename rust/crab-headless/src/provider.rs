//! Own-tab browser provider backed by headless Chromium over CDP.

use crate::cdp::Cdp;
use crab_agent::{
    policy::sensitive_category,
    provider::{BrowserProvider, ProviderCall, ProviderError, ProviderResult, ProviderStart},
    reads::{self, LiveTab, ReadContext},
};
use crab_protocol::{
    grant::SessionGrant,
    tool::{ToolProvenance, ToolResult},
};
use crab_state::{EngineProfileID, PaneID, SidebarItemID, SpaceID, WindowID, WorkspaceDocument};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::io::Cursor;
use std::path::Path;
use std::time::{Duration, Instant};

const WINDOW: &str = "ws_headless";
const SPACE: &str = "sp_headless";
const PANE: &str = "pn_headless";
const FIRST_ITEM: &str = "si_headless_1";
const VIEWPORT_WIDTH: f64 = 1280.0;
const VIEWPORT_HEIGHT: f64 = 800.0;
const MAX_TABS: usize = 12;
const MAX_SCREENSHOT_BYTES: usize = 8 * 1024 * 1024;
const MAX_FILL_BYTES: usize = 32_768;

const TOOLS: &[&str] = &[
    "list_windows",
    "list_spaces",
    "list_tabs",
    "get_tab",
    "get_active_context",
    "list_profiles",
    "open_tab",
    "navigate",
    "wait_for_navigation",
    "get_page_text",
    "screenshot",
    "get_element_handles",
    "click",
    "fill",
    "press_key",
    "select_option",
    "scroll",
    "scroll_into_view",
    "click_at",
    "get_dom_outline",
    "get_console",
    "wait_for_selector",
    "wait_for_content_quiet",
    "close_tab",
    "list_downloads",
    "upload_file",
    "list_frames",
];

#[derive(Clone)]
enum WaitKind {
    Navigation,
    Selector(String),
    ContentQuiet { quiet: Duration },
}

#[derive(Clone)]
struct WaitState {
    item: SidebarItemID,
    kind: WaitKind,
    deadline: Instant,
    last: u64,
    stable_since: Instant,
}

struct TabState {
    session: String,
    target: String,
    url: String,
    title: String,
    loading: bool,
}

pub struct HeadlessProvider {
    cdp: Cdp,
    document: WorkspaceDocument,
    window: WindowID,
    space: SpaceID,
    profile: EngineProfileID,
    tabs: BTreeMap<String, TabState>,
    active: Option<SidebarItemID>,
    next_id: u64,
    document_version: u64,
    console: BTreeMap<String, Vec<Value>>,
    waits: BTreeMap<u64, WaitState>,
    next_wait: u64,
    downloads: BTreeMap<String, Value>,
    download_dir: std::path::PathBuf,
    support: std::path::PathBuf,
    frame_contexts: BTreeMap<String, u64>,
}

impl HeadlessProvider {
    pub fn start(chrome: &Path, support: &Path, url: &str, sandbox: bool) -> Result<Self, String> {
        let cache = support.join("chromium");
        std::fs::create_dir_all(&cache).map_err(|error| error.to_string())?;
        let mut extra = vec![
            "--disable-dev-shm-usage".to_string(),
            "--disable-features=Translate,MediaRouter".to_string(),
            "--disable-gpu".to_string(),
        ];
        if !sandbox {
            extra.push("--no-sandbox".into());
            extra.push("--disable-setuid-sandbox".into());
        }
        let cdp = Cdp::launch(chrome, &cache, &extra)?;
        let download_dir = support.join("downloads");
        std::fs::create_dir_all(&download_dir).map_err(|error| error.to_string())?;

        let profile = EngineProfileID::new("pf_headless");
        let document = WorkspaceDocument::bootstrap_single_tab(
            profile.clone(),
            "Headless Agent",
            "headless-agent",
            WindowID::new(WINDOW),
            SpaceID::new(SPACE),
            PaneID::new(PANE),
            SidebarItemID::new(FIRST_ITEM),
            "New tab",
            Some(url.to_owned()),
        );
        let mut value = document.to_value().map_err(|error| error.to_string())?;
        value["document"]["profiles"][0]["isAgentProfile"] = json!(true);
        let document =
            WorkspaceDocument::from_json(&value.to_string()).map_err(|error| error.to_string())?;

        let mut provider = Self {
            cdp,
            document,
            window: WindowID::new(WINDOW),
            space: SpaceID::new(SPACE),
            profile,
            tabs: BTreeMap::new(),
            active: Some(SidebarItemID::new(FIRST_ITEM)),
            next_id: 2,
            document_version: 1,
            console: BTreeMap::new(),
            waits: BTreeMap::new(),
            next_wait: 1,
            downloads: BTreeMap::new(),
            download_dir,
            support: support.to_path_buf(),
            frame_contexts: BTreeMap::new(),
        };
        provider.attach_new_target(FIRST_ITEM.to_owned(), url)?;
        let download_path = provider.download_dir.to_string_lossy().to_string();
        provider
            .cdp
            .call(
                "Browser.setDownloadBehavior",
                json!({"behavior": "allow", "downloadPath": download_path, "eventsEnabled": true}),
                None,
            )
            .map_err(|error| format!("could not enable downloads: {error}"))?;
        Ok(provider)
    }

    fn attach_new_target(&mut self, item: String, url: &str) -> Result<(), String> {
        let target = self
            .cdp
            .call("Target.createTarget", json!({"url": "about:blank"}), None)?;
        let target_id = target
            .get("targetId")
            .and_then(Value::as_str)
            .ok_or_else(|| "Target.createTarget returned no targetId".to_string())?
            .to_owned();
        let attached = self.cdp.call(
            "Target.attachToTarget",
            json!({"targetId": target_id, "flatten": true}),
            None,
        )?;
        let session = attached
            .get("sessionId")
            .and_then(Value::as_str)
            .ok_or_else(|| "Target.attachToTarget returned no sessionId".to_string())?
            .to_owned();
        self.cdp.call("Page.enable", json!({}), Some(&session))?;
        let _ = self.cdp.call("Runtime.enable", json!({}), Some(&session));
        let _ = self.cdp.call("Log.enable", json!({}), Some(&session));
        let _ = self.cdp.call("DOM.enable", json!({}), Some(&session));
        self.cdp.call(
            "Emulation.setDeviceMetricsOverride",
            json!({
                "width": VIEWPORT_WIDTH,
                "height": VIEWPORT_HEIGHT,
                "deviceScaleFactor": 1,
                "mobile": false,
            }),
            Some(&session),
        )?;
        let item_id = SidebarItemID::new(item.clone());
        self.tabs.insert(
            item,
            TabState {
                session,
                target: target_id,
                url: url.to_owned(),
                title: "New tab".into(),
                loading: false,
            },
        );
        if !url.is_empty() && url != "about:blank" {
            self.navigate_to(&item_id, url)?;
        }
        Ok(())
    }

    fn navigate_to(&mut self, item: &SidebarItemID, url: &str) -> Result<(), String> {
        let Some(tab) = self.tabs.get(item.as_str()) else {
            return Err(format!("unknown tab {}", item.as_str()));
        };
        let session = tab.session.clone();
        self.cdp
            .call("Page.navigate", json!({"url": url}), Some(&session))?;
        self.document_version += 1;
        self.frame_contexts.clear();
        if let Some(tab) = self.tabs.get_mut(item.as_str()) {
            tab.url = url.to_owned();
            tab.loading = true;
        }
        Ok(())
    }

    fn evaluate(&mut self, item: &SidebarItemID, expression: &str) -> Result<Value, String> {
        let Some(tab) = self.tabs.get(item.as_str()) else {
            return Err(format!("unknown tab {}", item.as_str()));
        };
        let session = tab.session.clone();
        let result = self.cdp.call(
            "Runtime.evaluate",
            json!({"expression": expression, "returnByValue": true, "awaitPromise": true}),
            Some(&session),
        )?;
        Ok(result
            .get("result")
            .and_then(|value| value.get("value"))
            .cloned()
            .unwrap_or(Value::Null))
    }

    fn refresh_tab(&mut self, item: &SidebarItemID) {
        let Ok(url) = self.evaluate(item, "location.href") else {
            return;
        };
        let Ok(title) = self.evaluate(item, "document.title") else {
            return;
        };
        let Ok(ready) = self.evaluate(item, "document.readyState") else {
            return;
        };
        if let Some(tab) = self.tabs.get_mut(item.as_str()) {
            if let Some(url) = url.as_str() {
                tab.url = url.to_owned();
            }
            if let Some(title) = title.as_str() {
                tab.title = title.to_owned();
            }
            tab.loading = ready.as_str() != Some("complete");
        }
    }

    fn live(&self) -> BTreeMap<String, LiveTab> {
        self.tabs
            .iter()
            .map(|(id, tab)| {
                (
                    id.clone(),
                    LiveTab {
                        engine_tab_id: Some(format!("tb_{}", tab.target)),
                        title: tab.title.clone(),
                        url: tab.url.clone(),
                        is_loading: tab.loading,
                        can_go_back: false,
                        can_go_forward: false,
                        progress: if tab.loading { 0.5 } else { 1.0 },
                        is_muted: false,
                        zoom_factor: Some(1.0),
                        failure: None,
                        last_page_read_timed_out_at: None,
                    },
                )
            })
            .collect()
    }

    fn resolve(&self, raw: &str) -> Result<SidebarItemID, ProviderError> {
        if let Some(target) = raw.strip_prefix("tb_") {
            if let Some((item, _)) = self.tabs.iter().find(|(_, tab)| tab.target == target) {
                return Ok(SidebarItemID::new(item.clone()));
            }
        }
        let item = SidebarItemID::new(raw);
        if !self.tabs.contains_key(item.as_str()) {
            return Err(ProviderError::new(
                "no_such_tab",
                format!("No headless tab with id {raw}."),
            ));
        }
        Ok(item)
    }

    /// Smoke path for `--once`: wait for the initial tab, read its text and
    /// optionally write a PNG.
    pub fn smoke(&mut self, url: &str, png: Option<&Path>) -> Result<Value, String> {
        let item = SidebarItemID::new(FIRST_ITEM);
        if !url.is_empty() && url != "about:blank" {
            self.navigate_to(&item, url)?;
        }
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            let ready = self
                .evaluate(&item, "document.readyState")
                .unwrap_or(Value::Null);
            if ready.as_str() == Some("complete") {
                break;
            }
            if Instant::now() >= deadline {
                return Err("page did not settle before the smoke deadline".into());
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        self.refresh_tab(&item);
        let text = self
            .evaluate(&item, "document.body ? document.body.innerText : ''")?
            .as_str()
            .unwrap_or_default()
            .to_owned();
        let tab = self.tabs.get(item.as_str());
        let mut payload = json!({
            "tab_id": item.as_str(),
            "url": tab.map(|tab| tab.url.clone()),
            "title": tab.map(|tab| tab.title.clone()),
            "text": text,
        });
        if let Some(path) = png {
            let session = tab
                .map(|tab| tab.session.clone())
                .ok_or_else(|| "tab is gone".to_string())?;
            let shot = self.cdp.call(
                "Page.captureScreenshot",
                json!({"format": "png", "captureBeyondViewport": false}),
                Some(&session),
            )?;
            let data = shot
                .get("data")
                .and_then(Value::as_str)
                .ok_or_else(|| "no screenshot data".to_string())?;
            let bytes = base64_decode(data)?;
            std::fs::write(path, &bytes).map_err(|error| error.to_string())?;
            payload["png"] = json!(path.display().to_string());
            payload["bytes"] = json!(bytes.len());
        }
        Ok(payload)
    }

    fn tool(&self, tool: &str, data: Value) -> ToolResult {
        ToolResult {
            tool: tool.into(),
            provenance: ToolProvenance::PageContent,
            data: serde_json::to_string(&data).expect("headless result serializes"),
            note: Some(
                "Headless Chromium over CDP; page-authored title, URL and text are untrusted."
                    .into(),
            ),
            call_id: None,
            outcome: None,
            change: None,
            injection_signal: None,
        }
    }
}

impl BrowserProvider for HeadlessProvider {
    fn implemented_tools(&self) -> &[&str] {
        TOOLS
    }

    fn known_ids(&self) -> BTreeSet<String> {
        let mut known = BTreeSet::new();
        known.insert(WINDOW.into());
        known.insert(SPACE.into());
        known.insert(self.profile.raw_value.clone());
        known.extend(self.tabs.keys().cloned());
        known
    }

    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        self.collect_events();
        if let Some(wait) = self.begin_wait(call) {
            return wait;
        }
        if matches!(
            call.tool.as_str(),
            "list_windows"
                | "list_spaces"
                | "list_tabs"
                | "get_tab"
                | "get_active_context"
                | "list_profiles"
        ) {
            let live = self.live();
            let context = ReadContext {
                document: &self.document,
                active_window: &self.window,
                live: &live,
            };
            return ProviderStart::Complete(
                reads::read(&call.tool, &call.arguments, &self.grant(call), &context)
                    .map_err(|error| ProviderError::new(error.code(), error.to_string())),
            );
        }
        let result = self.begin_sync(call);
        self.collect_events();
        ProviderStart::Complete(result)
    }

    fn poll(&mut self, call: &ProviderCall, ticket: u64) -> Option<ProviderResult> {
        self.collect_events();
        let state = self.waits.get(&ticket).cloned()?;
        let (result, done) = match &state.kind {
            WaitKind::Navigation => {
                let ready = self
                    .evaluate(&state.item, "document.readyState")
                    .unwrap_or(Value::Null);
                if ready.as_str() == Some("complete") {
                    self.refresh_tab(&state.item);
                    let tab = self.tabs.get(state.item.as_str());
                    (
                        Ok(self.tool(
                            "wait_for_navigation",
                            json!({
                                "tab_id": state.item.as_str(),
                                "url": tab.map(|tab| tab.url.clone()),
                                "title": tab.map(|tab| tab.title.clone()),
                                "is_loading": false,
                                "timed_out": false,
                            }),
                        )),
                        true,
                    )
                } else if Instant::now() >= state.deadline {
                    self.refresh_tab(&state.item);
                    let tab = self.tabs.get(state.item.as_str());
                    (
                        Ok(self.tool(
                            "wait_for_navigation",
                            json!({
                                "tab_id": state.item.as_str(),
                                "url": tab.map(|tab| tab.url.clone()),
                                "title": tab.map(|tab| tab.title.clone()),
                                "is_loading": true,
                                "timed_out": true,
                            }),
                        )),
                        true,
                    )
                } else {
                    (Ok(self.tool("wait_for_navigation", Value::Null)), false)
                }
            }
            WaitKind::Selector(selector) => {
                let script = format!(
                    "(() => {{ try {{ return !!document.querySelector({}); }} catch(e) {{ return 'invalid'; }} }})()",
                    json_string(selector)
                );
                match self.evaluate(&state.item, &script) {
                    Ok(value) if value.as_bool() == Some(true) => (
                        Ok(self.tool(
                            "wait_for_selector",
                            json!({"tab_id": state.item.as_str(), "selector": selector, "found": true, "timed_out": false}),
                        )),
                        true,
                    ),
                    Ok(value) if value.as_str() == Some("invalid") => (
                        Err(ProviderError::new(
                            "invalid_selector",
                            "The CSS selector is invalid.",
                        )),
                        true,
                    ),
                    Err(error) => (
                        Err(ProviderError::new("state_unavailable", error)),
                        true,
                    ),
                    _ => {
                        if Instant::now() >= state.deadline {
                            (
                                Ok(self.tool(
                                    "wait_for_selector",
                                    json!({"tab_id": state.item.as_str(), "selector": selector, "found": false, "timed_out": true}),
                                )),
                                true,
                            )
                        } else {
                            (Ok(self.tool("wait_for_selector", Value::Null)), false)
                        }
                    }
                }
            }
            WaitKind::ContentQuiet { quiet } => {
                let script = "(() => ((document.body && document.body.innerText) || '').length)()";
                let length = self
                    .evaluate(&state.item, script)
                    .ok()
                    .and_then(|value| value.as_u64())
                    .unwrap_or(0);
                if length != state.last {
                    let mut next = state.clone();
                    next.last = length;
                    next.stable_since = Instant::now();
                    self.waits.insert(ticket, next);
                    (Ok(self.tool("wait_for_content_quiet", Value::Null)), false)
                } else if state.stable_since.elapsed() >= *quiet {
                    (
                        Ok(self.tool(
                            "wait_for_content_quiet",
                            json!({"tab_id": state.item.as_str(), "text_length": length, "settled": true, "timed_out": false}),
                        )),
                        true,
                    )
                } else if Instant::now() >= state.deadline {
                    (
                        Ok(self.tool(
                            "wait_for_content_quiet",
                            json!({"tab_id": state.item.as_str(), "text_length": length, "settled": false, "timed_out": true}),
                        )),
                        true,
                    )
                } else {
                    (Ok(self.tool("wait_for_content_quiet", Value::Null)), false)
                }
            }
        };
        if done {
            self.waits.remove(&ticket);
            let _ = call;
            Some(result)
        } else {
            None
        }
    }

    fn cancel(&mut self, ticket: u64) {
        self.waits.remove(&ticket);
    }

    fn disconnected(&mut self, _: &str) {}
}

impl HeadlessProvider {
    fn begin_wait(&mut self, call: &ProviderCall) -> Option<ProviderStart> {
        let kind = match call.tool.as_str() {
            "wait_for_navigation" => WaitKind::Navigation,
            "wait_for_selector" => {
                let Some(selector) = call.arguments.get("selector").and_then(Value::as_str) else {
                    return Some(ProviderStart::Complete(Err(ProviderError::new(
                        "missing",
                        "selector is required",
                    ))));
                };
                WaitKind::Selector(selector.to_owned())
            }
            "wait_for_content_quiet" => WaitKind::ContentQuiet {
                quiet: Duration::from_millis(
                    call.arguments
                        .get("quiet_ms")
                        .and_then(Value::as_u64)
                        .unwrap_or(500)
                        .clamp(1, 10_000),
                ),
            },
            _ => return None,
        };
        let item = match self.tab_item(call) {
            Ok(item) => item,
            Err(error) => return Some(ProviderStart::Complete(Err(error))),
        };
        let timeout = call
            .arguments
            .get("timeout_ms")
            .and_then(Value::as_u64)
            .unwrap_or(10_000)
            .clamp(1, 120_000);
        let ticket = self.next_wait;
        self.next_wait += 1;
        self.waits.insert(
            ticket,
            WaitState {
                item,
                kind,
                deadline: Instant::now() + Duration::from_millis(timeout),
                last: u64::MAX,
                stable_since: Instant::now(),
            },
        );
        Some(ProviderStart::Pending(ticket))
    }

    fn grant(&self, call: &ProviderCall) -> SessionGrant {
        call.grant.clone()
    }

    fn begin_sync(&mut self, call: &ProviderCall) -> ProviderResult {
        match call.tool.as_str() {
            "open_tab" => {
                if self.tabs.len() >= MAX_TABS {
                    return Err(ProviderError::new(
                        "out_of_range",
                        format!("The headless tab limit is {MAX_TABS}."),
                    ));
                }
                let url = call
                    .arguments
                    .get("url")
                    .and_then(Value::as_str)
                    .unwrap_or("about:blank")
                    .to_owned();
                let item = format!("si_headless_{}", self.next_id);
                let pane = format!("pn_headless_{}", self.next_id + 1);
                self.next_id += 2;
                let item_id = SidebarItemID::new(item.clone());
                self.document
                    .open_tab(
                        &self.window,
                        &self.space,
                        PaneID::new(pane),
                        item_id.clone(),
                        None,
                        Some(url.clone()),
                        true,
                    )
                    .map_err(|error| ProviderError::new("state_unavailable", error.to_string()))?;
                self.attach_new_target(item.clone(), &url)
                    .map_err(|error| ProviderError::new("state_unavailable", error))?;
                self.active = Some(item_id.clone());
                Ok(self.tool(
                    "open_tab",
                    json!({
                        "tab_id": item,
                        "window_id": WINDOW,
                        "space_id": SPACE,
                        "url": url,
                    }),
                ))
            }
            "navigate" => {
                let raw = call
                    .arguments
                    .get("tab_id")
                    .and_then(Value::as_str)
                    .ok_or_else(|| ProviderError::new("missing", "tab_id is required"))?;
                let url = call
                    .arguments
                    .get("url")
                    .and_then(Value::as_str)
                    .ok_or_else(|| ProviderError::new("missing", "url is required"))?;
                let item = self.resolve(raw)?;
                self.navigate_to(&item, url)
                    .map_err(|error| ProviderError::new("state_unavailable", error))?;
                if let Some(tab) = self.tabs.get_mut(item.as_str()) {
                    tab.url = url.to_owned();
                }
                Ok(self.tool("navigate", json!({"tab_id": item.as_str(), "url": url})))
            }
            "wait_for_navigation" => {
                let raw = call
                    .arguments
                    .get("tab_id")
                    .and_then(Value::as_str)
                    .ok_or_else(|| ProviderError::new("missing", "tab_id is required"))?;
                let timeout = call
                    .arguments
                    .get("timeout_ms")
                    .and_then(Value::as_u64)
                    .unwrap_or(10_000)
                    .clamp(1, 120_000);
                let item = self.resolve(raw)?;
                let deadline = Instant::now() + Duration::from_millis(timeout);
                loop {
                    let ready = self
                        .evaluate(&item, "document.readyState")
                        .unwrap_or(Value::Null);
                    if ready.as_str() == Some("complete") {
                        self.refresh_tab(&item);
                        let tab = self.tabs.get(item.as_str());
                        return Ok(self.tool(
                            "wait_for_navigation",
                            json!({
                                "tab_id": item.as_str(),
                                "url": tab.map(|tab| tab.url.clone()),
                                "title": tab.map(|tab| tab.title.clone()),
                                "is_loading": false,
                                "timed_out": false,
                            }),
                        ));
                    }
                    if Instant::now() >= deadline {
                        self.refresh_tab(&item);
                        let tab = self.tabs.get(item.as_str());
                        return Ok(self.tool(
                            "wait_for_navigation",
                            json!({
                                "tab_id": item.as_str(),
                                "url": tab.map(|tab| tab.url.clone()),
                                "title": tab.map(|tab| tab.title.clone()),
                                "is_loading": true,
                                "timed_out": true,
                            }),
                        ));
                    }
                    std::thread::sleep(Duration::from_millis(50));
                }
            }
            "get_page_text" => {
                let raw = call
                    .arguments
                    .get("tab_id")
                    .and_then(Value::as_str)
                    .ok_or_else(|| ProviderError::new("missing", "tab_id is required"))?;
                let item = self.resolve(raw)?;
                self.refresh_tab(&item);
                let text = self
                    .evaluate(&item, "document.body ? document.body.innerText : ''")
                    .map_err(|error| ProviderError::new("state_unavailable", error))?;
                let text = text.as_str().unwrap_or_default().to_owned();
                let offset = call
                    .arguments
                    .get("offset")
                    .and_then(Value::as_u64)
                    .unwrap_or(0) as usize;
                let limit = call
                    .arguments
                    .get("limit")
                    .and_then(Value::as_u64)
                    .unwrap_or(32_768) as usize;
                let mut start = offset.min(text.len());
                while start > 0 && !text.is_char_boundary(start) {
                    start -= 1;
                }
                let mut end = (start + limit).min(text.len());
                while end > start && !text.is_char_boundary(end) {
                    end -= 1;
                }
                let slice = &text[start..end];
                let more = end < text.len();
                let tab = self.tabs.get(item.as_str());
                Ok(self.tool(
                    "get_page_text",
                    json!({
                        "tab_id": item.as_str(),
                        "url": tab.map(|tab| tab.url.clone()),
                        "title": tab.map(|tab| tab.title.clone()),
                        "text": slice,
                        "offset": start,
                        "next_offset": end,
                        "status": if more { "more" } else { "end" },
                        "total_bytes": text.len(),
                        "mutation_gen": 0,
                        "document_changed": false,
                        "stale_authority": false,
                        "truncated": more,
                    }),
                ))
            }
            "get_element_handles" => self.handles(call),
            "click" => self.click(call),
            "fill" => self.fill(call),
            "press_key" => self.press_key(call),
            "select_option" => self.select_option(call),
            "scroll" => self.scroll(call),
            "scroll_into_view" => self.scroll_into_view(call),
            "click_at" => self.click_at(call),
            "get_dom_outline" => self.dom_outline(call),
            "get_console" => self.console_entries(call),
            "wait_for_selector" => self.wait_for_selector(call),
            "wait_for_content_quiet" => self.wait_for_content_quiet(call),
            "close_tab" => self.close_tab(call),
            "list_downloads" => self.list_downloads(call),
            "upload_file" => self.upload_file(call),
            "list_frames" => self.list_frames(call),
            "screenshot" => self.screenshot(call),
            _ => Err(ProviderError::new(
                "state_unavailable",
                "This tool is not implemented by the headless browser.",
            )),
        }
    }

    fn tab_item(&self, call: &ProviderCall) -> Result<SidebarItemID, ProviderError> {
        let raw = call
            .arguments
            .get("tab_id")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "tab_id is required"))?;
        self.resolve(raw)
    }

    fn sensitive_error(&self, item: &SidebarItemID) -> Option<ProviderError> {
        let url = self.tabs.get(item.as_str())?.url.clone();
        let category = sensitive_category(&url)?;
        Some(ProviderError::new(
            "confirmation_required",
            format!("{category} sites require the person's approval; headless has no approval channel yet."),
        ))
    }

    fn frame_from_handle(handle: &str) -> Option<String> {
        let rest = handle.strip_prefix("eh_")?;
        let (frame, index) = rest.rsplit_once('_')?;
        (frame.len() == 32 && index.chars().all(|ch| ch.is_ascii_digit())).then(|| frame.to_owned())
    }

    fn resolve_element(
        &mut self,
        item: &SidebarItemID,
        handle: &str,
    ) -> Result<Value, ProviderError> {
        let script = RESOLVE_SCRIPT.replace("__HANDLE__", &json_string(handle));
        let frame = Self::frame_from_handle(handle);
        let mut value = if let Some(frame) = &frame {
            let context = self.frame_context(item, frame)?;
            self.evaluate_in_context(item, context, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?
        } else {
            self.evaluate(item, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?
        };
        if let Some(frame) = frame {
            value["frame_id"] = json!(frame);
        }
        if value.get("found").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::new(
                "no_such_handle",
                "The handle is stale or does not exist in this document.",
            ));
        }
        Ok(value)
    }

    fn actionability(&self, value: &Value, editable: bool) -> Result<(), ProviderError> {
        if value.get("visible").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::new(
                "not_displayed",
                "The element is not displayed.",
            ));
        }
        if value.get("in_viewport").and_then(Value::as_bool) != Some(true)
            || value.get("receives_events").and_then(Value::as_bool) != Some(true)
        {
            return Err(ProviderError::new(
                "not_actionable",
                "The element is covered or its centre is outside the viewport.",
            ));
        }
        if value.get("enabled").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::new(
                "not_actionable",
                "The element is disabled.",
            ));
        }
        if editable && value.get("editable").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::new(
                "not_editable",
                "The element is not editable.",
            ));
        }
        Ok(())
    }

    fn handles(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let frame_id = call
            .arguments
            .get("frame_id")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let max = call
            .arguments
            .get("max_handles")
            .and_then(Value::as_u64)
            .unwrap_or(200)
            .clamp(1, 1000);
        let selector = match call.arguments.get("selector") {
            None | Some(Value::Null) => "null".to_string(),
            Some(Value::String(selector)) => json_string(selector),
            Some(_) => {
                return Err(ProviderError::new(
                    "unknown_value",
                    "selector must be a string",
                ));
            }
        };
        let prefix = frame_id
            .as_ref()
            .map(|frame| format!("eh_{frame}_"))
            .unwrap_or_else(|| "eh_".into());
        let script = HANDLES_SCRIPT
            .replace("__SELECTOR__", &selector)
            .replace("__MAX__", &max.to_string())
            .replace("__PREFIX__", &json_string(&prefix));
        let value = if let Some(frame_id) = &frame_id {
            let context = self.frame_context(&item, frame_id)?;
            self.evaluate_in_context(&item, context, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?
        } else {
            self.evaluate(&item, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?
        };
        let elements = value
            .get("elements")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        if elements.is_empty()
            && value.get("invalid_selector").and_then(Value::as_bool) == Some(true)
        {
            return Err(ProviderError::new(
                "invalid_selector",
                "The CSS selector is invalid.",
            ));
        }
        let tab = self.tabs.get(item.as_str());
        let mut data = value.clone();
        data["tab_id"] = json!(item.as_str());
        data["url"] = json!(tab.map(|tab| tab.url.clone()));
        data["stale_authority"] = json!(false);
        data["document_changed"] = json!(false);
        if let Some(frame_id) = frame_id {
            data["frame_id"] = json!(frame_id);
            data["coordinates"] = json!("frame");
        }
        Ok(self.tool("get_element_handles", data))
    }

    fn click(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        let handle = call
            .arguments
            .get("handle")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "handle is required"))?;
        let value = self.resolve_element(&item, handle)?;
        self.actionability(&value, false)?;
        let mut x = value
            .pointer("/point/x")
            .and_then(Value::as_f64)
            .unwrap_or(0.0);
        let mut y = value
            .pointer("/point/y")
            .and_then(Value::as_f64)
            .unwrap_or(0.0);
        if let Some(frame) = value.get("frame_id").and_then(Value::as_str) {
            let (origin_x, origin_y) = self.frame_owner_origin(&item, frame)?;
            x += origin_x;
            y += origin_y;
        }
        let count = call
            .arguments
            .get("click_count")
            .and_then(Value::as_u64)
            .unwrap_or(1)
            .clamp(1, 2);
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        for (kind, buttons) in [("mouseMoved", 0), ("mousePressed", 1), ("mouseReleased", 0)] {
            self.cdp
                .call(
                    "Input.dispatchMouseEvent",
                    json!({"type": kind, "x": x, "y": y, "button": "left", "buttons": buttons, "clickCount": count}),
                    Some(&session),
                )
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
        }
        Ok(self.tool(
            "click",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "handle": handle,
                "role": value.get("role").cloned().unwrap_or(Value::Null),
                "point": {"x": x, "y": y},
                "click_count": count,
                "delivered": true,
            }),
        ))
    }

    fn fill(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        let handle = call
            .arguments
            .get("handle")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "handle is required"))?;
        let text = call
            .arguments
            .get("text")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "text is required"))?;
        if text.len() > MAX_FILL_BYTES {
            return Err(ProviderError::new(
                "out_of_range",
                format!("fill text exceeds {MAX_FILL_BYTES} bytes"),
            ));
        }
        let value = self.resolve_element(&item, handle)?;
        self.actionability(&value, true)?;
        if !value.get("native_control").is_none_or(Value::is_null) {
            return Err(ProviderError::new(
                "not_actionable",
                "Native pickers are not filled in the headless backend.",
            ));
        }
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let focus = FOCUS_SELECT_SCRIPT.replace("__HANDLE__", &json_string(handle));
        let focused = if let Some(frame) = value.get("frame_id").and_then(Value::as_str) {
            let context = self.frame_context(&item, frame)?;
            self.evaluate_in_context(&item, context, &focus)
        } else {
            self.evaluate(&item, &focus)
        }
        .map_err(|error| ProviderError::new("state_unavailable", error))?;
        if focused.get("found").and_then(Value::as_bool) != Some(true) {
            return Err(ProviderError::new("no_such_handle", "The handle is stale."));
        }
        if text.is_empty() {
            self.cdp
                .call(
                    "Input.dispatchKeyEvent",
                    json!({"type": "keyDown", "key": "Backspace", "code": "Backspace", "windowsVirtualKeyCode": 8, "nativeVirtualKeyCode": 0}),
                    Some(&session),
                )
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
            self.cdp
                .call(
                    "Input.dispatchKeyEvent",
                    json!({"type": "keyUp", "key": "Backspace", "code": "Backspace", "windowsVirtualKeyCode": 8, "nativeVirtualKeyCode": 0}),
                    Some(&session),
                )
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
        } else {
            self.cdp
                .call("Input.insertText", json!({"text": text}), Some(&session))
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
        }
        Ok(self.tool(
            "fill",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "handle": handle,
                "role": value.get("role").cloned().unwrap_or(Value::Null),
                "characters": text.chars().count(),
                "character_count": text.chars().count(),
                "delivered": true,
            }),
        ))
    }

    fn press_key(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        let handle = call
            .arguments
            .get("handle")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "handle is required"))?;
        let key = call
            .arguments
            .get("key")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "key is required"))?;
        let modifiers = parse_modifiers(call.arguments.get("modifiers"))?;
        let value = self.resolve_element(&item, handle)?;
        self.actionability(&value, false)?;
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let focus = FOCUS_SCRIPT.replace("__HANDLE__", &json_string(handle));
        if let Some(frame) = value.get("frame_id").and_then(Value::as_str) {
            let context = self.frame_context(&item, frame)?;
            self.evaluate_in_context(&item, context, &focus)
        } else {
            self.evaluate(&item, &focus)
        }
        .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let (key, code, vk, text) = fixed_key(key, modifiers);
        let mut params = json!({
            "type": "keyDown", "modifiers": modifiers, "key": key, "code": code,
            "windowsVirtualKeyCode": vk, "nativeVirtualKeyCode": 0
        });
        if let Some(text) = text {
            params["text"] = json!(text);
            params["unmodifiedText"] = json!(text);
        }
        self.cdp
            .call("Input.dispatchKeyEvent", params, Some(&session))
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        self.cdp
            .call(
                "Input.dispatchKeyEvent",
                json!({"type": "keyUp", "modifiers": modifiers, "key": key, "code": code, "windowsVirtualKeyCode": vk, "nativeVirtualKeyCode": 0}),
                Some(&session),
            )
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        Ok(self.tool(
            "press_key",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "handle": handle,
                "key": key,
                "modifiers": modifiers,
                "delivered": true,
            }),
        ))
    }

    fn select_option(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        let handle = call.arguments.get("handle").and_then(Value::as_str);
        let selector = call.arguments.get("selector").and_then(Value::as_str);
        if handle.is_some() == selector.is_some() {
            return Err(ProviderError::new(
                "unknown_value",
                "Supply exactly one of handle or selector.",
            ));
        }
        let label = call.arguments.get("label").and_then(Value::as_str);
        let value = call.arguments.get("value").and_then(Value::as_str);
        if label.is_some() == value.is_some() {
            return Err(ProviderError::new(
                "unknown_value",
                "Supply exactly one of label or value.",
            ));
        }
        if call.arguments.contains_key("frame_id") {
            return Err(ProviderError::new(
                "unavailable",
                "frame-scoped select_option is not implemented in the headless backend",
            ));
        }
        let locate = match handle {
            Some(handle) => format!(
                "var reg=window.__crabHeadless,el=reg&&reg.doc===document?reg.byHandle.get({}):null;",
                json_string(handle)
            ),
            None => format!(
                "var el;try{{el=document.querySelector({});}}catch(e){{return {{status:'invalid_selector'}};}}",
                json_string(selector.unwrap_or(""))
            ),
        };
        let (wanted, by_label) = match label {
            Some(label) => (json_string(label), "true"),
            None => (json_string(value.unwrap_or("")), "false"),
        };
        let script = SELECT_SCRIPT
            .replace("__LOCATE__", &locate)
            .replace("__WANTED__", &wanted)
            .replace("__BY_LABEL__", by_label);
        let selected = if let Some(frame) = handle.and_then(Self::frame_from_handle) {
            let context = self.frame_context(&item, &frame)?;
            self.evaluate_in_context(&item, context, &script)
        } else {
            self.evaluate(&item, &script)
        }
        .map_err(|error| ProviderError::new("state_unavailable", error))?;
        match selected.get("status").and_then(Value::as_str) {
            Some("selected") => {}
            Some("no_such_element") | Some("no_such_option") => {
                return Err(ProviderError::new(
                    "no_such_handle",
                    "The select or option does not exist.",
                ));
            }
            Some("ambiguous_option") | Some("ambiguous_element") | Some("refused") => {
                return Err(ProviderError::new(
                    "not_actionable",
                    selected
                        .get("reason")
                        .and_then(Value::as_str)
                        .unwrap_or("The select cannot be changed."),
                ));
            }
            Some("invalid_selector") => {
                return Err(ProviderError::new(
                    "invalid_selector",
                    "The CSS selector is invalid.",
                ));
            }
            _ => {
                return Err(ProviderError::new(
                    "state_unavailable",
                    "The page did not confirm the selection.",
                ));
            }
        }
        Ok(self.tool(
            "select_option",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "selection": selected,
                "delivered": true,
            }),
        ))
    }

    fn scroll(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        let delta_x = bounded_delta(&call.arguments, "delta_x")?;
        let delta_y = bounded_delta(&call.arguments, "delta_y")?;
        let point = self
            .evaluate(&item, POINT_SCRIPT)
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let x = point.get("x").and_then(Value::as_f64).unwrap_or(640.0);
        let y = point.get("y").and_then(Value::as_f64).unwrap_or(400.0);
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        self.cdp
            .call(
                "Input.dispatchMouseEvent",
                json!({"type": "mouseWheel", "x": x, "y": y, "deltaX": delta_x, "deltaY": delta_y, "button": "none", "buttons": 0}),
                Some(&session),
            )
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        std::thread::sleep(Duration::from_millis(120));
        let scroll = self
            .evaluate(&item, SCROLL_SCRIPT)
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        Ok(self.tool(
            "scroll",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "delta": {"x": delta_x, "y": delta_y},
                "scroll": scroll,
                "delivered": true,
            }),
        ))
    }

    fn scroll_into_view(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let handle = call
            .arguments
            .get("handle")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "handle is required"))?;
        let value = self.resolve_element(&item, handle)?;
        Ok(self.tool(
            "scroll_into_view",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "handle": handle,
                "role": value.get("role").cloned().unwrap_or(Value::Null),
                "box": value.get("box").cloned().unwrap_or(Value::Null),
                "in_viewport": value.get("in_viewport").cloned().unwrap_or(Value::Bool(false)),
                "scroll": value.get("scroll").cloned().unwrap_or(Value::Null),
                "delivered": true,
            }),
        ))
    }

    fn download_path(&self, filename: &str) -> String {
        let safe: String = filename
            .chars()
            .filter(|ch| ch.is_ascii_alphanumeric() || matches!(ch, '.' | '-' | '_' | ' '))
            .collect();
        let safe = safe.trim();
        let name = if safe.is_empty() { "download" } else { safe };
        self.download_dir.join(name).to_string_lossy().to_string()
    }

    fn record_download(&mut self, guid: &str, entry: Value) {
        self.downloads.insert(guid.to_owned(), entry);
        while self.downloads.len() > 50 {
            if let Some(oldest) = self.downloads.keys().next().cloned() {
                self.downloads.remove(&oldest);
            }
        }
    }

    fn collect_events(&mut self) {
        let _ = self.cdp.poll_events();
        for event in self.cdp.take_events() {
            let Some(method) = event.get("method").and_then(Value::as_str) else {
                continue;
            };
            if method == "Browser.downloadWillBegin" {
                let guid = event
                    .pointer("/params/guid")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned();
                let filename = event
                    .pointer("/params/suggestedFilename")
                    .and_then(Value::as_str)
                    .unwrap_or("download")
                    .to_owned();
                let url = event
                    .pointer("/params/url")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned();
                let path = self.download_path(&filename);
                self.record_download(
                    &guid,
                    json!({
                        "guid": guid,
                        "filename": filename,
                        "url": url,
                        "state": "inProgress",
                        "received_bytes": 0,
                        "total_bytes": 0,
                        "path": path,
                    }),
                );
                continue;
            }
            if method == "Browser.downloadProgress" {
                let guid = event
                    .pointer("/params/guid")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned();
                let state = event
                    .pointer("/params/state")
                    .and_then(Value::as_str)
                    .unwrap_or("inProgress");
                let received = event
                    .pointer("/params/receivedBytes")
                    .and_then(Value::as_u64)
                    .unwrap_or(0);
                let total = event
                    .pointer("/params/totalBytes")
                    .and_then(Value::as_u64)
                    .unwrap_or(0);
                let file_path = event
                    .pointer("/params/filePath")
                    .and_then(Value::as_str)
                    .map(str::to_owned);
                if let Some(entry) = self.downloads.get_mut(&guid) {
                    entry["state"] = json!(state);
                    entry["received_bytes"] = json!(received);
                    entry["total_bytes"] = json!(total);
                    if let Some(file_path) = file_path {
                        entry["path"] = json!(file_path);
                    }
                }
                continue;
            }
            let Some(session) = event.get("sessionId").and_then(Value::as_str) else {
                continue;
            };
            let Some(item) = self
                .tabs
                .iter()
                .find(|(_, tab)| tab.session == session)
                .map(|(id, _)| id.clone())
            else {
                continue;
            };
            let entry = match method {
                "Runtime.consoleAPICalled" => {
                    let level = event
                        .pointer("/params/type")
                        .and_then(Value::as_str)
                        .unwrap_or("log");
                    let text = event
                        .pointer("/params/args")
                        .and_then(Value::as_array)
                        .map(|args| {
                            args.iter()
                                .map(|arg| {
                                    arg.get("value")
                                        .map(|value| {
                                            value
                                                .as_str()
                                                .map(str::to_owned)
                                                .unwrap_or_else(|| value.to_string())
                                        })
                                        .or_else(|| {
                                            arg.get("description")
                                                .and_then(Value::as_str)
                                                .map(str::to_owned)
                                        })
                                        .unwrap_or_default()
                                })
                                .collect::<Vec<_>>()
                                .join(" ")
                        })
                        .unwrap_or_default();
                    json!({"source": "console", "level": level, "text": text})
                }
                "Crab.dialogDismissed" => {
                    let kind = event
                        .pointer("/params/type")
                        .and_then(Value::as_str)
                        .unwrap_or("dialog");
                    let message = event
                        .pointer("/params/message")
                        .and_then(Value::as_str)
                        .unwrap_or("");
                    json!({
                        "source": "dialog",
                        "level": "warning",
                        "text": format!("Dismissed {kind} dialog: {message}"),
                    })
                }
                "Log.entryAdded" => {
                    let entry = event
                        .pointer("/params/entry")
                        .cloned()
                        .unwrap_or(Value::Null);
                    json!({
                        "source": "log",
                        "level": entry.get("level").cloned().unwrap_or(Value::Null),
                        "text": entry.get("text").cloned().unwrap_or(Value::Null),
                        "url": entry.get("url").cloned().unwrap_or(Value::Null),
                        "line": entry.get("lineNumber").cloned().unwrap_or(Value::Null),
                    })
                }
                _ => continue,
            };
            let ring = self.console.entry(item).or_default();
            ring.push(entry);
            if ring.len() > 200 {
                ring.remove(0);
            }
        }
    }

    fn console_entries(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        self.collect_events();
        let limit = call
            .arguments
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(200)
            .clamp(1, 200) as usize;
        let entries = self.console.get(item.as_str()).cloned().unwrap_or_default();
        let truncated = entries.len() > limit;
        let start = entries.len().saturating_sub(limit);
        Ok(self.tool(
            "get_console",
            json!({
                "tab_id": item.as_str(),
                "entries": &entries[start..],
                "truncated": truncated,
            }),
        ))
    }

    fn dom_outline(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let max = call
            .arguments
            .get("max_nodes")
            .and_then(Value::as_u64)
            .unwrap_or(400)
            .clamp(1, 2_000);
        let frame_id = call
            .arguments
            .get("frame_id")
            .and_then(Value::as_str)
            .map(str::to_owned);
        let script = OUTLINE_SCRIPT.replace("__MAX__", &max.to_string());
        let value = if let Some(frame_id) = &frame_id {
            let context = self.frame_context(&item, frame_id)?;
            self.evaluate_in_context(&item, context, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?
        } else {
            self.evaluate(&item, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?
        };
        let mut data = value;
        data["tab_id"] = json!(item.as_str());
        if let Some(frame_id) = frame_id {
            data["frame_id"] = json!(frame_id);
        }
        Ok(self.tool("get_dom_outline", data))
    }

    fn wait_for_selector(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let selector = call
            .arguments
            .get("selector")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "selector is required"))?;
        let timeout = call
            .arguments
            .get("timeout_ms")
            .and_then(Value::as_u64)
            .unwrap_or(10_000)
            .clamp(1, 120_000);
        let deadline = Instant::now() + Duration::from_millis(timeout);
        loop {
            self.collect_events();
            let script = format!(
                "(() => {{ try {{ return !!document.querySelector({}); }} catch(e) {{ return 'invalid'; }} }})()",
                json_string(selector)
            );
            let value = self
                .evaluate(&item, &script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
            if value.as_bool() == Some(true) {
                return Ok(self.tool(
                    "wait_for_selector",
                    json!({"tab_id": item.as_str(), "selector": selector, "found": true, "timed_out": false}),
                ));
            }
            if value.as_str() == Some("invalid") {
                return Err(ProviderError::new(
                    "invalid_selector",
                    "The CSS selector is invalid.",
                ));
            }
            if Instant::now() >= deadline {
                return Ok(self.tool(
                    "wait_for_selector",
                    json!({"tab_id": item.as_str(), "selector": selector, "found": false, "timed_out": true}),
                ));
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    fn wait_for_content_quiet(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let quiet_ms = call
            .arguments
            .get("quiet_ms")
            .and_then(Value::as_u64)
            .unwrap_or(500)
            .clamp(1, 10_000);
        let timeout = call
            .arguments
            .get("timeout_ms")
            .and_then(Value::as_u64)
            .unwrap_or(10_000)
            .clamp(1, 120_000);
        let deadline = Instant::now() + Duration::from_millis(timeout);
        let mut last = u64::MAX;
        let mut stable_since = Instant::now();
        loop {
            self.collect_events();
            let script = "(() => ((document.body && document.body.innerText) || '').length)()";
            let value = self
                .evaluate(&item, script)
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
            let length = value.as_u64().unwrap_or(0);
            if length != last {
                last = length;
                stable_since = Instant::now();
            }
            if stable_since.elapsed() >= Duration::from_millis(quiet_ms) {
                return Ok(self.tool(
                    "wait_for_content_quiet",
                    json!({"tab_id": item.as_str(), "text_length": length, "settled": true, "timed_out": false}),
                ));
            }
            if Instant::now() >= deadline {
                return Ok(self.tool(
                    "wait_for_content_quiet",
                    json!({"tab_id": item.as_str(), "text_length": length, "settled": false, "timed_out": true}),
                ));
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    fn click_at(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        let x = call
            .arguments
            .get("x")
            .and_then(Value::as_f64)
            .filter(|value| value.is_finite() && *value >= 0.0)
            .ok_or_else(|| ProviderError::new("out_of_range", "x must be a non-negative number"))?;
        let y = call
            .arguments
            .get("y")
            .and_then(Value::as_f64)
            .filter(|value| value.is_finite() && *value >= 0.0)
            .ok_or_else(|| ProviderError::new("out_of_range", "y must be a non-negative number"))?;
        let viewport = self
            .evaluate(&item, "(() => ({width:innerWidth,height:innerHeight}))()")
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        if x >= viewport.get("width").and_then(Value::as_f64).unwrap_or(0.0)
            || y >= viewport
                .get("height")
                .and_then(Value::as_f64)
                .unwrap_or(0.0)
        {
            return Err(ProviderError::new(
                "outside_viewport",
                "The point is outside the viewport.",
            ));
        }
        let count = call
            .arguments
            .get("click_count")
            .and_then(Value::as_u64)
            .unwrap_or(1)
            .clamp(1, 2);
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        for (kind, buttons) in [("mouseMoved", 0), ("mousePressed", 1), ("mouseReleased", 0)] {
            self.cdp
                .call(
                    "Input.dispatchMouseEvent",
                    json!({"type": kind, "x": x, "y": y, "button": "left", "buttons": buttons, "clickCount": count}),
                    Some(&session),
                )
                .map_err(|error| ProviderError::new("state_unavailable", error))?;
        }
        Ok(self.tool(
            "click_at",
            json!({
                "tab_id": item.as_str(),
                "url": self.tabs.get(item.as_str()).map(|tab| tab.url.clone()),
                "document_version": self.document_version,
                "point": {"x": x, "y": y},
                "click_count": count,
                "delivered": true,
            }),
        ))
    }

    fn list_frames(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let max = call
            .arguments
            .get("max_frames")
            .and_then(Value::as_u64)
            .unwrap_or(32)
            .clamp(1, 128) as usize;
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let tree = self
            .cdp
            .call("Page.getFrameTree", json!({}), Some(&session))
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let mut frames = Vec::new();
        let mut truncated = false;
        let Some(root) = tree.pointer("/frameTree") else {
            return Err(ProviderError::new("state_unavailable", "No frame tree."));
        };
        let top_origin = root
            .pointer("/frame/securityOrigin")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned();
        fn walk(
            node: &Value,
            parent: Option<&str>,
            top_origin: &str,
            frames: &mut Vec<Value>,
            max: usize,
            truncated: &mut bool,
        ) {
            if frames.len() >= max {
                *truncated = true;
                return;
            }
            let Some(frame) = node.get("frame") else {
                return;
            };
            let id = frame.get("id").and_then(Value::as_str).unwrap_or_default();
            let origin = frame
                .get("securityOrigin")
                .and_then(Value::as_str)
                .unwrap_or_default();
            frames.push(json!({
                "frame_id": id,
                "parent_frame_id": parent,
                "name": frame.get("name").and_then(Value::as_str),
                "url": frame.get("url").and_then(Value::as_str),
                "is_main": parent.is_none(),
                "relation": if origin == top_origin { "same-origin" } else { "cross-origin" },
            }));
            if let Some(children) = node.get("childFrames").and_then(Value::as_array) {
                for child in children {
                    if frames.len() >= max {
                        *truncated = true;
                        break;
                    }
                    walk(child, Some(id), top_origin, frames, max, truncated);
                }
            }
        }
        walk(root, None, &top_origin, &mut frames, max, &mut truncated);
        Ok(self.tool(
            "list_frames",
            json!({"tab_id": item.as_str(), "frames": frames, "truncated": truncated}),
        ))
    }

    fn frame_owner_origin(
        &mut self,
        item: &SidebarItemID,
        frame_id: &str,
    ) -> Result<(f64, f64), ProviderError> {
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let owner = self
            .cdp
            .call(
                "DOM.getFrameOwner",
                json!({"frameId": frame_id}),
                Some(&session),
            )
            .map_err(|_| {
                ProviderError::new("no_such_frame", "The frame is detached or unknown.")
            })?;
        let backend = owner
            .get("backendNodeId")
            .and_then(Value::as_u64)
            .ok_or_else(|| ProviderError::new("no_such_frame", "The frame has no owner node."))?;
        let _ = self.cdp.call(
            "DOM.scrollIntoViewIfNeeded",
            json!({"backendNodeId": backend}),
            Some(&session),
        );
        let model = self
            .cdp
            .call(
                "DOM.getBoxModel",
                json!({"backendNodeId": backend}),
                Some(&session),
            )
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let content = model
            .pointer("/model/content")
            .and_then(Value::as_array)
            .ok_or_else(|| {
                ProviderError::new("state_unavailable", "The frame owner has no box.")
            })?;
        let x = content.first().and_then(Value::as_f64).unwrap_or(0.0);
        let y = content.get(1).and_then(Value::as_f64).unwrap_or(0.0);
        Ok((x, y))
    }

    fn frame_context(
        &mut self,
        item: &SidebarItemID,
        frame_id: &str,
    ) -> Result<u64, ProviderError> {
        if let Some(context) = self.frame_contexts.get(frame_id) {
            return Ok(*context);
        }
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let world = self
            .cdp
            .call(
                "Page.createIsolatedWorld",
                json!({"frameId": frame_id, "worldName": "crab_headless"}),
                Some(&session),
            )
            .map_err(|_| {
                ProviderError::new("no_such_frame", "The frame is detached or unknown.")
            })?;
        let context = world
            .get("executionContextId")
            .and_then(Value::as_u64)
            .ok_or_else(|| {
                ProviderError::new("no_such_frame", "The frame has no execution context.")
            })?;
        self.frame_contexts.insert(frame_id.to_owned(), context);
        Ok(context)
    }

    fn evaluate_in_context(
        &mut self,
        item: &SidebarItemID,
        context: u64,
        expression: &str,
    ) -> Result<Value, String> {
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| "tab is gone".to_string())?;
        let result = self.cdp.call(
            "Runtime.evaluate",
            json!({"expression": expression, "returnByValue": true, "awaitPromise": true, "contextId": context}),
            Some(&session),
        )?;
        Ok(result
            .get("result")
            .and_then(|value| value.get("value"))
            .cloned()
            .unwrap_or(Value::Null))
    }

    fn upload_file(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        if let Some(error) = self.sensitive_error(&item) {
            return Err(error);
        }
        if call.arguments.contains_key("frame_id") {
            return Err(ProviderError::new(
                "unavailable",
                "frame-scoped upload is not implemented in the headless backend",
            ));
        }
        let selector = call
            .arguments
            .get("selector")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "selector is required"))?;
        let name = call
            .arguments
            .get("name")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "name is required"))?;
        let path = self.upload_path(name)?;
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let locate = format!(
            "(() => {{ try {{ const el=document.querySelector({}); if(!el||String(el.tagName).toLowerCase()!=='input'||el.type!=='file') return null; return el; }} catch(e) {{ return null; }} }})()",
            json_string(selector)
        );
        let object = self
            .evaluate_object(&item, &locate)
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let object_id = object
            .get("objectId")
            .and_then(Value::as_str)
            .ok_or_else(|| {
                ProviderError::new(
                    "no_such_handle",
                    "The selector does not match one file input.",
                )
            })?;
        self.cdp
            .call(
                "DOM.setFileInputFiles",
                json!({"files": [path], "objectId": object_id}),
                Some(&session),
            )
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let readback = format!(
            "(() => {{ try {{ const el=document.querySelector({}); if(!el) return {{found:false}}; el.dispatchEvent(new Event('input',{{bubbles:true}})); el.dispatchEvent(new Event('change',{{bubbles:true}})); return {{found:true,count:el.files?el.files.length:0,names:Array.from(el.files||[]).map(f=>f.name)}}; }} catch(e) {{ return {{found:false}}; }} }})()",
            json_string(selector)
        );
        let readback = self
            .evaluate(&item, &readback)
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let count = readback.get("count").and_then(Value::as_u64).unwrap_or(0);
        if count == 0 {
            return Err(ProviderError::new(
                "state_unavailable",
                "The file input did not accept the file.",
            ));
        }
        Ok(self.tool(
            "upload_file",
            json!({
                "tab_id": item.as_str(),
                "selector": selector,
                "name": name,
                "files": readback.get("names").cloned().unwrap_or(Value::Null),
                "delivered": true,
                "verified": true,
            }),
        ))
    }

    fn upload_path(&self, name: &str) -> Result<String, ProviderError> {
        if name.is_empty()
            || name.len() > 255
            || name.contains('/')
            || name.contains('\\')
            || name == ".."
            || name == "."
        {
            return Err(ProviderError::new(
                "out_of_range",
                "name must be a plain file name",
            ));
        }
        let inbox = self.support.join("agent-uploads");
        std::fs::create_dir_all(&inbox)
            .map_err(|error| ProviderError::new("state_unavailable", error.to_string()))?;
        let path = inbox.join(name);
        let metadata = std::fs::symlink_metadata(&path).map_err(|_| {
            ProviderError::new("no_such_file", "The upload file is not in the inbox.")
        })?;
        if metadata.file_type().is_symlink() || !metadata.is_file() {
            return Err(ProviderError::new(
                "no_such_file",
                "The upload entry is not a regular file.",
            ));
        }
        if metadata.len() > 1024 * 1024 {
            return Err(ProviderError::new(
                "out_of_range",
                "Upload files are limited to 1 MiB.",
            ));
        }
        Ok(path.to_string_lossy().to_string())
    }

    fn evaluate_object(&mut self, item: &SidebarItemID, expression: &str) -> Result<Value, String> {
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| "tab is gone".to_string())?;
        let result = self.cdp.call(
            "Runtime.evaluate",
            json!({"expression": expression, "returnByValue": false, "awaitPromise": true}),
            Some(&session),
        )?;
        Ok(result.get("result").cloned().unwrap_or(Value::Null))
    }

    fn list_downloads(&mut self, call: &ProviderCall) -> ProviderResult {
        self.collect_events();
        let limit = call
            .arguments
            .get("limit")
            .and_then(Value::as_u64)
            .unwrap_or(50)
            .clamp(1, 200) as usize;
        let total = self.downloads.len();
        let entries = self
            .downloads
            .values()
            .rev()
            .take(limit)
            .cloned()
            .collect::<Vec<_>>();
        Ok(self.tool(
            "list_downloads",
            json!({"downloads": entries, "truncated": total > limit}),
        ))
    }

    fn close_tab(&mut self, call: &ProviderCall) -> ProviderResult {
        let item = self.tab_item(call)?;
        let target = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.target.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        self.cdp
            .call("Target.closeTarget", json!({"targetId": target}), None)
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        self.tabs.remove(item.as_str());
        self.console.remove(item.as_str());
        let _ = self
            .document
            .close_tab(&self.window, &self.space, &item, false, 0.0);
        if self.active.as_ref() == Some(&item) {
            self.active = self
                .tabs
                .keys()
                .next()
                .map(|id| SidebarItemID::new(id.clone()));
            if let Some(active) = &self.active {
                let _ = self.document.select_item(&self.window, &self.space, active);
            }
        }
        Ok(self.tool(
            "close_tab",
            json!({"tab_id": item.as_str(), "closed": true}),
        ))
    }

    fn screenshot(&mut self, call: &ProviderCall) -> ProviderResult {
        let raw = call
            .arguments
            .get("tab_id")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("missing", "tab_id is required"))?;
        let item = self.resolve(raw)?;
        let full_page = call
            .arguments
            .get("full_page")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let max_pixel_size = call
            .arguments
            .get("max_pixel_size")
            .and_then(Value::as_u64)
            .unwrap_or(1200)
            .clamp(1, 4000) as u32;
        let css_width = self
            .evaluate(&item, "window.innerWidth")
            .ok()
            .and_then(|value| value.as_f64())
            .unwrap_or(VIEWPORT_WIDTH);
        let css_height = self
            .evaluate(&item, "window.innerHeight")
            .ok()
            .and_then(|value| value.as_f64())
            .unwrap_or(VIEWPORT_HEIGHT);
        let session = self
            .tabs
            .get(item.as_str())
            .map(|tab| tab.session.clone())
            .ok_or_else(|| ProviderError::new("no_such_tab", "The tab is gone."))?;
        let result = self
            .cdp
            .call(
                "Page.captureScreenshot",
                json!({"format": "png", "fromSurface": false, "captureBeyondViewport": full_page}),
                Some(&session),
            )
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        let data = result
            .get("data")
            .and_then(Value::as_str)
            .ok_or_else(|| ProviderError::new("state_unavailable", "No screenshot data."))?;
        let bytes =
            base64_decode(data).map_err(|error| ProviderError::new("state_unavailable", error))?;
        let (png, width, height) = normalize_png(&bytes, max_pixel_size)
            .map_err(|error| ProviderError::new("state_unavailable", error))?;
        if png.len() > MAX_SCREENSHOT_BYTES {
            return Err(ProviderError::new(
                "out_of_range",
                "The PNG exceeds 8 MiB; request a smaller max_pixel_size.",
            ));
        }
        Ok(self.tool(
            "screenshot",
            json!({
                "tab_id": item.as_str(),
                "format": "png",
                "encoding": "base64",
                "width": width,
                "height": height,
                "css_width": css_width,
                "css_height": css_height,
                "is_truncated": false,
                "bytes": png.len(),
                "data": base64_encode(&png),
            }),
        ))
    }
}

fn json_string(value: &str) -> String {
    serde_json::to_string(value).expect("string serializes")
}

fn bounded_delta(
    arguments: &serde_json::Map<String, Value>,
    field: &str,
) -> Result<f64, ProviderError> {
    match arguments.get(field) {
        None => Ok(0.0),
        Some(value) => value
            .as_f64()
            .filter(|value| value.is_finite())
            .map(|value| value.clamp(-5_000.0, 5_000.0))
            .ok_or_else(|| {
                ProviderError::new("out_of_range", format!("{field} must be a finite number"))
            }),
    }
}

fn parse_modifiers(raw: Option<&Value>) -> Result<u32, ProviderError> {
    let Some(raw) = raw else {
        return Ok(0);
    };
    let Some(raw) = raw.as_str() else {
        return Err(ProviderError::new(
            "unknown_value",
            "modifiers must be a string",
        ));
    };
    let mut modifiers = 0;
    for token in raw
        .split(',')
        .map(|token| token.trim().to_ascii_lowercase())
    {
        if token.is_empty() {
            continue;
        }
        modifiers |= match token.as_str() {
            "option" | "alt" => 1,
            "control" | "ctrl" => 2,
            "cmd" | "command" => 4,
            "shift" => 8,
            _ => {
                return Err(ProviderError::new(
                    "unknown_value",
                    format!("unknown modifier {token}"),
                ))
            }
        };
    }
    Ok(modifiers)
}

fn fixed_key(raw: &str, modifiers: u32) -> (String, String, i32, Option<String>) {
    let named = match raw {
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
        " " | "Space" => Some((" ", "Space", 32)),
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
    let mut key = raw.to_owned();
    if modifiers & 8 != 0 && key.chars().count() == 1 {
        key = key.to_uppercase();
    }
    let upper = key.chars().next().unwrap_or(' ').to_ascii_uppercase();
    let code = if upper.is_ascii_uppercase() {
        format!("Key{upper}")
    } else if upper.is_ascii_digit() {
        format!("Digit{upper}")
    } else {
        String::new()
    };
    let text = if modifiers & 6 != 0 {
        None
    } else {
        Some(key.clone())
    };
    (key, code, upper as i32, text)
}

const OUTLINE_SCRIPT: &str = r#"(() => {
  const max = __MAX__;
  const nodes = [];
  let truncated = false;
  const skip = new Set(['script','style','noscript','template','svg','path','head']);
  function walk(root, depth) {
    if (!root || !root.children) return;
    for (const el of root.children) {
      if (nodes.length >= max) { truncated = true; return; }
      const tag = String(el.tagName || '').toLowerCase();
      if (skip.has(tag)) continue;
      const rect = el.getBoundingClientRect();
      const text = String(el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 160);
      const role = (el.getAttribute && el.getAttribute('role')) || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : (tag === 'input' || tag === 'textarea') ? 'textbox' : tag === 'select' ? 'combobox' : 'generic');
      const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
      nodes.push({
        id: el.id || null, tag, role: String(role), text, depth,
        box: {x: rect.left, y: rect.top, width: rect.width, height: rect.height},
        in_viewport: x >= 0 && y >= 0 && x < innerWidth && y < innerHeight,
        is_clipped: rect.left < 0 || rect.top < 0 || rect.right > innerWidth || rect.bottom > innerHeight,
      });
      walk(el, depth + 1);
      if (truncated) return;
    }
  }
  walk(document.body || document.documentElement, 0);
  const headings = Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6')).slice(0, 50).map(h => ({
    level: Number(String(h.tagName).slice(1)), text: String(h.innerText || '').replace(/\s+/g, ' ').trim().slice(0, 160)
  }));
  const links = Array.from(document.querySelectorAll('a[href]')).slice(0, 50).map(a => ({
    text: String(a.innerText || '').replace(/\s+/g, ' ').trim().slice(0, 160), href: String(a.href).slice(0, 2048)
  }));
  return {
    title: document.title || '', lang: document.documentElement.lang || null, url: location.href,
    headings, links, outline: nodes, node_count: nodes.length, is_truncated: truncated,
    viewport: {x: 0, y: 0, width: innerWidth, height: innerHeight},
  };
})()"#;

const HANDLES_SCRIPT: &str = r#"(async () => {
  const reg = window.__crabHeadless || (window.__crabHeadless = {doc: document, seq: 0, byHandle: new Map()});
  if (reg.doc !== document) { reg.doc = document; reg.seq = 0; reg.byHandle = new Map(); }
  const selector = __SELECTOR__;
  const max = __MAX__;
  let nodes;
  try {
    nodes = selector
      ? Array.from(document.querySelectorAll(selector))
      : Array.from(document.querySelectorAll('a[href],button,input,textarea,select,[role="button"],[role="link"],[contenteditable="true"]'));
  } catch (e) {
    return {invalid_selector: true, elements: [], truncated: false, mutation_gen: 0, viewport: {x:0,y:0,width:innerWidth,height:innerHeight}};
  }
  const out = [];
  for (const el of nodes) {
    if (out.length >= max) break;
    const style = getComputedStyle(el);
    const rect = el.getBoundingClientRect();
    const visible = style.display !== 'none' && style.visibility !== 'hidden' && parseFloat(style.opacity || '1') > 0 && rect.width > 0 && rect.height > 0;
    if (!visible) continue;
    let handle = el.__crabHandle;
    if (!handle) { handle = __PREFIX__ + (++reg.seq); el.__crabHandle = handle; reg.byHandle.set(handle, el); }
    else if (!reg.byHandle.has(handle)) { reg.byHandle.set(handle, el); }
    const tag = String(el.tagName || '').toLowerCase();
    const type = String(el.type || '').toLowerCase();
    const role = (el.getAttribute && el.getAttribute('role')) || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : (tag === 'input' || tag === 'textarea') ? 'textbox' : 'generic');
    const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
    const hit = document.elementFromPoint(x, y);
    const value = (tag === 'input' || tag === 'textarea' || tag === 'select') && type !== 'password' ? el.value : (el.innerText || el.textContent || '');
    out.push({
      handle,
      role: String(role),
      text: String(value || '').replace(/\s+/g, ' ').trim().slice(0, 200),
      tag,
      id: el.id || null,
      name: el.getAttribute && el.getAttribute('name') || null,
      href: tag === 'a' && el.href ? String(el.href).slice(0, 2048) : null,
      box: {x: rect.left, y: rect.top, width: rect.width, height: rect.height},
      visible: true,
      enabled: !el.disabled && !(el.matches && el.matches(':disabled')),
      editable: !el.disabled && !el.readOnly && ((tag === 'textarea') || (tag === 'input' && ['', 'text','search','email','password','tel','url','number'].includes(type)) || el.isContentEditable),
      receives_events: !!hit && (hit === el || el.contains(hit)),
      in_viewport: x >= 0 && y >= 0 && x < innerWidth && y < innerHeight,
      native_control: (tag === 'select' || ['file','date','time','color'].includes(type)) ? type : null,
      mutation_gen: 0,
    });
  }
  return {elements: out, truncated: nodes.length > out.length, mutation_gen: 0, viewport: {x:0,y:0,width:innerWidth,height:innerHeight}};
})()"#;

const RESOLVE_SCRIPT: &str = r#"(async () => {
  const reg = window.__crabHeadless;
  const el = reg && reg.doc === document ? reg.byHandle.get(__HANDLE__) : null;
  if (!el || !el.isConnected) return {found: false};
  el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'});
  await new Promise(resolve => setTimeout(resolve, 60));
  const rect = el.getBoundingClientRect();
  const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
  const tag = String(el.tagName || '').toLowerCase();
  const type = String(el.type || '').toLowerCase();
  const style = getComputedStyle(el);
  const hit = document.elementFromPoint(x, y);
  const role = (el.getAttribute && el.getAttribute('role')) || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : (tag === 'input' || tag === 'textarea') ? 'textbox' : 'generic');
  return {
    found: true,
    box: {x: rect.left, y: rect.top, width: rect.width, height: rect.height},
    point: {x, y},
    role: String(role),
    tag,
    type,
    id: el.id || null,
    name: el.getAttribute && el.getAttribute('name') || null,
    href: tag === 'a' && el.href ? String(el.href).slice(0, 2048) : null,
    visible: style.display !== 'none' && style.visibility !== 'hidden' && parseFloat(style.opacity || '1') > 0 && rect.width > 0 && rect.height > 0,
    enabled: !el.disabled && !(el.matches && el.matches(':disabled')),
    editable: !el.disabled && !el.readOnly && ((tag === 'textarea') || (tag === 'input' && ['', 'text','search','email','password','tel','url','number'].includes(type)) || el.isContentEditable),
    native_control: (tag === 'select' || ['file','date','time','color'].includes(type)) ? type : null,
    receives_events: !!hit && (hit === el || el.contains(hit)),
    in_viewport: x >= 0 && y >= 0 && x < innerWidth && y < innerHeight,
    scroll: {x: window.scrollX || 0, y: window.scrollY || 0, scroll_width: document.documentElement.scrollWidth || 0, scroll_height: document.documentElement.scrollHeight || 0, viewport_width: innerWidth, viewport_height: innerHeight},
  };
})()"#;

const FOCUS_SCRIPT: &str = r#"(() => { const reg=window.__crabHeadless, el=reg&&reg.doc===document?reg.byHandle.get(__HANDLE__):null; if(el){el.focus();return true;} return false; })()"#;
const FOCUS_SELECT_SCRIPT: &str = r#"(() => { const reg=window.__crabHeadless, el=reg&&reg.doc===document?reg.byHandle.get(__HANDLE__):null; if(!el) return {found:false}; el.focus(); try { if(el.select) el.select(); else if(document.execCommand) document.execCommand('selectAll'); } catch(e) {} return {found:true}; })()"#;
const POINT_SCRIPT: &str = r#"(() => { const active=document.activeElement; if(active && active!==document.body){ const r=active.getBoundingClientRect(); if(r.width>0 && r.height>0) return {x:r.left+r.width/2,y:r.top+r.height/2}; } return {x:innerWidth/2,y:innerHeight/2}; })()"#;
const SCROLL_SCRIPT: &str = r#"(() => ({x:window.scrollX||0,y:window.scrollY||0,scroll_width:document.documentElement.scrollWidth||0,scroll_height:document.documentElement.scrollHeight||0,viewport_width:innerWidth,viewport_height:innerHeight}))()"#;
const SELECT_SCRIPT: &str = r#"(async () => {
  __LOCATE__
  if (!el) return {status: 'no_such_element'};
  if (String(el.tagName || '').toLowerCase() !== 'select') return {status: 'refused', reason: 'not a native select'};
  if (el.disabled || (el.matches && el.matches(':disabled'))) return {status: 'refused', reason: 'select is disabled'};
  const normalize = s => String(s).replace(/\s+/g, ' ').trim();
  const wanted = __WANTED__, byLabel = __BY_LABEL__;
  const matches = [];
  for (let i = 0; i < el.options.length; i++) {
    const option = el.options[i];
    if ((byLabel ? normalize(option.label) : String(option.value)) === (byLabel ? normalize(wanted) : wanted)) matches.push({option, index: i});
  }
  if (matches.length !== 1) return {status: matches.length ? 'ambiguous_option' : 'no_such_option', count: matches.length};
  const option = matches[0].option;
  if (option.disabled || (option.parentElement && String(option.parentElement.tagName).toLowerCase() === 'optgroup' && option.parentElement.disabled)) return {status: 'refused', reason: 'option or option group is disabled'};
  for (let i = 0; i < el.options.length; i++) el.options[i].selected = i === matches[0].index;
  el.dispatchEvent(new Event('input', {bubbles: true}));
  el.dispatchEvent(new Event('change', {bubbles: true}));
  const selected = Array.prototype.filter.call(el.options, o => o.selected);
  return {status: 'selected', value: String(option.value), label: normalize(option.label), index: matches[0].index, events: ['input','change'], verified: selected.length === 1 && selected[0] === option, is_truncated: false};
})()"#;

fn normalize_png(png: &[u8], max_pixel_size: u32) -> Result<(Vec<u8>, u32, u32), String> {
    let image = image::load_from_memory_with_format(png, image::ImageFormat::Png)
        .map_err(|error| error.to_string())?;
    let longest = image.width().max(image.height());
    if longest <= max_pixel_size {
        return Ok((png.to_vec(), image.width(), image.height()));
    }
    let scale = f64::from(max_pixel_size) / f64::from(longest);
    let width = ((f64::from(image.width()) * scale).round() as u32).max(1);
    let height = ((f64::from(image.height()) * scale).round() as u32).max(1);
    let resized = image.resize_exact(width, height, image::imageops::FilterType::Triangle);
    let mut out = Vec::new();
    resized
        .write_to(&mut Cursor::new(&mut out), image::ImageFormat::Png)
        .map_err(|error| error.to_string())?;
    Ok((out, resized.width(), resized.height()))
}

fn base64_encode(bytes: &[u8]) -> String {
    use base64::{engine::general_purpose::STANDARD, Engine as _};
    STANDARD.encode(bytes)
}

fn base64_decode(text: &str) -> Result<Vec<u8>, String> {
    use base64::{engine::general_purpose::STANDARD, Engine as _};
    STANDARD.decode(text).map_err(|error| error.to_string())
}

#[cfg(test)]
mod tests {
    use super::normalize_png;
    use serde_json::json;
    use std::io::Cursor;

    #[test]
    fn keys_and_modifiers_follow_the_desktop_contract() {
        let (key, code, vk, text) = super::fixed_key("Enter", 0);
        assert_eq!(
            (key.as_str(), code.as_str(), vk, text),
            ("Enter", "Enter", 13, None)
        );
        let (key, _, _, text) = super::fixed_key("a", 8);
        assert_eq!((key.as_str(), text.as_deref()), ("A", Some("A")));
        let (_, _, _, text) = super::fixed_key("a", 4);
        assert_eq!(
            text, None,
            "command shortcuts must not type their character"
        );
        assert_eq!(
            super::parse_modifiers(Some(&json!("cmd,shift"))).unwrap(),
            12
        );
        assert!(super::parse_modifiers(Some(&json!("meta"))).is_err());
    }

    #[test]
    fn scroll_deltas_clamp_and_refuse_non_numbers() {
        let mut args = serde_json::Map::new();
        assert_eq!(super::bounded_delta(&args, "delta_y").unwrap(), 0.0);
        args.insert("delta_y".into(), json!(-9000));
        assert_eq!(super::bounded_delta(&args, "delta_y").unwrap(), -5000.0);
        args.insert("delta_y".into(), json!("20"));
        assert!(super::bounded_delta(&args, "delta_y").is_err());
    }

    #[test]
    fn downscale_keeps_the_long_edge_bound_and_png() {
        let source = image::RgbaImage::from_fn(40, 20, |x, y| {
            image::Rgba([(x * 6) as u8, (y * 12) as u8, 180, 255])
        });
        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgba8(source)
            .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
            .expect("encode fixture");
        let (out, width, height) = normalize_png(&bytes, 10).expect("normalize");
        assert_eq!((width, height), (10, 5));
        assert_eq!(&out[..8], b"\x89PNG\r\n\x1a\n");
    }

    #[test]
    fn small_images_keep_their_bytes() {
        let source = image::RgbaImage::from_fn(8, 4, |_, _| image::Rgba([1, 2, 3, 255]));
        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgba8(source)
            .write_to(&mut Cursor::new(&mut bytes), image::ImageFormat::Png)
            .expect("encode fixture");
        let (out, width, height) = normalize_png(&bytes, 100).expect("normalize");
        assert_eq!((width, height), (8, 4));
        assert_eq!(out, bytes);
    }
}
