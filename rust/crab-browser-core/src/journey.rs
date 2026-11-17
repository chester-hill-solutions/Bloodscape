//! One scripted journey both engines must answer.
//!
//! The windowed CEF engine and the headless Chromium engine are different
//! backends behind [`BrowserCore`]. This module is the shared acceptance script:
//! open a tab, navigate, read text, list actionable handles, click one, read
//! again, screenshot and close. It never talks to an engine directly, so a
//! divergence between the two adapters shows up here rather than in the shell.
//!
//! [`run`] returns a receipt and never fails: a broken step is recorded as
//! `ok: false` with the engine's error, and the caller decides what to do.

use crate::provider::{BrowserCore, CoreError, CoreResult, Request};
use serde_json::{json, Map, Value};

const MAX_TEXT_BYTES: usize = 32_768;
const MAX_HANDLES: u64 = 200;
const MAX_PIXEL_SIZE: u64 = 900;

/// The journey's own page: no network, one button, and text that changes when
/// the button is pressed, so a click can be proven instead of assumed.
pub fn fixture_url() -> String {
    data_url(
        "<!doctype html><html><head><title>Journey</title></head><body>\
         <h1>Journey page</h1><button id=\"go\" onclick=\"document.title='Pressed'\">Press me</button>\
         <p id=\"note\">ready</p></body></html>",
    )
}

/// A second page so `back`/`forward` have somewhere to go.
pub fn second_url() -> String {
    data_url("<!doctype html><html><head><title>Second</title></head><body><h1>Second page</h1></body></html>")
}

fn data_url(html: &str) -> String {
    let mut url = String::from("data:text/html;charset=utf-8,");
    for byte in html.bytes() {
        match byte {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                url.push(byte as char)
            }
            _ => url.push_str(&format!("%{byte:02X}")),
        }
    }
    url
}

fn request(tool: &str, arguments: Value) -> Request {
    Request {
        tool: tool.to_string(),
        arguments: match arguments {
            Value::Object(map) => map,
            _ => Map::new(),
        },
    }
}

fn text_bytes(result: &Value) -> u64 {
    result
        .get("text")
        .and_then(Value::as_str)
        .map(|text| text.len() as u64)
        .unwrap_or(0)
}

/// The first handle a person could actually press: visible, enabled, receiving
/// events and inside the viewport.
fn actionable_handle(result: &Value) -> Option<String> {
    result
        .get("elements")
        .and_then(Value::as_array)?
        .iter()
        .find(|element| {
            let flag = |name: &str| element.get(name).and_then(Value::as_bool).unwrap_or(true);
            element.get("handle").and_then(Value::as_str).is_some()
                && flag("visible")
                && flag("enabled")
                && flag("receives_events")
                && flag("in_viewport")
        })
        .and_then(|element| element.get("handle"))
        .and_then(Value::as_str)
        .map(str::to_owned)
}

struct Receipt {
    steps: Vec<Value>,
    tab_id: Option<String>,
    failure: Option<Value>,
}

impl Receipt {
    fn record(&mut self, tool: &str, detail: Value) {
        self.steps
            .push(json!({"tool": tool, "ok": true, "detail": detail}));
    }

    fn fail(&mut self, tool: &str, error: &CoreError) {
        let failure = json!({"tool": tool, "code": error.code, "message": error.message});
        self.steps
            .push(json!({"tool": tool, "ok": false, "error": failure.clone()}));
        self.failure = Some(failure);
    }
}

