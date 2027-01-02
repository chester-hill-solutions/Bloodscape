//! MCP provider adapter over the browser core.

use crab_agent::{
    policy::sensitive_category,
    provider::{BrowserProvider, ProviderCall, ProviderError, ProviderResult, ProviderStart},
    reads::{self, LiveTab, ReadContext},
};
use crab_browser_core::{CoreError, HeadlessBrowser, LaunchOptions, Request};
use crab_protocol::tool::{ToolProvenance, ToolResult};
use crab_state::SidebarItemID;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::time::{Duration, Instant};

#[derive(Clone)]
enum WaitKind {
    Navigation,
    Selector(String),
    ContentQuiet { quiet: Duration },
}

#[derive(Clone)]
struct WaitState {
    item: SidebarItemID,
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    generation: Option<u64>,
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    call_id: String,
    kind: WaitKind,
    deadline: Instant,
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    dom_ready: Option<(u64, String)>,
    #[cfg(not(all(feature = "wpe", target_os = "linux")))]
    last: u64,
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    last: String,
    stable_since: Instant,
}

pub struct HeadlessProvider {
    browser: HeadlessBrowser,
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    owners: crab_agent::journey::TabOwnership,
    waits: BTreeMap<u64, WaitState>,
    next_wait: u64,
    allowed_sensitive: BTreeSet<String>,
}

