//! Own-tab browser provider backed by headless Chromium over CDP.

use crate::cdp::Cdp;
use crab_agent::{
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
];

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
        };
        provider.attach_new_target(FIRST_ITEM.to_owned(), url)?;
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
                        engine_tab_id: Some(tab.target.clone()),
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
        ProviderStart::Complete(self.begin_sync(call))
    }

    fn poll(&mut self, _: &ProviderCall, _: u64) -> Option<ProviderResult> {
        None
    }

    fn cancel(&mut self, _: u64) {}

    fn disconnected(&mut self, _: &str) {}
}

impl HeadlessProvider {
    fn grant(&self, call: &ProviderCall) -> SessionGrant {
        call.grant.clone()
    }

    fn begin_sync(&mut self, call: &ProviderCall) -> ProviderResult {
        match call.tool.as_str() {
            "open_tab" => {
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
            "screenshot" => self.screenshot(call),
            _ => Err(ProviderError::new(
                "state_unavailable",
                "This tool is not implemented by the headless browser.",
            )),
        }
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
    use std::io::Cursor;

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