/// Drive `core` through the shared journey against `url`.
///
/// `adopt` marks an engine whose windowed tab already exists: `open_tab` and
/// `close_tab` are then owned by the shell, so they are reported as adopted
/// rather than run. Everything else is identical on both engines.
pub fn run(core: &mut dyn BrowserCore, url: &str, adopt: bool) -> Value {
    let mut receipt = Receipt {
        steps: Vec::new(),
        tab_id: None,
        failure: None,
    };
    let tab = match open(core, url, adopt) {
        Ok(tab) => {
            receipt.record(
                "open_tab",
                json!({
                    "tab_id": tab,
                    "adopted": adopt,
                }),
            );
            receipt.tab_id = Some(tab.clone());
            tab
        }
        Err(error) => {
            receipt.fail("open_tab", &error);
            return finish(receipt, url, adopt);
        }
    };

    let navigate = core.execute(&request("navigate", json!({"tab_id": tab, "url": url})));
    match navigate {
        Ok(result) => receipt.record("navigate", json!({"url": result.get("url")})),
        Err(error) => {
            receipt.fail("navigate", &error);
            return finish(receipt, url, adopt);
        }
    }

    let first_text = match core.execute(&request(
        "get_page_text",
        json!({"tab_id": tab, "limit": MAX_TEXT_BYTES}),
    )) {
        Ok(result) => {
            receipt.record(
                "get_page_text",
                json!({"bytes": text_bytes(&result), "title": result.get("title")}),
            );
            result
        }
        Err(error) => {
            receipt.fail("get_page_text", &error);
            return finish(receipt, url, adopt);
        }
    };
    if text_bytes(&first_text) == 0 {
        receipt.fail(
            "get_page_text",
            &CoreError::new("empty_document", "The journey page read back no text."),
        );
        return finish(receipt, url, adopt);
    }

    let handles = match core.execute(&request(
        "get_element_handles",
        json!({"tab_id": tab, "max_handles": MAX_HANDLES}),
    )) {
        Ok(result) => result,
        Err(error) => {
            receipt.fail("get_element_handles", &error);
            return finish(receipt, url, adopt);
        }
    };
    let count = handles
        .get("elements")
        .and_then(Value::as_array)
        .map(Vec::len)
        .unwrap_or(0);
    receipt.record("get_element_handles", json!({"elements": count}));
    let Some(handle) = actionable_handle(&handles) else {
        receipt.fail(
            "get_element_handles",
            &CoreError::new(
                "no_actionable_element",
                "The journey page exposed no visible enabled handle.",
            ),
        );
        return finish(receipt, url, adopt);
    };

    match core.execute(&request(
        "click",
        json!({"tab_id": tab, "handle": handle, "click_count": 1}),
    )) {
        Ok(result) => {
            let clicked = result
                .get("handle")
                .and_then(Value::as_str)
                .map(str::to_owned)
                .unwrap_or(handle);
            receipt.record("click", json!({"handle": clicked}));
        }
        Err(error) => {
            receipt.fail("click", &error);
            return finish(receipt, url, adopt);
        }
    }

    match core.execute(&request(
        "get_page_text",
        json!({"tab_id": tab, "limit": MAX_TEXT_BYTES}),
    )) {
        Ok(result) => receipt.record(
            "get_page_text",
            json!({"bytes": text_bytes(&result), "title": result.get("title")}),
        ),
        Err(error) => {
            receipt.fail("get_page_text", &error);
            return finish(receipt, url, adopt);
        }
    }

    // History: go to a second page, step back to the journey page, step forward
    // again. This is the only proof the shell's back/forward verbs work on an
    // engine, so it is part of the shared script.
    match core.execute(&request(
        "navigate",
        json!({"tab_id": tab, "url": second_url()}),
    )) {
        Ok(_) => receipt.record("navigate", json!({"page": "second"})),
        Err(error) => {
            receipt.fail("navigate", &error);
            return finish(receipt, url, adopt);
        }
    }
    for (verb, expected) in [("back", "Journey page"), ("forward", "Second page")] {
        let moved = if verb == "back" {
            core.back(&tab)
        } else {
            core.forward(&tab)
        };
        match moved {
            Ok(()) => receipt.record(verb, json!({"expected": expected})),
            Err(error) => {
                receipt.fail(verb, &error);
                return finish(receipt, url, adopt);
            }
        }
        match read(core, &tab) {
            Ok(text) => {
                receipt.record(
                    "get_page_text",
                    json!({"bytes": text.len(), "matched": text.contains(expected)}),
                );
                if !text.contains(expected) {
                    receipt.fail(
                        verb,
                        &CoreError::new(
                            "stale_document",
                            format!("After {verb} the page did not show {expected}."),
                        ),
                    );
                    return finish(receipt, url, adopt);
                }
            }
            Err(error) => {
                receipt.fail("get_page_text", &error);
                return finish(receipt, url, adopt);
            }
        }
    }

    match core.execute(&request(
        "screenshot",
        json!({"tab_id": tab, "max_pixel_size": MAX_PIXEL_SIZE}),
    )) {
        Ok(result) => {
            let bytes = result.get("bytes").and_then(Value::as_u64).unwrap_or(0);
            receipt.record(
                "screenshot",
                json!({
                    "bytes": bytes,
                    "width": result.get("width"),
                    "height": result.get("height"),
                    "format": result.get("format"),
                }),
            );
            if bytes == 0 {
                receipt.fail(
                    "screenshot",
                    &CoreError::new("empty_capture", "The screenshot had no PNG bytes."),
                );
            }
        }
        Err(error) => receipt.fail("screenshot", &error),
    }

    if receipt.failure.is_none() && !adopt {
        match core.execute(&request("close_tab", json!({"tab_id": tab}))) {
            Ok(_) => {
                let still_open = core
                    .tabs()
                    .iter()
                    .any(|tab| tab.id == receipt.tab_id.clone().unwrap_or_default());
                receipt.record("close_tab", json!({"gone": !still_open}));
            }
            Err(error) => receipt.fail("close_tab", &error),
        }
    }
    finish(receipt, url, adopt)
}

