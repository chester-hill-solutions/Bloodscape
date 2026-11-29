//! MCP provider adapter over the browser core.

use crab_agent::{
    policy::sensitive_category,
    provider::{BrowserProvider, ProviderCall, ProviderError, ProviderResult, ProviderStart},
    reads::{self, LiveTab, ReadContext},
};
use crab_browser_core::{CoreError, HeadlessBrowser, Request};
use crab_protocol::tool::{ToolProvenance, ToolResult};
use crab_state::SidebarItemID;
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;
use std::time::{Duration, Instant};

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

pub struct HeadlessProvider {
    browser: HeadlessBrowser,
    waits: BTreeMap<u64, WaitState>,
    next_wait: u64,
    allowed_sensitive: BTreeSet<String>,
}

impl HeadlessProvider {
    pub fn start(
        chrome: &Path,
        support: &Path,
        url: &str,
        sandbox: bool,
        allowed_sensitive: Vec<String>,
    ) -> Result<Self, String> {
        Ok(Self {
            browser: HeadlessBrowser::start(chrome, support, url, sandbox)?,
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
        self.browser.reclaim_idle_tabs(max_idle)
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
                item,
                kind,
                deadline: Instant::now() + Duration::from_millis(timeout),
                last: u64::MAX,
                stable_since: Instant::now(),
            },
        );
        Some(ProviderStart::Pending(ticket))
    }

    fn wait_result(&mut self, ticket: u64, state: &WaitState) -> Option<ProviderResult> {
        let (result, done) = match &state.kind {
            WaitKind::Navigation => {
                let ready = self
                    .browser
                    .evaluate_public(&state.item, "document.readyState")
                    .unwrap_or(Value::Null);
                if ready.as_str() == Some("complete") {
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
        if let Some(error) = self.sensitive_error(call) {
            return ProviderStart::Complete(Err(error));
        }
        let request = Request {
            tool: call.tool.clone(),
            arguments: call.arguments.clone(),
        };
        ProviderStart::Complete(
            self.browser
                .execute(&request)
                .map(|data| self.tool(&call.tool, data))
                .map_err(provider_error),
        )
    }

    fn poll(&mut self, _: &ProviderCall, ticket: u64) -> Option<ProviderResult> {
        let state = self.waits.get(&ticket).cloned()?;
        self.wait_result(ticket, &state)
    }

    fn cancel(&mut self, ticket: u64) {
        self.waits.remove(&ticket);
    }

    fn disconnected(&mut self, _: &str) {}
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
}