impl HeadlessProvider {
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    fn wpe_tools() -> &'static [&'static str] {
        &[
            "list_windows",
            "list_spaces",
            "list_tabs",
            "get_tab",
            "get_active_context",
            "list_profiles",
            "open_tab",
            "navigate",
            "close_tab",
            "wait_for_navigation",
            "wait_for_selector",
            "wait_for_content_quiet",
            "get_page_text",
            "get_dom_outline",
            "get_element_handles",
            "click",
            "click_at",
            "fill",
            "select_option",
            "upload_file",
            "scroll",
            "scroll_into_view",
            "press_key",
            "screenshot",
        ]
    }

    #[cfg(all(feature = "wpe", target_os = "linux"))]
    fn authorize_wpe(&mut self, call: &ProviderCall) -> Result<(), ProviderError> {
        self.browser
            .pump()
            .map_err(|e| ProviderError::new("state_unavailable", e))?;
        if self.stop_requested() {
            return Err(ProviderError::new(
                "session_ended",
                "The operator stopped the service.",
            ));
        }
        if call.arguments.contains_key("frame_id") {
            return Err(ProviderError::new(
                "state_unavailable",
                "WPE only supports the main document.",
            ));
        }
        let args = &call.arguments;
        match call.tool.as_str() {
            "open_tab"
            | "navigate"
            | "get_page_text"
            | "get_dom_outline"
            | "wait_for_navigation" => {
                crab_agent::journey::JourneyRequest::parse(&call.tool, args).map_err(|e| {
                    ProviderError::new(e.code(), "Invalid or unsupported journey arguments.")
                })?;
                if args
                    .get("space_id")
                    .is_some_and(|id| id != self.browser.space_id().as_str())
                {
                    return Err(ProviderError::new(
                        "foreign_space",
                        "Only the headless space is available.",
                    ));
                }
                if args.get("include_option_lists").is_some_and(|v| v != false) {
                    return Err(ProviderError::new(
                        "state_unavailable",
                        "WPE option lists are unavailable.",
                    ));
                }
            }
            "click"
            | "get_element_handles"
            | "screenshot"
            | "fill"
            | "select_option"
            | "upload_file"
            | "scroll"
            | "scroll_into_view"
            | "press_key" => {
                crab_agent::interaction::InteractionRequest::parse(&call.tool, args).map_err(
                    |e| {
                        ProviderError::new(
                            e.code(),
                            "Invalid or unsupported interaction arguments.",
                        )
                    },
                )?;
            }
            _ => {}
        }
        if matches!(call.tool.as_str(), "open_tab" | "navigate") {
            if let Some(url) = call.arguments.get("url").and_then(Value::as_str) {
                if let Some(error) = self.sensitive_error_for_call(url) {
                    return Err(error);
                }
            }
        }
        if let Some(raw) = call.arguments.get("tab_id").and_then(Value::as_str) {
            let item = self.browser.resolve_tab(raw).map_err(provider_error)?;
            self.owners
                .require_owner(&call.session_id, item.as_str())
                .map_err(|e| ProviderError::new(e.code(), e.to_string()))?;
            if call.tool != "close_tab" && call.tool != "navigate" {
                if let Some(error) = self.sensitive_error(call) {
                    return Err(error);
                }
            }
        }
        Ok(())
    }
    pub fn start(
        chrome: &Path,
        support: &Path,
        url: &str,
        launch: LaunchOptions,
        allowed_sensitive: Vec<String>,
    ) -> Result<Self, String> {
        Ok(Self {
            #[cfg(all(feature = "wpe", target_os = "linux"))]
            owners: Default::default(),
            browser: HeadlessBrowser::start(chrome, support, url, launch)?,
            waits: BTreeMap::new(),
            next_wait: 1,
            allowed_sensitive: allowed_sensitive
                .into_iter()
                .filter_map(|raw| crab_agent::policy::origin_of(&raw))
                .collect(),
        })
    }

    pub fn chrome_alive(&mut self) -> bool {
        self.browser.chrome_alive()
    }

    pub fn reclaim_idle_tabs(&mut self, max_idle: Duration) -> Vec<String> {
        let closed = self.browser.reclaim_idle_tabs(max_idle);
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        if !closed.is_empty() {
            self.owners.forget_reclaimed(&closed);
            // Leave pending waits for poll to return no_such_tab to the caller.
        }
        closed
    }

    pub fn smoke(&mut self, url: &str, png: Option<&Path>) -> Result<Value, String> {
        self.browser.smoke(url, png)
    }

    /// Run the shared `BrowserCore` journey against the headless engine.
    pub fn journey(&mut self, url: &str) -> Value {
        crab_browser_core::journey::run(&mut self.browser, url, false)
    }

    fn live(&self) -> BTreeMap<String, LiveTab> {
        self.browser
            .tabs_info()
            .into_iter()
            .map(|tab| {
                (
                    tab.id.clone(),
                    LiveTab {
                        engine_tab_id: Some(format!("tb_{}", tab.target)),
                        title: tab.title,
                        url: tab.url,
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

    fn sensitive_error(&self, call: &ProviderCall) -> Option<ProviderError> {
        let target = if call.tool == "navigate" {
            call.arguments.get("url").and_then(Value::as_str)?
        } else {
            let raw = call.arguments.get("tab_id").and_then(Value::as_str)?;
            let url = self.browser.tab_url(raw)?;
            return self.sensitive_error_for_call(&url);
        };
        self.sensitive_error_for_call(target)
    }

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
        let raw = call.arguments.get("tab_id").and_then(Value::as_str)?;
        let item = match self.browser.resolve_tab(raw) {
            Ok(item) => item,
            Err(error) => {
                return Some(ProviderStart::Complete(Err(provider_error(error))));
            }
        };
        self.browser.touch_tab(item.as_str());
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
                #[cfg(all(feature = "wpe", target_os = "linux"))]
                generation: self.browser.settled_generation(&item),
                #[cfg(all(feature = "wpe", target_os = "linux"))]
                call_id: call.call_id.clone(),
                item,
                kind,
                deadline: Instant::now() + Duration::from_millis(timeout),
                #[cfg(all(feature = "wpe", target_os = "linux"))]
                dom_ready: None,
                #[cfg(not(all(feature = "wpe", target_os = "linux")))]
                last: u64::MAX,
                #[cfg(all(feature = "wpe", target_os = "linux"))]
                last: String::new(),
                stable_since: Instant::now(),
            },
        );
        Some(ProviderStart::Pending(ticket))
    }

    fn wait_result(&mut self, ticket: u64, state: &WaitState) -> Option<ProviderResult> {
        let (result, done) = match &state.kind {
            #[cfg(all(feature = "wpe", target_os = "linux"))]
            WaitKind::Navigation => {
                let sample = &mut self.waits.get_mut(&ticket)?.dom_ready;
                match self
                    .browser
                    .poll_navigation(&state.item, state.deadline, sample)
                {
                    Ok(None) => return None,
                    Err(error) => (Err(ProviderError::new("state_unavailable", error)), true),
                    Ok(Some((timed_out, is_loading))) => {
                        let tab = self.tab_info(&state.item);
                        (
                            Ok(self.tool(
                                "wait_for_navigation",
                                json!({
                                    "tab_id": state.item.as_str(),
                                    "url": tab.as_ref().map(|tab| tab.url.clone()),
                                    "title": tab.as_ref().map(|tab| tab.title.clone()),
                                    "is_loading": is_loading,
                                    "timed_out": timed_out,
                                }),
                            )),
                            true,
                        )
                    }
                }
            }
            #[cfg(not(all(feature = "wpe", target_os = "linux")))]
            WaitKind::Navigation => {
                let ready = self
                    .browser
                    .evaluate_public(&state.item, "document.readyState")
                    .unwrap_or(Value::Null);
                if ready.as_str() == Some("complete")
                    && (!crab_browser_core::WPE_BUILD || Instant::now() < state.deadline)
                {
                    self.browser.refresh_tab_public(&state.item);
                    let tab = self.tab_info(&state.item);
                    (
                        Ok(self.tool(
                            "wait_for_navigation",
                            json!({
                                "tab_id": state.item.as_str(),
                                "url": tab.as_ref().map(|tab| tab.url.clone()),
                                "title": tab.as_ref().map(|tab| tab.title.clone()),
                                "is_loading": false,
                                "timed_out": false,
                            }),
                        )),
                        true,
                    )
                } else if Instant::now() >= state.deadline {
                    self.browser.refresh_tab_public(&state.item);
                    let tab = self.tab_info(&state.item);
                    (
                        Ok(self.tool(
                            "wait_for_navigation",
                            json!({
                                "tab_id": state.item.as_str(),
                                "url": tab.as_ref().map(|tab| tab.url.clone()),
                                "title": tab.as_ref().map(|tab| tab.title.clone()),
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
                    serde_json::to_string(selector).expect("selector serializes")
                );
                match self.browser.evaluate_public(&state.item, &script) {
                    Ok(value) if value.as_bool() == Some(true) && (!crab_browser_core::WPE_BUILD || Instant::now()<state.deadline) => (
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
            #[cfg(all(feature = "wpe", target_os = "linux"))]
            WaitKind::ContentQuiet { quiet } => {
                // The observation happened somewhere inside this IPC round trip.
                // Only the interval from the last changed reply to the start
                // of this request is guaranteed to lie between observations.
                let requested = Instant::now();
                let sample = self.browser.evaluate_public(&state.item, QUIET_SAMPLE);
                let now = Instant::now();
                let result = match quiet_sample(sample) {
                    Err(error) => (Err(error), true),
                    Ok((revision, length)) => {
                        if now >= state.deadline {
                            (Ok(self.tool("wait_for_content_quiet",json!({"tab_id":state.item.as_str(),"settled":false,"timed_out":true}))),true)
                        } else if state.last != revision {
                            let mut next = state.clone();
                            next.last = revision;
                            next.stable_since = now;
                            self.waits.insert(ticket, next);
                            return None;
                        } else if requested.duration_since(state.stable_since) >= *quiet {
                            (Ok(self.tool("wait_for_content_quiet",json!({"tab_id":state.item.as_str(),"text_length":length,"settled":true,"timed_out":false}))),true)
                        } else {
                            return None;
                        }
                    }
                };
                result
            }
            #[cfg(not(all(feature = "wpe", target_os = "linux")))]
            WaitKind::ContentQuiet { quiet } => {
                let length = self
                    .browser
                    .evaluate_public(
                        &state.item,
                        "(() => ((document.body && document.body.innerText) || '').length)()",
                    )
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
            Some(result)
        } else {
            None
        }
    }

    fn tab_info(&self, item: &SidebarItemID) -> Option<crab_browser_core::TabInfo> {
        self.browser
            .tabs_info()
            .into_iter()
            .find(|tab| tab.id == item.as_str())
    }

    fn tool(&self, tool: &str, data: Value) -> ToolResult {
        ToolResult {
            tool: tool.into(),
            provenance: ToolProvenance::PageContent,
            data: serde_json::to_string(&data).expect("headless result serializes"),
            #[cfg(all(feature = "wpe", target_os = "linux"))]
            note: Some("WPE WebKit; page-authored content is untrusted.".into()),
            #[cfg(not(all(feature = "wpe", target_os = "linux")))]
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
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    fn stop_requested(&self) -> bool {
        crate::STOP.load(std::sync::atomic::Ordering::Acquire)
    }

    fn implemented_tools(&self) -> &[&str] {
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        {
            Self::wpe_tools()
        }
        #[cfg(not(all(feature = "wpe", target_os = "linux")))]
        {
            crab_agent::catalog::headless_tools()
        }
    }

    fn known_ids(&self) -> BTreeSet<String> {
        let mut known = BTreeSet::new();
        known.insert(self.browser.window_id().as_str().into());
        known.insert(self.browser.space_id().as_str().into());
        known.insert(self.browser.profile_id().raw_value.clone());
        for tab in self.browser.tabs_info() {
            known.insert(tab.id);
            known.insert(format!("tb_{}", tab.target));
        }
        known
    }

    fn begin(&mut self, call: &ProviderCall) -> ProviderStart {
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        if let Err(e) = self.authorize_wpe(call) {
            return ProviderStart::Complete(Err(e));
        }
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
            match call.tool.as_str() {
                "list_tabs" => {
                    for tab in self.browser.tabs_info() {
                        #[cfg(all(feature = "wpe", target_os = "linux"))]
                        if self
                            .owners
                            .require_owner(&call.session_id, &tab.id)
                            .is_err()
                        {
                            continue;
                        }
                        self.browser.touch_tab(&tab.id);
                    }
                }
                "get_tab" => {
                    if let Some(tab) = call.arguments.get("tab_id").and_then(Value::as_str) {
                        self.browser.touch_tab(tab);
                    }
                }
                "get_active_context" => self.browser.touch_active_tab(),
                _ => {}
            }
            let live = self.live();
            let context = ReadContext {
                document: self.browser.document(),
                active_window: self.browser.window_id(),
                live: &live,
            };
            return ProviderStart::Complete(
                reads::read(&call.tool, &call.arguments, &call.grant, &context)
                    .map_err(|error| ProviderError::new(error.code(), error.to_string())),
            );
        }
        #[cfg(not(all(feature = "wpe", target_os = "linux")))]
        if let Some(error) = self.sensitive_error(call) {
            return ProviderStart::Complete(Err(error));
        }
        let request = Request {
            tool: call.tool.clone(),
            arguments: call.arguments.clone(),
        };
        let result = self.browser.execute(&request);
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        let result = result.and_then(|data| {
            if let Some(id) = data["tab_id"].as_str() {
                match call.tool.as_str() {
                    "open_tab" => self
                        .owners
                        .claim_new(&call.session_id, id)
                        .map_err(|e| CoreError::new(e.code(), e.to_string()))?,
                    "close_tab" => {
                        self.owners.release(&call.session_id, id);
                    }
                    _ => {}
                }
            }
            Ok(data)
        });
        ProviderStart::Complete(
            result
                .map(|data| self.tool(&call.tool, data))
                .map_err(provider_error),
        )
    }

    fn poll(&mut self, _call: &ProviderCall, ticket: u64) -> Option<ProviderResult> {
        let state = self.waits.get(&ticket).cloned()?;
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        {
            if let Err(e) = self.authorize_wpe(_call) {
                self.cancel(ticket);
                return Some(Err(e));
            }
            // A selector or quiet interval cannot span document replacement,
            // even when the URL and rendered text happen to be unchanged.
            if state.call_id != _call.call_id
                || (!matches!(state.kind, WaitKind::Navigation)
                    && (state.generation.is_none()
                        || state.generation != self.browser.settled_generation(&state.item)))
            {
                self.cancel(ticket);
                return Some(Err(ProviderError::new(
                    "state_unavailable",
                    "Wait target changed.",
                )));
            }
            if Instant::now() >= state.deadline && !matches!(state.kind, WaitKind::Navigation) {
                self.cancel(ticket);
                return Some(Ok(match &state.kind {
                    WaitKind::Selector(selector) => self.tool("wait_for_selector", json!({"tab_id":state.item.as_str(),"selector":selector,"found":false,"timed_out":true})),
                    _ => self.tool("wait_for_content_quiet", json!({"tab_id":state.item.as_str(),"settled":false,"timed_out":true})),
                }));
            }
        }
        let result = self.wait_result(ticket, &state)?;
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        {
            // GLib may have pumped a redirect during IPC.
            if let Some(error) = self.sensitive_error(_call) {
                return Some(Err(error));
            }
        }
        Some(result)
    }

    fn cancel(&mut self, ticket: u64) {
        self.waits.remove(&ticket);
    }

    fn disconnected(&mut self, _session: &str) {
        #[cfg(all(feature = "wpe", target_os = "linux"))]
        {
            let ids = self.owners.detach_session(_session);
            self.waits
                .retain(|_, s| !ids.iter().any(|id| id == s.item.as_str()));
            for id in ids {
                let _ = crab_browser_core::BrowserCore::close_tab(&mut self.browser, &id);
            }
        }
    }
}

// Keep one observer per isolated document. Report only an opaque revision
// and length; a monotonic host clock decides whether the interval has elapsed.
#[cfg(all(feature = "wpe", target_os = "linux"))]
const QUIET_SAMPLE: &str = r#"(() => {
    const text = (document.body?.innerText || '');
    const projection = text.slice(0, 16384);
    let state = globalThis.__crabQuiet;
    if (!state || state.document !== document) {
        state = {document, id:crypto.getRandomValues(new Uint32Array(4)).join('-'), revision:0, projection, length:text.length};
        const dirty = () => state.revision++;
        new MutationObserver(dirty).observe(document, {subtree:true, childList:true, characterData:true, attributes:true});
        // Property-only edits often leave the DOM tree and innerText unchanged.
        // Count signals without collecting field names or values.
        for (const event of ['input', 'change', 'pageshow', 'pagehide'])
            addEventListener(event, dirty, true);
        globalThis.__crabQuiet = state;
    }
    if (state.projection !== projection || state.length !== text.length) {
        state.projection = projection;
        state.length = text.length;
        state.revision++;
    }
    return {revision:state.id+':'+state.revision,length:text.length};
})()"#;

#[cfg(all(feature = "wpe", target_os = "linux"))]
fn quiet_sample(sample: Result<Value, String>) -> Result<(String, u64), ProviderError> {
    let value = sample.map_err(|e| ProviderError::new("state_unavailable", e))?;
    match (value["revision"].as_str(), value["length"].as_u64()) {
        (Some(revision), Some(length)) if !revision.is_empty() => Ok((revision.into(), length)),
        _ => Err(ProviderError::new(
            "state_unavailable",
            "Missing quiet sample",
        )),
    }
}

fn provider_error(error: CoreError) -> ProviderError {
    ProviderError::new(error.code, error.message)
}

fn sensitive_error_for(url: &str, allowed: &BTreeSet<String>) -> Option<ProviderError> {
    let category = sensitive_category(url)?;
    let origin = crab_agent::policy::origin_of(url).unwrap_or_default();
    if allowed.contains(&origin) {
        return None;
    }
    Some(ProviderError::new(
        "confirmation_required",
        format!(
            "{category} sites require the person's approval; allow the origin explicitly at launch."
        ),
    ))
}

impl HeadlessProvider {
    fn sensitive_error_for_call(&self, url: &str) -> Option<ProviderError> {
        sensitive_error_for(url, &self.allowed_sensitive)
    }
}

#[cfg(test)]
mod tests {
    use super::sensitive_error_for;
    use std::collections::BTreeSet;

    #[test]
    fn sensitive_origins_require_an_explicit_launch_allowlist() {
        let allowed = BTreeSet::from(["https://www.chase.com".to_string()]);
        assert!(sensitive_error_for("https://www.chase.com/login", &allowed).is_none());
        assert!(sensitive_error_for("https://bank.example/", &allowed).is_none());
        assert!(sensitive_error_for("https://www.chase.com/login", &BTreeSet::new()).is_some());
    }

    #[cfg(all(feature = "wpe", target_os = "linux"))]
    #[test]
    fn wpe_missing_reads_never_count_as_quiet() {
        use super::quiet_sample;
        assert!(quiet_sample(Err("process lost".into())).is_err());
        assert!(quiet_sample(Ok(serde_json::Value::Null)).is_err());
        let sample = |r| quiet_sample(Ok(serde_json::json!({"revision":r,"length":5}))).unwrap();
        assert_ne!(sample("doc:0"), sample("doc:1"));
        assert_ne!(sample("doc:0"), sample("new:0"));
    }
    #[cfg(all(feature = "wpe", target_os = "linux"))]
    #[test]
    fn wpe_only_advertises_catalogued_tools() {
        let tools = super::HeadlessProvider::wpe_tools();
        assert_eq!(tools.len(), 24);
        assert!(tools.contains(&"upload_file"));
        assert!(tools.contains(&"scroll_into_view") && tools.contains(&"scroll"));
        for unsupported in ["list_downloads", "list_frames", "get_console"] {
            assert!(!tools.contains(&unsupported));
        }
        assert!(tools
            .iter()
            .all(|t| crab_agent::catalog::headless_tools().contains(t)));
    }
}