fn read(core: &mut dyn BrowserCore, tab: &str) -> CoreResult<String> {
    let result = core.execute(&request(
        "get_page_text",
        json!({"tab_id": tab, "limit": MAX_TEXT_BYTES}),
    ))?;
    Ok(result
        .get("text")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned())
}

fn open(core: &mut dyn BrowserCore, url: &str, adopt: bool) -> CoreResult<String> {
    if adopt {
        return core.active_tab().ok_or_else(|| {
            CoreError::new("no_active_tab", "The adopted engine has no active tab.")
        });
    }
    let result = core.execute(&request("open_tab", json!({"url": url})))?;
    result
        .get("tab_id")
        .and_then(Value::as_str)
        .map(str::to_owned)
        .ok_or_else(|| CoreError::new("state_unavailable", "open_tab returned no tab_id"))
}

fn finish(mut receipt: Receipt, url: &str, adopt: bool) -> Value {
    if adopt {
        receipt.record("adopt", json!({"note": "the shell owns this tab"}));
    }
    json!({
        "ok": receipt.failure.is_none(),
        "url": url,
        "mode": if adopt { "adopt" } else { "own" },
        "tab_id": receipt.tab_id,
        "steps": receipt.steps,
        "failure": receipt.failure,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::provider::TabInfo;

    /// A core that answers like the journey page: one pressable button, and a
    /// title that changes once the button is clicked.
    struct FakeCore {
        tabs: Vec<TabInfo>,
        clicked: bool,
        fail_text: bool,
        page: usize,
    }

    impl Default for FakeCore {
        fn default() -> Self {
            Self {
                tabs: Vec::new(),
                clicked: false,
                fail_text: false,
                page: 0,
            }
        }
    }

    impl BrowserCore for FakeCore {
        fn execute(&mut self, request: &Request) -> CoreResult<Value> {
            match request.tool.as_str() {
                "open_tab" => {
                    self.tabs.push(TabInfo {
                        id: "tab_1".into(),
                        target: "t1".into(),
                        title: "Journey".into(),
                        url: "data:,".into(),
                        loading: false,
                    });
                    Ok(json!({"tab_id": "tab_1"}))
                }
                "navigate" => {
                    if request.arguments.get("url").and_then(Value::as_str)
                        == Some(second_url().as_str())
                    {
                        self.page = 1;
                    }
                    Ok(json!({"tab_id": "tab_1", "url": "data:,"}))
                }
                "get_page_text" => {
                    if self.fail_text {
                        return Err(CoreError::new("no_such_tab", "gone"));
                    }
                    if self.page == 1 {
                        return Ok(json!({"text": "Second page", "title": "Second"}));
                    }
                    Ok(json!({
                        "text": "Journey page",
                        "title": if self.clicked { "Pressed" } else { "Journey" },
                    }))
                }
                "get_element_handles" => Ok(json!({
                    "elements": [
                        {"handle": "hidden", "visible": false},
                        {"handle": "go", "role": "button", "visible": true, "enabled": true,
                         "receives_events": true, "in_viewport": true},
                    ],
                })),
                "click" => {
                    self.clicked = true;
                    Ok(json!({"handle": "go"}))
                }
                "screenshot" => Ok(json!({
                    "format": "png", "width": 10, "height": 10, "bytes": 42,
                })),
                "close_tab" => {
                    self.tabs.clear();
                    Ok(json!({"closed": true}))
                }
                other => Err(CoreError::new("state_unavailable", other)),
            }
        }

        fn tabs(&self) -> Vec<TabInfo> {
            self.tabs.clone()
        }

        fn active_tab(&self) -> Option<String> {
            self.tabs.first().map(|tab| tab.id.clone())
        }

        fn close_tab(&mut self, _tab: &str) -> CoreResult<()> {
            self.tabs.clear();
            Ok(())
        }

        fn back(&mut self, _tab: &str) -> CoreResult<()> {
            self.page = 0;
            Ok(())
        }

        fn forward(&mut self, _tab: &str) -> CoreResult<()> {
            self.page = 1;
            Ok(())
        }

        fn reload(&mut self, _tab: &str) -> CoreResult<()> {
            Ok(())
        }
    }

    fn tools(receipt: &Value) -> Vec<String> {
        receipt["steps"]
            .as_array()
            .expect("steps")
            .iter()
            .map(|step| step["tool"].as_str().expect("tool").to_owned())
            .collect()
    }

    #[test]
    fn fixture_url_is_self_contained_and_escaped() {
        let url = fixture_url();
        assert!(url.starts_with("data:text/html;charset=utf-8,"));
        assert!(!url.contains(' '));
        assert!(url.contains("Press%20me"));
        assert!(url.contains("%3Cbutton"));
    }

    #[test]
    fn journey_walks_every_step_and_proves_the_click() {
        let mut core = FakeCore::default();
        let receipt = run(&mut core, &fixture_url(), false);
        assert_eq!(receipt["ok"], true, "{receipt}");
        assert_eq!(
            tools(&receipt),
            [
                "open_tab",
                "navigate",
                "get_page_text",
                "get_element_handles",
                "click",
                "get_page_text",
                "navigate",
                "back",
                "get_page_text",
                "forward",
                "get_page_text",
                "screenshot",
                "close_tab",
            ]
        );
        let texts: Vec<&Value> = receipt["steps"]
            .as_array()
            .expect("steps")
            .iter()
            .filter(|step| step["tool"] == "get_page_text" && step["detail"].get("title").is_some())
            .map(|step| &step["detail"]["title"])
            .collect();
        assert_eq!(texts, [&json!("Journey"), &json!("Pressed")]);
        assert_eq!(receipt["steps"][12]["detail"]["gone"], true);
    }

    #[test]
    fn a_failed_step_stops_the_journey_and_names_itself() {
        let mut core = FakeCore {
            fail_text: true,
            ..FakeCore::default()
        };
        let receipt = run(&mut core, &fixture_url(), false);
        assert_eq!(receipt["ok"], false);
        assert_eq!(receipt["failure"]["tool"], "get_page_text");
        assert_eq!(receipt["failure"]["code"], "no_such_tab");
        assert_eq!(tools(&receipt), ["open_tab", "navigate", "get_page_text"]);
    }

    #[test]
    fn adopting_a_shell_tab_skips_open_and_close() {
        let mut core = FakeCore::default();
        core.tabs.push(TabInfo {
            id: "tab_1".into(),
            target: "t1".into(),
            title: "Journey".into(),
            url: "data:,".into(),
            loading: false,
        });
        let receipt = run(&mut core, &fixture_url(), true);
        assert_eq!(receipt["ok"], true, "{receipt}");
        assert_eq!(receipt["mode"], "adopt");
        let steps = tools(&receipt);
        assert_eq!(steps.first().map(String::as_str), Some("open_tab"));
        assert!(!steps.contains(&"close_tab".to_string()));
        assert_eq!(steps.last().map(String::as_str), Some("adopt"));
    }
}
