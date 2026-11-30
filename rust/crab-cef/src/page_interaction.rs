//! Fixed, bounded renderer reports for native page interaction.
//!
//! The page-authored data returned here is untrusted. Scripts are private builders; callers can
//! select only a bounded CSS scope and never supply JavaScript or a DevTools method.

use std::collections::HashMap;
use std::time::Duration;

use crate::runtime::{BrowserId, Rect};

pub const MAX_ELEMENT_HANDLES: usize = 1_000;
pub const MAX_SELECTOR_BYTES: usize = 8_192;
pub const MAX_ACTION_TEXT_BYTES: usize = 32_768;
pub const MAX_SELECTION_BYTES: usize = 4_096;
pub const MAX_FILE_NAMES: usize = 8;
pub const MAX_FILE_NAME_BYTES: usize = 128;
pub const MAX_SCROLL_DELTA: f64 = 5_000.0;
pub const MAX_SCREENSHOT_PIXELS: u32 = 4_000;
pub const MAX_CAPTURE_CSS_HEIGHT: f64 = 20_000.0;
pub const DEFAULT_DOM_OUTLINE_NODES: usize = 400;
pub const MAX_DOM_OUTLINE_NODES: usize = 2_000;
pub const MAX_ACTION_TIMEOUT: Duration = Duration::from_secs(10);
pub(super) const HANDLES_SENTINEL: &str = "__crab_element_handles__";
pub(super) const BOX_SENTINEL: &str = "__crab_element_box__";
pub(super) const DIFF_SENTINEL: &str = "__crab_page_diff__";
pub(super) const DOM_OUTLINE_SENTINEL: &str = "__crab_distilled_dom__";
pub(super) const SELECT_OPTION_SENTINEL: &str = "__crab_select_option__";
pub(super) const SCROLL_SENTINEL: &str = "__crab_page_scroll__";
pub(super) const FOCUS_SENTINEL: &str = "__crab_focus__";
pub(super) const SCROLL_INTO_VIEW_SENTINEL: &str = "__crab_scroll_into_view__";
pub(super) const SCREENSHOT_METRICS_SENTINEL: &str = "__crab_screenshot_metrics__";
const MAX_REPORT_BYTES: usize = 256 * 1024;

#[derive(Clone, Debug)]
pub struct ElementHandlesRequest {
    pub browser: BrowserId,
    pub expected_document_version: u64,
    pub max_handles: usize,
    pub scope_selector: Option<String>,
    pub timeout: Duration,
}

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct ElementHandlesRequestId(pub u64);

#[derive(Clone, Debug, PartialEq)]
pub struct ElementHandle {
    pub handle: String,
    pub role: String,
    pub text: String,
    pub box_css: Rect,
    pub tag: Option<String>,
    pub id: Option<String>,
    pub name: Option<String>,
    pub href: Option<String>,
    pub native_control: Option<String>,
    pub visible: bool,
    pub enabled: bool,
    pub editable: bool,
    pub receives_events: bool,
    pub is_stable: bool,
    pub in_viewport: bool,
    pub is_clipped: bool,
    /// Length of the field's value in UTF-16 code units, the unit CEF's IME
    /// replacement range uses. Zero for non-fields.
    pub value_length: usize,
    /// Number of files an `<input type=file>` currently holds; zero elsewhere.
    pub file_count: usize,
    /// Up to [`MAX_FILE_NAMES`] names an `<input type=file>` holds. Names only:
    /// a page never receives or reports the local path.
    pub file_names: Vec<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ElementHandlesResult {
    pub browser: BrowserId,
    pub document_version: u64,
    pub url: String,
    pub mutation_gen: u64,
    pub viewport_css: Rect,
    pub elements: Vec<ElementHandle>,
    pub is_truncated: bool,
}

#[derive(Clone, Debug)]
pub struct DomOutlineRequest {
    pub browser: BrowserId,
    pub expected_document_version: u64,
    pub max_nodes: usize,
    pub timeout: Duration,
}

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct DomOutlineRequestId(pub u64);

#[derive(Clone, Debug, PartialEq)]
pub struct DomOutlineNode {
    pub depth: usize,
    pub tag: String,
    pub id: Option<String>,
    pub classes: Option<String>,
    pub role: Option<String>,
    pub label: Option<String>,
    pub text: Option<String>,
    pub box_css: Rect,
    pub in_viewport: bool,
    pub is_clipped: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct DomOutlineResult {
    pub browser: BrowserId,
    pub document_version: u64,
    pub title: String,
    pub lang: Option<String>,
    pub url: Option<String>,
    pub outline: Vec<DomOutlineNode>,
    pub viewport_css: Rect,
    pub node_count: usize,
    pub is_truncated: bool,
}

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct ScrollRequestId(pub u64);

#[derive(Clone, Debug)]
pub struct ScrollRequest {
    pub browser: BrowserId,
    pub expected_document_version: u64,
    pub delta_x: f64,
    pub delta_y: f64,
    pub timeout: Duration,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ScrollPosition {
    pub x: f64,
    pub y: f64,
    pub scroll_width: f64,
    pub scroll_height: f64,
    pub viewport_width: f64,
    pub viewport_height: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct ScrollResult {
    pub browser: BrowserId,
    pub document_version: u64,
    pub url: String,
    pub delta_x: f64,
    pub delta_y: f64,
    pub scroll: ScrollPosition,
}

#[derive(Clone, Debug, PartialEq)]
pub enum ScrollConsoleReport {
    Point { x: f64, y: f64 },
    Position(ScrollPosition),
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SelectOptionTarget {
    Handle(String),
    Selector(String),
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SelectOptionChoice {
    Label(String),
    Value(String),
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SelectOptionReport {
    pub status: String,
    pub value: Option<String>,
    pub label: Option<String>,
    pub index: Option<usize>,
    pub count: Option<usize>,
    pub events: Vec<String>,
    pub verified: bool,
    pub reason: Option<String>,
    pub is_truncated: bool,
}

/// What one `select_option` report means for the pending action.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum SelectionOutcome {
    Selected,
    /// The handle, selector or requested option did not exist.
    NoSuchTarget,
    /// The element was not a usable select, or the request was ambiguous.
    Refused,
    /// A report the script never produces, or one that lost its status.
    Unknown,
}

/// Classify a select report's status the same way whether the script ran over
/// DevTools (windowed) or directly in the page (windowless).
pub(crate) fn classify_selection(status: &str) -> SelectionOutcome {
    match status {
        "selected" => SelectionOutcome::Selected,
        "no_such_element" | "no_such_option" => SelectionOutcome::NoSuchTarget,
        "ambiguous_element" | "ambiguous_option" | "refused" => SelectionOutcome::Refused,
        _ => SelectionOutcome::Unknown,
    }
}

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct ScreenshotRequestId(pub u64);

#[derive(Clone, Debug)]
pub struct ScreenshotRequest {
    pub browser: BrowserId,
    pub expected_document_version: u64,
    pub max_pixel_size: u32,
    pub full_page: bool,
    pub timeout: Duration,
}

#[derive(Clone, Debug)]
pub struct ScreenshotResult {
    pub browser: BrowserId,
    pub document_version: u64,
    pub url: String,
    pub png: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub css_width: f64,
    pub css_height: f64,
    pub page_height: Option<f64>,
    pub captured_height: Option<f64>,
    pub is_truncated: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct ScreenshotMetrics {
    pub inner_width: f64,
    pub inner_height: f64,
    pub device_pixel_ratio: f64,
    pub scroll_width: f64,
    pub scroll_height: f64,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PageAction {
    Click {
        handle: String,
        click_count: u8,
    },
    Fill {
        handle: String,
        text: String,
    },
    PressKey {
        handle: String,
        key: String,
        modifiers: u32,
    },
    SelectOption {
        target: SelectOptionTarget,
        choice: SelectOptionChoice,
    },
    ScrollIntoView {
        handle: String,
    },
}

#[derive(Clone, Debug)]
pub struct PageActionRequest {
    pub browser: BrowserId,
    pub expected_document_version: u64,
    pub timeout: Duration,
    pub include_diff: bool,
    pub action: PageAction,
}

#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct PageActionRequestId(pub u64);

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PageActionDiffEntry {
    pub handle: String,
    pub role: String,
    pub name: String,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PageActionDiff {
    pub url_changed: bool,
    pub title_changed: bool,
    pub document_changed: bool,
    pub added: Vec<PageActionDiffEntry>,
    pub removed: Vec<PageActionDiffEntry>,
    pub added_count: usize,
    pub removed_count: usize,
    pub is_truncated: bool,
    pub settled_ms: u64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct PageActionResult {
    pub browser: BrowserId,
    pub document_version: u64,
    pub url: String,
    pub handle: String,
    pub role: String,
    pub point_css: (f64, f64),
    pub click_count: u8,
    pub character_count: usize,
    pub key: Option<String>,
    pub modifiers: u32,
    pub selection: Option<SelectOptionReport>,
    /// Where the element ended up after `scroll_into_view`; `None` for pointer actions.
    pub box_css: Option<Rect>,
    pub in_viewport: Option<bool>,
    pub scroll: Option<ScrollPosition>,
    /// CEF accepted and completed the fixed input operation; this does not claim the page changed.
    pub delivered: bool,
    pub diff: Option<PageActionDiff>,
}

pub(crate) fn validate_handles_request(request: &ElementHandlesRequest) -> bool {
    (1..=MAX_ELEMENT_HANDLES).contains(&request.max_handles)
        && request.timeout > Duration::ZERO
        && request.timeout <= MAX_ACTION_TIMEOUT
        && request.scope_selector.as_ref().is_none_or(|selector| {
            !selector.trim().is_empty()
                && selector.len() <= MAX_SELECTOR_BYTES
                && !selector.chars().any(char::is_control)
        })
}

pub(crate) fn validate_dom_outline_request(request: &DomOutlineRequest) -> bool {
    (1..=MAX_DOM_OUTLINE_NODES).contains(&request.max_nodes)
        && request.timeout > Duration::ZERO
        && request.timeout <= MAX_ACTION_TIMEOUT
}

pub(crate) fn validate_action_request(request: &PageActionRequest) -> bool {
    if request.timeout <= Duration::ZERO || request.timeout > MAX_ACTION_TIMEOUT {
        return false;
    }
    match &request.action {
        PageAction::Click {
            handle,
            click_count,
        } => valid_handle(handle) && (1..=2).contains(click_count),
        PageAction::Fill { handle, text } => {
            valid_handle(handle) && text.len() <= MAX_ACTION_TEXT_BYTES && !text.contains('\0')
        }
        PageAction::PressKey {
            handle,
            key,
            modifiers,
        } => valid_handle(handle) && *modifiers <= 0b1111 && valid_press_key(key),
        PageAction::ScrollIntoView { handle } => valid_handle(handle),
        PageAction::SelectOption { target, choice } => {
            let target_valid = match target {
                SelectOptionTarget::Handle(handle) => valid_handle(handle),
                SelectOptionTarget::Selector(selector) => {
                    !selector.trim().is_empty()
                        && selector.len() <= MAX_SELECTOR_BYTES
                        && !selector.chars().any(char::is_control)
                }
            };
            let choice_valid = match choice {
                SelectOptionChoice::Label(value) | SelectOptionChoice::Value(value) => {
                    value.len() <= MAX_SELECTION_BYTES
                }
            };
            target_valid && choice_valid
        }
    }
}

pub(crate) fn validate_scroll_request(request: &ScrollRequest) -> bool {
    request.timeout > Duration::ZERO
        && request.timeout <= MAX_ACTION_TIMEOUT
        && request.delta_x.is_finite()
        && request.delta_y.is_finite()
        && request.delta_x.abs() <= MAX_SCROLL_DELTA
        && request.delta_y.abs() <= MAX_SCROLL_DELTA
}

pub(crate) fn validate_screenshot_request(request: &ScreenshotRequest) -> bool {
    (1..=MAX_SCREENSHOT_PIXELS).contains(&request.max_pixel_size)
        && request.timeout > Duration::ZERO
        && request.timeout <= MAX_ACTION_TIMEOUT
}

fn valid_press_key(key: &str) -> bool {
    matches!(
        key,
        "Enter"
            | "Tab"
            | "Escape"
            | "Backspace"
            | "ArrowUp"
            | "ArrowDown"
            | "ArrowLeft"
            | "ArrowRight"
            | "Home"
            | "End"
            | "PageUp"
            | "PageDown"
    ) || (key.chars().count() == 1
        && key
            .chars()
            .next()
            .is_some_and(|ch| ch.is_ascii() && (' '..='~').contains(&ch)))
}

fn valid_handle(handle: &str) -> bool {
    handle.len() <= 128
        && handle.starts_with("eh_")
        && handle
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_')
}

pub(crate) fn handles_script(nonce: &str, max_handles: usize, scope: Option<&str>) -> String {
    let selector = scope
        .map(serde_json::to_string)
        .transpose()
        .expect("selector string serialization is infallible")
        .unwrap_or_else(|| "null".to_owned());
    format!(
        r#"(function(){{
          try {{
            var doc=document, w=window;
            var reg=w.__crabRustHandles;
            if(!reg||reg.doc!==doc){{
              var gen=(w.crypto&&w.crypto.randomUUID)?w.crypto.randomUUID().replace(/-/g,''):
                Date.now().toString(36)+Math.random().toString(36).slice(2);
              reg={{doc:doc,prefix:'eh_'+gen+'_',next:1,byElement:new WeakMap(),byHandle:new Map()}};
              w.__crabRustHandles=reg;
            }}
            reg.byHandle.forEach(function(n,h){{if(!n.isConnected||n.ownerDocument!==doc)reg.byHandle.delete(h);}});
            function handle(el){{var h=reg.byElement.get(el);if(h)return h;h=reg.prefix+reg.next++;
              reg.byElement.set(el,h);reg.byHandle.set(h,el);return h;}}
            function rect(el){{var r=el.getBoundingClientRect();return {{x:r.left,y:r.top,width:r.width,height:r.height}};}}
            function visible(el,r){{if(!el.isConnected||!r||r.width<=0||r.height<=0)return false;
              for(var n=el;n&&n.nodeType===1;n=n.parentElement){{var s=getComputedStyle(n);
                if(s.display==='none'||s.visibility==='hidden'||s.visibility==='collapse'||parseFloat(s.opacity||'1')<=0)return false;}}
              return true;}}
            function enabled(el){{return !el.disabled&&!(el.matches&&el.matches(':disabled'))&&
              !(el.closest&&el.closest('[inert],[aria-disabled="true"]'));}}
            function editable(el){{if(!enabled(el)||el.readOnly||el.closest&&el.closest('[aria-readonly="true"]'))return false;
              if(el.isContentEditable)return true;var t=String(el.tagName||'').toLowerCase();
              if(t==='textarea')return true;if(t!=='input')return false;
              return ['text','search','email','password','tel','url','number'].indexOf(String(el.type||'text').toLowerCase())>=0;}}
            var selector={selector};
            if(selector===null)selector='a[href],button,input:not([type=hidden]),select,textarea,[contenteditable]:not([contenteditable=false]),[role="button"],[role="link"],[role="textbox"],[role="checkbox"],[role="radio"],[role="combobox"],[role="switch"],[role="option"],[role="menuitem"]';
            var nodes;
            try{{nodes=doc.querySelectorAll(selector);}}catch(e){{console.log('{HANDLES_SENTINEL}{nonce}:'+JSON.stringify({{invalid_selector:true}}));return;}}
            var v={{x:0,y:0,width:Math.max(0,w.innerWidth||0),height:Math.max(0,w.innerHeight||0)}};
            var out=[],truncated=false,bytes=128;
            for(var i=0;i<nodes.length;i++){{var el=nodes[i];if(String(el.tagName||'').toLowerCase()==='input'&&String(el.type).toLowerCase()==='hidden')continue;
              var r=rect(el);if(!visible(el,r))continue;if(out.length>={max_handles}){{truncated=true;break;}}
              var cx=r.x+r.width/2,cy=r.y+r.height/2,hit=doc.elementFromPoint(cx,cy);
              var tag=String(el.tagName||'').toLowerCase(),type=String(el.type||'').toLowerCase();
              var valueLength=0;
              if(tag==='input'||tag==='textarea')valueLength=String(el.value||'').length;
              else if(el.isContentEditable)valueLength=String(el.textContent||'').length;
              var fileCount=0,fileNames=[];
              if(tag==='input'&&type==='file'&&el.files){{fileCount=el.files.length;
                for(var fi=0;fi<el.files.length&&fi<8;fi++)fileNames.push(String(el.files[fi].name||'').slice(0,128));}}
              var raw=(tag==='input'||tag==='textarea'||tag==='select')&&type!=='password'?el.value:(el.getAttribute&&el.getAttribute('aria-label'))||el.innerText||el.textContent||'';
              var txt=String(raw||'').replace(/\s+/g,' ').trim();if(txt.length>200)txt=txt.slice(0,200);
              var role=(el.getAttribute&&el.getAttribute('role'))|| (tag==='a'?'link':tag==='button'?'button':tag==='textarea'||tag==='input'?'textbox':'generic');
              var candidate={{handle:handle(el),role:String(role),text:txt,box:r,tag:tag||null,id:el.id?String(el.id).slice(0,256):null,name:el.getAttribute&&el.getAttribute('name')?String(el.getAttribute('name')).slice(0,256):null,
                href:tag==='a'&&el.href?String(el.href).slice(0,2048):null,native_control:(tag==='select'||type==='file'||type==='date'||type==='time'||type==='color')?type:null,
                visible:true,enabled:enabled(el),editable:editable(el),receives_events:!!hit&&(hit===el||el.contains(hit)),is_stable:true,
                in_viewport:r.x>=0&&r.y>=0&&r.x+r.width<=v.width&&r.y+r.height<=v.height,
                is_clipped:r.x<0||r.y<0||r.x+r.width>v.width||r.y+r.height>v.height,value_length:valueLength,
                file_count:fileCount,file_names:fileNames}};
              var size=JSON.stringify(candidate).length+1;if(bytes+size>262000){{truncated=true;break;}}bytes+=size;out.push(candidate);
            }}
            if(typeof w.__crabRustMutationGen!=='number'){{w.__crabRustMutationGen=0;try{{new MutationObserver(function(){{w.__crabRustMutationGen++;}}).observe(doc,{{childList:true,characterData:true,subtree:true}});}}catch(e){{}}}}
            console.log('{HANDLES_SENTINEL}{nonce}:'+JSON.stringify({{elements:out,is_truncated:truncated,mutation_gen:w.__crabRustMutationGen,viewport:v}}));
          }}catch(e){{}}
        }})();"#,
        selector = selector,
        max_handles = max_handles,
        nonce = nonce,
    )
}

pub(crate) fn resolve_handle_script(nonce: &str, handle: &str) -> String {
    let handle = serde_json::to_string(handle).expect("handle serialization is infallible");
    format!(
        r#"(function(){{try{{var doc=document,w=window,reg=w.__crabRustHandles,wanted={handle};
          if(!reg||reg.doc!==doc){{console.log('{BOX_SENTINEL}{nonce}:'+JSON.stringify({{found:false}}));return;}}
          var el=reg.byHandle.get(wanted);if(!el||!el.isConnected||el.ownerDocument!==doc){{console.log('{BOX_SENTINEL}{nonce}:'+JSON.stringify({{found:false}}));return;}}
          var before=el.getBoundingClientRect();var visible=function(){{for(var n=el;n&&n.nodeType===1;n=n.parentElement){{var s=getComputedStyle(n);if(s.display==='none'||s.visibility==='hidden'||parseFloat(s.opacity||'1')<=0)return false;}}return true;}};
          var enabled=!el.disabled&&!(el.matches&&el.matches(':disabled'))&&!(el.closest&&el.closest('[inert],[aria-disabled="true"]'));
          var tag=String(el.tagName||'').toLowerCase(),type=String(el.type||'').toLowerCase();
          var valueLength=0;
          if(tag==='input'||tag==='textarea')valueLength=String(el.value||'').length;
          else if(el.isContentEditable)valueLength=String(el.textContent||'').length;
          var editable=enabled&&!el.readOnly&&((tag==='textarea')||(tag==='input'&&['text','search','email','password','tel','url','number'].indexOf(type||'text')>=0)||el.isContentEditable);
          var x=before.left+before.width/2,y=before.top+before.height/2,hit=document.elementFromPoint(x,y);
          var stable=(a,b)=>Math.abs(a.left-b.left)<0.5&&Math.abs(a.top-b.top)<0.5&&Math.abs(a.width-b.width)<0.5&&Math.abs(a.height-b.height)<0.5;
          setTimeout(function(){{try{{if(!el.isConnected||el.ownerDocument!==doc){{console.log('{BOX_SENTINEL}{nonce}:'+JSON.stringify({{found:false}}));return;}}
            var after=el.getBoundingClientRect(),inView=x>=0&&y>=0&&x<innerWidth&&y<innerHeight;
            var role=(el.getAttribute&&el.getAttribute('role'))||(tag==='a'?'link':tag==='button'?'button':tag==='input'||tag==='textarea'?'textbox':'generic');
            var native=(tag==='select'||type==='file'||type==='date'||type==='time'||type==='color')?type:null;
          var value=(tag==='input'||tag==='textarea'||tag==='select')&&type!=='password'?el.value:(el.getAttribute&&el.getAttribute('aria-label'))||el.innerText||el.textContent||'';
          var text=String(value||'').replace(/\s+/g,' ').trim().slice(0,200);
          var result={{found:true,handle:wanted,role:String(role),text:text,tag:tag||null,id:el.id||null,
            name:el.getAttribute&&el.getAttribute('name')||null,href:tag==='a'&&el.href?String(el.href).slice(0,2048):null,
            box:{{x:after.left,y:after.top,width:after.width,height:after.height}},
              visible:visible(),enabled:enabled,editable:editable,receives_events:!!hit&&(hit===el||el.contains(hit)),is_stable:stable(before,after),
              in_viewport:inView,is_clipped:after.left<0||after.top<0||after.right>innerWidth||after.bottom>innerHeight,native_control:native,
              value_length:valueLength,mutation_gen:w.__crabRustMutationGen||0}};
            console.log('{BOX_SENTINEL}{nonce}:'+JSON.stringify(result));
          }}catch(e){{}}}},50);
        }}catch(e){{}}}})();"#,
        handle = handle,
        nonce = nonce,
    )
}

pub(crate) fn focus_handle_script(nonce: &str, handle: &str) -> String {
    let handle = serde_json::to_string(handle).expect("handle serialization is infallible");
    format!(
        r#"(function(){{try{{var doc=document,w=window,reg=w.__crabRustHandles,wanted={handle};
          function report(slot){{console.log('{FOCUS_SENTINEL}{nonce}:'+JSON.stringify(slot));}}
          if(!reg||reg.doc!==doc){{report({{found:false}});return;}}
          var el=reg.byHandle.get(wanted);if(!el||!el.isConnected||el.ownerDocument!==doc){{report({{found:false}});return;}}
          try{{el.focus({{preventScroll:true}});}}catch(e){{}}
          report({{found:true,focused:doc.activeElement===el}});
        }}catch(e){{}}}})();"#,
        handle = handle,
        nonce = nonce,
    )
}

pub(crate) fn parse_focus_report(message: &str, nonce: &str) -> Option<bool> {
    let prefix = format!("{FOCUS_SENTINEL}{nonce}:");
    parse_json_report(message, &prefix).and_then(|value| value.get("focused")?.as_bool())
}

pub(crate) fn dom_outline_script(nonce: &str, max_nodes: usize) -> String {
    format!(
        r#"(function(){{
          try {{
            var considered = 0;
            var truncated = false;
            var nodes = [];
            function viewportRect() {{
              var root = document.documentElement;
              var width = root ? root.clientWidth : 0;
              var height = root ? root.clientHeight : 0;
              if (!(width > 0)) width = window.innerWidth || 0;
              if (!(height > 0)) height = window.innerHeight || 0;
              return {{ x: 0, y: 0, width: width, height: height }};
            }}
            function viewportFit(box, viewport) {{
              var inside = box.x >= 0 && box.y >= 0
                && box.x + box.width <= viewport.width
                && box.y + box.height <= viewport.height;
              return {{ inViewport: inside, isClipped: !inside }};
            }}
            var viewport = viewportRect();
            function take() {{
              if (considered >= {max_nodes}) {{ truncated = true; return false; }}
              considered++;
              return true;
            }}
            function ownText(el) {{
              var s = '';
              for (var n = el.firstChild; n; n = n.nextSibling) {{
                if (n.nodeType === 3) s += n.nodeValue;
              }}
              return String(s).replace(/\s+/g, ' ').trim().slice(0, 80);
            }}
            function walk(el, depth) {{
              if (!take()) return;
              var r = el.getBoundingClientRect();
              var fit = viewportFit({{ x: r.left, y: r.top, width: r.width, height: r.height }}, viewport);
              nodes.push({{
                depth: depth,
                tag: String(el.tagName || '').toLowerCase(),
                id: el.id ? String(el.id) : null,
                classes: el.getAttribute('class') || null,
                role: el.getAttribute('role') || null,
                label: el.getAttribute('aria-label') || el.getAttribute('title') || null,
                text: ownText(el) || null,
                x: r.x, y: r.y, width: r.width, height: r.height,
                in_viewport: fit.inViewport, is_clipped: fit.isClipped
              }});
              var kids = el.children;
              for (var i = 0; i < kids.length; i++) {{
                if (considered >= {max_nodes}) {{ truncated = true; break; }}
                walk(kids[i], depth + 1);
              }}
            }}
            if (document.body) walk(document.body, 0);
            var report = {{
              title: String(document.title || ''),
              lang: document.documentElement && document.documentElement.lang
                ? String(document.documentElement.lang) : null,
              url: String(location.href),
              headings: [],
              links: [],
              outline: nodes,
              viewport: viewport,
              node_count: considered,
              is_truncated: truncated
            }};
            console.log('{DOM_OUTLINE_SENTINEL}{nonce}:' + JSON.stringify(report));
          }} catch (e) {{}}
        }})();"#,
        max_nodes = max_nodes,
        nonce = nonce,
    )
}

pub(crate) fn action_snapshot_script(nonce: &str) -> String {
    format!(
        r#"(function(){{try{{var doc=document,w=window,reg=w.__crabRustHandles;
          if(!reg||reg.doc!==doc){{var gen=(w.crypto&&w.crypto.randomUUID)?w.crypto.randomUUID().replace(/-/g,''):
            Date.now().toString(36)+Math.random().toString(36).slice(2);
            reg={{doc:doc,prefix:'eh_'+gen+'_',next:1,byElement:new WeakMap(),byHandle:new Map()}};
            w.__crabRustHandles=reg;}}
          function handle(el){{var h=reg.byElement.get(el);if(h)return h;h=reg.prefix+reg.next++;
            reg.byElement.set(el,h);reg.byHandle.set(h,el);return h;}}
          function visible(el){{if(!el.isConnected)return false;var r=el.getBoundingClientRect();
            if(r.width<=0||r.height<=0)return false;for(var n=el;n&&n.nodeType===1;n=n.parentElement){{
              var s=getComputedStyle(n);if(s.display==='none'||s.visibility==='hidden'||parseFloat(s.opacity||'1')<=0)return false;}}
            return true;}}
          var selector='a[href],button,input:not([type=hidden]),select,textarea,[contenteditable]:not([contenteditable=false]),[role="button"],[role="link"],[role="textbox"],[role="checkbox"],[role="radio"],[role="combobox"],[role="switch"],[role="option"],[role="menuitem"]';
          var nodes=doc.querySelectorAll(selector),out=[],truncated=nodes.length>1000;
          for(var i=0;i<nodes.length&&out.length<1000;i++){{var el=nodes[i];if(!visible(el))continue;
            var tag=String(el.tagName||'').toLowerCase();if(tag==='input'&&String(el.type).toLowerCase()==='hidden')continue;
            var role=(el.getAttribute&&el.getAttribute('role'))||(tag==='a'?'link':tag==='button'?'button':tag==='textarea'||tag==='input'?'textbox':'generic');
            var name=(el.getAttribute&&el.getAttribute('aria-label'))||(el.getAttribute&&el.getAttribute('title'))||
              ((tag==='input'||tag==='textarea'||tag==='select')?(el.getAttribute&&el.getAttribute('name'))||el.id:el.innerText||el.textContent||el.id)||'';
            name=String(name).replace(/\s+/g,' ').trim().slice(0,120);
            out.push({{handle:handle(el),role:String(role).slice(0,80),name:name}});
          }}
          console.log('{DIFF_SENTINEL}{nonce}:'+JSON.stringify({{url:String(location.href),title:String(doc.title||''),elements:out,is_truncated:truncated}}));
        }}catch(e){{}}}})();"#,
        nonce = nonce,
    )
}

pub(crate) fn select_option_script(
    nonce: &str,
    target: &SelectOptionTarget,
    choice: &SelectOptionChoice,
) -> String {
    let locate = match target {
        SelectOptionTarget::Selector(selector) => {
            let selector = serde_json::to_string(selector).expect("selector JSON serializes");
            format!(
                "var matches=doc.querySelectorAll({selector}); if(matches.length!==1){{report({{status:matches.length?'ambiguous_element':'no_such_element',count:matches.length}});return;}} var el=matches[0];"
            )
        }
        SelectOptionTarget::Handle(handle) => {
            let handle = serde_json::to_string(handle).expect("handle JSON serializes");
            format!(
                "var reg=w.__crabRustHandles, el=reg&&reg.doc===doc?reg.byHandle.get({handle}):null; if(!el||!el.isConnected||el.ownerDocument!==doc){{report({{status:'no_such_element'}});return;}}"
            )
        }
    };
    let (wanted, by_label) = match choice {
        SelectOptionChoice::Label(label) => (
            serde_json::to_string(label).expect("label JSON serializes"),
            "true",
        ),
        SelectOptionChoice::Value(value) => (
            serde_json::to_string(value).expect("value JSON serializes"),
            "false",
        ),
    };
    format!(
        r#"(function(){{
          function report(slot) {{
            slot.events=slot.events||[]; slot.verified=!!slot.verified;
            slot.is_truncated=!!slot.is_truncated;
            ['value','label'].forEach(function(key) {{
              if(slot[key]===undefined||slot[key]===null)return;
              var chars=Array.from(String(slot[key]));
              if(chars.length>1024){{slot.is_truncated=true;slot[key]=chars.slice(0,1024).join('');}}
            }});
            console.log('{SELECT_OPTION_SENTINEL}{nonce}:'+JSON.stringify(slot));
          }}
          try {{
            var doc=document,w=window;
            {locate}
            if(String(el.tagName).toLowerCase()!=='select'){{report({{status:'refused',reason:'not a native select'}});return;}}
            if(el.disabled||(el.matches&&el.matches(':disabled'))){{report({{status:'refused',reason:'select is disabled'}});return;}}
            var normalize=function(s){{return String(s).replace(/\s+/g,' ').trim();}};
            var wanted={wanted},byLabel={by_label};
            if(byLabel)wanted=normalize(wanted);
            var matches=[];
            for(var i=0;i<el.options.length;i++){{
              var option=el.options[i];
              if((byLabel?normalize(option.label):String(option.value))===wanted)matches.push({{option:option,index:i}});
            }}
            if(matches.length!==1){{report({{status:matches.length?'ambiguous_option':'no_such_option',count:matches.length}});return;}}
            var target=matches[0],option=target.option,group=option.parentElement;
            if(option.disabled||(group&&String(group.tagName).toLowerCase()==='optgroup'&&group.disabled)){{
              report({{status:'refused',reason:'option or option group is disabled'}});return;
            }}
            var slot={{status:'selected',value:String(option.value),label:normalize(option.label),index:target.index,events:[]}};
            for(var j=0;j<el.options.length;j++)el.options[j].selected=j===target.index;
            el.dispatchEvent(new Event('input',{{bubbles:true,composed:true}}));slot.events.push('input');
            el.dispatchEvent(new Event('change',{{bubbles:true,composed:true}}));slot.events.push('change');
            var selected=Array.prototype.filter.call(el.options,function(o){{return o.selected;}});
            slot.verified=el.isConnected!==false&&selected.length===1&&selected[0]===option;
            if(!slot.verified)slot.reason='the page changed the selection after input/change';
            report(slot);
          }}catch(e){{report({{status:'refused',reason:'invalid selector or select operation failed'}});}}
        }})();"#,
        nonce = nonce,
        locate = locate,
        wanted = wanted,
        by_label = by_label,
    )
}

pub(crate) fn scroll_point_script(nonce: &str) -> String {
    format!(
        r#"(function(){{try{{
          var doc=document,root=doc.documentElement,width=root?root.clientWidth:0,height=root?root.clientHeight:0;
          if(!(width>0))width=innerWidth||0;if(!(height>0))height=innerHeight||0;
          var x=width/2,y=height/2,active=doc.activeElement;
          if(active&&active!==doc.body&&active!==root){{
            var r=active.getBoundingClientRect();
            if(r.width>0&&r.height>0){{x=Math.min(Math.max(r.left+r.width/2,0),Math.max(0,width-1));y=Math.min(Math.max(r.top+r.height/2,0),Math.max(0,height-1));}}
          }}
          console.log('{SCROLL_SENTINEL}{nonce}:'+JSON.stringify({{kind:'point',x:x,y:y}}));
        }}catch(e){{}}}})();"#,
        nonce = nonce,
    )
}

pub(crate) fn scroll_position_script(nonce: &str) -> String {
    format!(
        r#"(function(){{try{{
          var doc=document,root=doc.documentElement,width=root?root.clientWidth:0,height=root?root.clientHeight:0;
          if(!(width>0))width=innerWidth||0;if(!(height>0))height=innerHeight||0;
          console.log('{SCROLL_SENTINEL}{nonce}:'+JSON.stringify({{
            kind:'position',x:Number(window.scrollX||window.pageXOffset||0),y:Number(window.scrollY||window.pageYOffset||0),
            scroll_width:root?Number(root.scrollWidth||0):0,scroll_height:root?Number(root.scrollHeight||0):0,
            viewport_width:width,viewport_height:height
          }}));
        }}catch(e){{}}}})();"#,
        nonce = nonce,
    )
}

pub(crate) fn scroll_into_view_script(nonce: &str, handle: &str) -> String {
    let handle = serde_json::to_string(handle).expect("handle serialization is infallible");
    format!(
        r#"(function(){{try{{var doc=document,w=window,reg=w.__crabRustHandles,wanted={handle};
          function report(slot){{console.log('{SCROLL_INTO_VIEW_SENTINEL}{nonce}:'+JSON.stringify(slot));}}
          if(!reg||reg.doc!==doc){{report({{found:false}});return;}}
          var el=reg.byHandle.get(wanted);
          if(!el||!el.isConnected||el.ownerDocument!==doc){{report({{found:false}});return;}}
          try{{el.scrollIntoView({{block:'center',inline:'center',behavior:'instant'}});}}catch(e){{try{{el.scrollIntoView();}}catch(_e){{}}}}
          setTimeout(function(){{try{{
            if(!el.isConnected||el.ownerDocument!==doc){{report({{found:false}});return;}}
            var r=el.getBoundingClientRect(),tag=String(el.tagName||'').toLowerCase();
            var role=(el.getAttribute&&el.getAttribute('role'))||(tag==='a'?'link':tag==='button'?'button':tag==='input'||tag==='textarea'?'textbox':'generic');
            var x=r.left+r.width/2,y=r.top+r.height/2;
            var root=doc.documentElement,width=root?root.clientWidth:0,height=root?root.clientHeight:0;
            if(!(width>0))width=innerWidth||0;if(!(height>0))height=innerHeight||0;
            report({{found:true,role:String(role),
              in_viewport:x>=0&&y>=0&&x<innerWidth&&y<innerHeight,
              box:{{x:r.left,y:r.top,width:r.width,height:r.height}},
              scroll:{{x:Number(window.scrollX||window.pageXOffset||0),y:Number(window.scrollY||window.pageYOffset||0),
                scroll_width:root?Number(root.scrollWidth||0):0,scroll_height:root?Number(root.scrollHeight||0):0,
                viewport_width:width,viewport_height:height}}}});
          }}catch(e){{}}}},60);
        }}catch(e){{}}}})();"#,
        handle = handle,
        nonce = nonce,
    )
}

pub(crate) fn parse_scroll_into_view_report(
    message: &str,
    nonce: &str,
) -> Option<ParsedScrollIntoView> {
    let prefix = format!("{SCROLL_INTO_VIEW_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    let found = value.get("found")?.as_bool()?;
    if !found {
        return Some(ParsedScrollIntoView {
            found: false,
            box_css: Rect::default(),
            in_viewport: false,
            scroll: ScrollPosition {
                x: 0.0,
                y: 0.0,
                scroll_width: 0.0,
                scroll_height: 0.0,
                viewport_width: 0.0,
                viewport_height: 0.0,
            },
        });
    }
    let scroll = value.get("scroll")?;
    Some(ParsedScrollIntoView {
        found: true,
        box_css: parse_rect(value.get("box")?)?,
        in_viewport: value.get("in_viewport")?.as_bool()?,
        scroll: ScrollPosition {
            x: scroll.get("x")?.as_f64()?,
            y: scroll.get("y")?.as_f64()?,
            scroll_width: scroll.get("scroll_width")?.as_f64()?,
            scroll_height: scroll.get("scroll_height")?.as_f64()?,
            viewport_width: scroll.get("viewport_width")?.as_f64()?,
            viewport_height: scroll.get("viewport_height")?.as_f64()?,
        },
    })
}

pub(crate) fn screenshot_metrics_script(nonce: &str) -> String {
    format!(
        r#"(function(){{try{{var d=document.documentElement;
          console.log('{SCREENSHOT_METRICS_SENTINEL}{nonce}:'+JSON.stringify({{
            inner_width:Number(innerWidth||0),inner_height:Number(innerHeight||0),
            device_pixel_ratio:Number(devicePixelRatio||1),
            scroll_width:d?Number(d.scrollWidth||0):0,scroll_height:d?Number(d.scrollHeight||0):0
          }}));
        }}catch(e){{}}}})();"#,
        nonce = nonce,
    )
}

pub(crate) fn parse_screenshot_metrics(message: &str, nonce: &str) -> Option<ScreenshotMetrics> {
    let prefix = format!("{SCREENSHOT_METRICS_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    let metrics = ScreenshotMetrics {
        inner_width: value.get("inner_width")?.as_f64()?,
        inner_height: value.get("inner_height")?.as_f64()?,
        device_pixel_ratio: value.get("device_pixel_ratio")?.as_f64()?,
        scroll_width: value.get("scroll_width")?.as_f64()?,
        scroll_height: value.get("scroll_height")?.as_f64()?,
    };
    (metrics.inner_width > 0.0
        && metrics.inner_height > 0.0
        && metrics.device_pixel_ratio.is_finite()
        && metrics.device_pixel_ratio > 0.0)
        .then_some(metrics)
}

pub(crate) fn parse_handles_report(message: &str, nonce: &str) -> Option<ParsedHandles> {
    let prefix = format!("{HANDLES_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    if value
        .get("invalid_selector")
        .and_then(serde_json::Value::as_bool)
        == Some(true)
    {
        return Some(ParsedHandles {
            elements: Vec::new(),
            is_truncated: false,
            invalid_selector: true,
            mutation_gen: 0,
            viewport_css: Rect::default(),
        });
    }
    let rows = value.get("elements")?.as_array()?;
    let mut elements = Vec::with_capacity(rows.len().min(MAX_ELEMENT_HANDLES));
    for row in rows.iter().take(MAX_ELEMENT_HANDLES) {
        elements.push(parse_element(row)?);
    }
    Some(ParsedHandles {
        elements,
        is_truncated: value.get("is_truncated")?.as_bool()? || rows.len() > MAX_ELEMENT_HANDLES,
        invalid_selector: false,
        mutation_gen: value.get("mutation_gen")?.as_u64()?,
        viewport_css: parse_rect(value.get("viewport")?)?,
    })
}

pub(crate) fn parse_box_report(message: &str, nonce: &str) -> Option<ParsedBox> {
    let prefix = format!("{BOX_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    let found = value.get("found")?.as_bool()?;
    let element = if found {
        Some(parse_element(&value)?)
    } else {
        None
    };
    Some(ParsedBox { element })
}

pub(crate) fn parse_action_snapshot_report(
    message: &str,
    nonce: &str,
) -> Option<ParsedActionSnapshot> {
    let prefix = format!("{DIFF_SENTINEL}{nonce}:");
    let value = parse_value(message, &prefix)?;
    let rows = value.get("elements")?.as_array()?;
    let elements = rows
        .iter()
        .take(MAX_ELEMENT_HANDLES)
        .map(|row| {
            Some(PageActionDiffEntry {
                handle: capped(row.get("handle")?.as_str()?, 128),
                role: capped(row.get("role")?.as_str()?, 80),
                name: capped(row.get("name")?.as_str()?, 120),
            })
        })
        .collect::<Option<Vec<_>>>()?;
    Some(ParsedActionSnapshot {
        url: capped(value.get("url")?.as_str()?, 2048),
        title: capped(value.get("title")?.as_str()?, 512),
        elements,
        is_truncated: value.get("is_truncated")?.as_bool()? || rows.len() > MAX_ELEMENT_HANDLES,
    })
}

pub(crate) fn parse_dom_outline_report(
    message: &str,
    nonce: &str,
    max_nodes: usize,
    browser: BrowserId,
    document_version: u64,
) -> Option<DomOutlineResult> {
    let prefix = format!("{DOM_OUTLINE_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    let rows = value.get("outline")?.as_array()?;
    let node_count = value.get("node_count")?.as_u64()? as usize;
    if node_count > max_nodes || node_count != rows.len() {
        return None;
    }
    if !value.get("headings")?.as_array()?.is_empty() || !value.get("links")?.as_array()?.is_empty()
    {
        return None;
    }
    let outline = rows
        .iter()
        .map(|row| {
            Some(DomOutlineNode {
                depth: row.get("depth")?.as_u64()? as usize,
                tag: row.get("tag")?.as_str()?.to_owned(),
                id: dom_outline_optional_string(row, "id")?,
                classes: dom_outline_optional_string(row, "classes")?,
                role: dom_outline_optional_string(row, "role")?,
                label: dom_outline_optional_string(row, "label")?,
                text: dom_outline_optional_string(row, "text")?,
                box_css: parse_rect(row)?,
                in_viewport: row.get("in_viewport")?.as_bool()?,
                is_clipped: row.get("is_clipped")?.as_bool()?,
            })
        })
        .collect::<Option<Vec<_>>>()?;
    let viewport = parse_rect(value.get("viewport")?)?;
    Some(DomOutlineResult {
        browser,
        document_version,
        title: value.get("title")?.as_str()?.to_owned(),
        lang: dom_outline_optional_string(&value, "lang")?,
        url: dom_outline_optional_string(&value, "url")?,
        outline,
        viewport_css: viewport,
        node_count,
        is_truncated: value.get("is_truncated")?.as_bool()?,
    })
}

pub(crate) fn parse_select_option_report(message: &str, nonce: &str) -> Option<SelectOptionReport> {
    let prefix = format!("{SELECT_OPTION_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    let events = value
        .get("events")?
        .as_array()?
        .iter()
        .map(serde_json::Value::as_str)
        .collect::<Option<Vec<_>>>()?
        .into_iter()
        .map(str::to_owned)
        .collect();
    Some(SelectOptionReport {
        status: value.get("status")?.as_str()?.to_owned(),
        value: dom_outline_optional_string(&value, "value")?,
        label: dom_outline_optional_string(&value, "label")?,
        index: value
            .get("index")
            .and_then(serde_json::Value::as_u64)
            .map(|v| v as usize),
        count: value
            .get("count")
            .and_then(serde_json::Value::as_u64)
            .map(|v| v as usize),
        events,
        verified: value.get("verified")?.as_bool()?,
        reason: dom_outline_optional_string(&value, "reason")?,
        is_truncated: value
            .get("is_truncated")
            .and_then(serde_json::Value::as_bool)
            .unwrap_or(false),
    })
}

pub(crate) fn parse_scroll_report(message: &str, nonce: &str) -> Option<ScrollConsoleReport> {
    let prefix = format!("{SCROLL_SENTINEL}{nonce}:");
    let value = parse_json_report(message, &prefix)?;
    match value.get("kind")?.as_str()? {
        "point" => Some(ScrollConsoleReport::Point {
            x: value.get("x")?.as_f64()?,
            y: value.get("y")?.as_f64()?,
        }),
        "position" => Some(ScrollConsoleReport::Position(ScrollPosition {
            x: value.get("x")?.as_f64()?,
            y: value.get("y")?.as_f64()?,
            scroll_width: value.get("scroll_width")?.as_f64()?,
            scroll_height: value.get("scroll_height")?.as_f64()?,
            viewport_width: value.get("viewport_width")?.as_f64()?,
            viewport_height: value.get("viewport_height")?.as_f64()?,
        })),
        _ => None,
    }
}

fn dom_outline_optional_string(value: &serde_json::Value, key: &str) -> Option<Option<String>> {
    match value.get(key) {
        None | Some(serde_json::Value::Null) => Some(None),
        Some(serde_json::Value::String(value)) => Some(Some(value.clone())),
        _ => None,
    }
}

pub(crate) fn compare_action_snapshots(
    before: ParsedActionSnapshot,
    after: ParsedActionSnapshot,
    settled_ms: u64,
) -> PageActionDiff {
    let before_by_handle = before
        .elements
        .iter()
        .map(|entry| (entry.handle.as_str(), entry))
        .collect::<HashMap<_, _>>();
    let after_by_handle = after
        .elements
        .iter()
        .map(|entry| (entry.handle.as_str(), entry))
        .collect::<HashMap<_, _>>();
    let added = after
        .elements
        .iter()
        .filter(|entry| !before_by_handle.contains_key(entry.handle.as_str()))
        .cloned()
        .collect::<Vec<_>>();
    let removed = before
        .elements
        .iter()
        .filter(|entry| !after_by_handle.contains_key(entry.handle.as_str()))
        .cloned()
        .collect::<Vec<_>>();
    PageActionDiff {
        url_changed: before.url != after.url,
        title_changed: before.title != after.title,
        document_changed: false,
        added_count: added.len(),
        removed_count: removed.len(),
        is_truncated: before.is_truncated
            || after.is_truncated
            || added.len() > 20
            || removed.len() > 20,
        added: added.into_iter().take(20).collect(),
        removed: removed.into_iter().take(20).collect(),
        settled_ms,
    }
}

fn parse_json_report(message: &str, prefix: &str) -> Option<serde_json::Value> {
    parse_value(message, prefix)
}

fn parse_value(message: &str, prefix: &str) -> Option<serde_json::Value> {
    let body = message.strip_prefix(prefix)?;
    if body.len() > MAX_REPORT_BYTES {
        return None;
    }
    serde_json::from_str(body).ok()
}

fn parse_rect(value: &serde_json::Value) -> Option<Rect> {
    let rect = Rect {
        x: value.get("x")?.as_f64()?,
        y: value.get("y")?.as_f64()?,
        width: value.get("width")?.as_f64()?,
        height: value.get("height")?.as_f64()?,
    };
    (rect.x.is_finite() && rect.y.is_finite() && rect.width.is_finite() && rect.height.is_finite())
        .then_some(rect)
}

fn optional_string(value: &serde_json::Value, key: &str, max: usize) -> Option<Option<String>> {
    match value.get(key) {
        None | Some(serde_json::Value::Null) => Some(None),
        Some(serde_json::Value::String(value)) => Some(Some(capped(value, max))),
        _ => None,
    }
}

fn parse_element(value: &serde_json::Value) -> Option<ElementHandle> {
    let handle = value.get("handle")?.as_str()?;
    if !valid_handle(handle) {
        return None;
    }
    Some(ElementHandle {
        handle: handle.to_owned(),
        role: capped(value.get("role")?.as_str()?, 80),
        text: capped(value.get("text")?.as_str()?, 200),
        box_css: parse_rect(value.get("box")?)?,
        tag: optional_string(value, "tag", 64)?,
        id: optional_string(value, "id", 256)?,
        name: optional_string(value, "name", 256)?,
        href: optional_string(value, "href", 2048)?,
        native_control: optional_string(value, "native_control", 64)?,
        visible: value.get("visible")?.as_bool()?,
        enabled: value.get("enabled")?.as_bool()?,
        editable: value.get("editable")?.as_bool()?,
        receives_events: value.get("receives_events")?.as_bool()?,
        is_stable: value.get("is_stable")?.as_bool()?,
        in_viewport: value.get("in_viewport")?.as_bool()?,
        is_clipped: value.get("is_clipped")?.as_bool()?,
        value_length: value
            .get("value_length")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0)
            .min(1_000_000) as usize,
        file_count: value
            .get("file_count")
            .and_then(serde_json::Value::as_u64)
            .unwrap_or(0)
            .min(10_000) as usize,
        file_names: value
            .get("file_names")
            .and_then(serde_json::Value::as_array)
            .map(|names| {
                names
                    .iter()
                    .take(MAX_FILE_NAMES)
                    .filter_map(serde_json::Value::as_str)
                    .map(|name| capped(name, MAX_FILE_NAME_BYTES))
                    .collect()
            })
            .unwrap_or_default(),
    })
}

fn capped(value: &str, max: usize) -> String {
    value.chars().take(max).collect()
}

#[derive(Clone, Debug)]
pub(crate) struct ParsedHandles {
    pub elements: Vec<ElementHandle>,
    pub is_truncated: bool,
    pub invalid_selector: bool,
    pub mutation_gen: u64,
    pub viewport_css: Rect,
}

#[derive(Clone, Debug)]
pub(crate) struct ParsedBox {
    pub element: Option<ElementHandle>,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct ParsedScrollIntoView {
    pub found: bool,
    pub box_css: Rect,
    pub in_viewport: bool,
    pub scroll: ScrollPosition,
}

#[derive(Clone, Debug)]
pub(crate) struct ParsedActionSnapshot {
    pub url: String,
    pub title: String,
    pub elements: Vec<PageActionDiffEntry>,
    pub is_truncated: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bounds_handles_requests_and_actions() {
        let request = ElementHandlesRequest {
            browser: BrowserId(1),
            expected_document_version: 2,
            max_handles: 20,
            scope_selector: Some("input[name='q']".into()),
            timeout: Duration::from_secs(2),
        };
        assert!(validate_handles_request(&request));
        let action = PageActionRequest {
            browser: BrowserId(1),
            expected_document_version: 2,
            timeout: Duration::from_secs(2),
            include_diff: false,
            action: PageAction::Fill {
                handle: "eh_abcd_1".into(),
                text: "café 🦀".into(),
            },
        };
        assert!(validate_action_request(&action));
        let mut unsafe_action = action;
        unsafe_action.action = PageAction::Fill {
            handle: "eh_1';alert(1)//".into(),
            text: "x".into(),
        };
        assert!(!validate_action_request(&unsafe_action));
    }

    #[test]
    fn scripts_are_fixed_and_escape_untrusted_scope_and_handle() {
        let scope = "input[name=\"q\\\"]'];alert(1)//";
        let script = handles_script("n1", 12, Some(scope));
        assert!(script.contains("__crab_element_handles__n1:"));
        assert!(!script.contains(scope));
        let handle = "eh_x_1\";alert(1)//";
        let action = resolve_handle_script("n2", handle);
        let expected = format!("wanted={}", serde_json::to_string(handle).unwrap());
        assert!(
            action.contains(&expected),
            "handle must enter the script as a JSON string"
        );
        assert!(
            !action.contains(&format!("wanted={handle}")),
            "handle must never be interpolated bare"
        );

        assert!(action.contains("setTimeout"));
        assert!(action.contains("elementFromPoint"));
    }

    #[test]
    fn report_is_correlated_and_bounded() {
        let body = r#"{"elements":[],"is_truncated":false,"mutation_gen":3,"viewport":{"x":0,"y":0,"width":100,"height":200}}"#;
        let message = format!("{HANDLES_SENTINEL}right:{body}");
        assert!(parse_handles_report(&message, "wrong").is_none());
        assert!(parse_handles_report(&format!("{HANDLES_SENTINEL}n:{body}"), "n").is_some());
        assert!(parse_json_report(
            &format!("{HANDLES_SENTINEL}n:{}", "x".repeat(MAX_REPORT_BYTES + 1)),
            &format!("{HANDLES_SENTINEL}n:")
        )
        .is_none());
    }

    #[test]
    fn handle_reports_keep_the_field_utf16_value_length() {
        let element = |length: &str| {
            format!(
                r#"{{"handle":"eh_a_1","role":"textbox","text":"Ada","box":{{"x":0,"y":0,"width":10,"height":10}},"tag":"input","id":"name","name":"name","href":null,"native_control":null,"visible":true,"enabled":true,"editable":true,"receives_events":true,"is_stable":true,"in_viewport":true,"is_clipped":false{length}}}"#
            )
        };
        let body = |length: &str| {
            format!(
                r#"{{"elements":[{}],"is_truncated":false,"mutation_gen":0,"viewport":{{"x":0,"y":0,"width":100,"height":100}}}}"#,
                element(length)
            )
        };
        let report = parse_handles_report(
            &format!("{HANDLES_SENTINEL}n:{}", body(r#","value_length":12"#)),
            "n",
        )
        .unwrap();
        assert_eq!(report.elements[0].value_length, 12);

        // An older report without the field is still a valid handle.
        let report =
            parse_handles_report(&format!("{HANDLES_SENTINEL}n:{}", body("")), "n").unwrap();
        assert_eq!(report.elements[0].value_length, 0);
    }

    #[test]
    fn handle_reports_expose_bounded_file_names_only() {
        let element = |files: &str| {
            format!(
                r#"{{"handle":"eh_a_1","role":"textbox","text":"","box":{{"x":0,"y":0,"width":10,"height":10}},"tag":"input","id":"upload","name":"upload","href":null,"native_control":"file","visible":true,"enabled":true,"editable":false,"receives_events":true,"is_stable":true,"in_viewport":true,"is_clipped":false,"value_length":0{files}}}"#
            )
        };
        let body = |files: &str| {
            format!(
                r#"{{"elements":[{}],"is_truncated":false,"mutation_gen":0,"viewport":{{"x":0,"y":0,"width":100,"height":100}}}}"#,
                element(files)
            )
        };
        let long = "x".repeat(MAX_FILE_NAME_BYTES + 40);
        let names = format!(r#","file_count":2,"file_names":["report.pdf","{long}"]"#);
        let report =
            parse_handles_report(&format!("{HANDLES_SENTINEL}n:{}", body(&names)), "n").unwrap();
        assert_eq!(report.elements[0].file_count, 2);
        assert_eq!(report.elements[0].file_names[0], "report.pdf");
        assert_eq!(
            report.elements[0].file_names[1].len(),
            MAX_FILE_NAME_BYTES,
            "a name is capped to the report bound"
        );

        // More than the bounded number of names is truncated by count.
        let many = (0..MAX_FILE_NAMES + 4)
            .map(|index| format!("\"f{index}.txt\""))
            .collect::<Vec<_>>()
            .join(",");
        let many = format!(
            r#","file_count":{},"file_names":[{many}]"#,
            MAX_FILE_NAMES + 4
        );
        let report =
            parse_handles_report(&format!("{HANDLES_SENTINEL}n:{}", body(&many)), "n").unwrap();
        assert_eq!(report.elements[0].file_count, MAX_FILE_NAMES + 4);
        assert_eq!(report.elements[0].file_names.len(), MAX_FILE_NAMES);

        // A report without the fields is still a valid handle.
        let report =
            parse_handles_report(&format!("{HANDLES_SENTINEL}n:{}", body("")), "n").unwrap();
        assert_eq!(report.elements[0].file_count, 0);
        assert!(report.elements[0].file_names.is_empty());

        let script = handles_script("n3", 10, Some("input[type=file]"));
        assert!(script.contains("el.files"));
        assert!(script.contains("file_names:fileNames"));
    }

    #[test]
    fn action_snapshots_produce_bounded_structural_diffs() {
        let before = parse_action_snapshot_report(
            &format!(
                "{DIFF_SENTINEL}n:{{\"url\":\"https://example.test/\",\"title\":\"Before\",\
                 \"elements\":[{{\"handle\":\"eh_a_1\",\"role\":\"button\",\"name\":\"Existing\"}}],\
                 \"is_truncated\":false}}"
            ),
            "n",
        )
        .unwrap();
        let after = parse_action_snapshot_report(
            &format!(
                "{DIFF_SENTINEL}n:{{\"url\":\"https://example.test/\",\"title\":\"After\",\
                 \"elements\":[{{\"handle\":\"eh_a_1\",\"role\":\"button\",\"name\":\"Existing\"}},\
                 {{\"handle\":\"eh_a_2\",\"role\":\"button\",\"name\":\"Added control\"}}],\
                 \"is_truncated\":false}}"
            ),
            "n",
        )
        .unwrap();
        let diff = compare_action_snapshots(before, after, 12);

        assert!(diff.title_changed);
        assert_eq!(diff.added_count, 1);
        assert_eq!(diff.added[0].name, "Added control");
        assert_eq!(diff.removed_count, 0);
        assert_eq!(diff.settled_ms, 12);
        assert!(action_snapshot_script("n").contains(&format!("{DIFF_SENTINEL}n:")));
    }

    #[test]
    fn dom_outline_report_is_nonce_correlated_and_keeps_css_geometry() {
        let browser = BrowserId(3);
        let body = r#"{"title":"Fixture","lang":"en","url":"https://example.test/","headings":[],"links":[],"outline":[{"depth":0,"tag":"body","id":null,"classes":null,"role":null,"label":null,"text":"Hello","x":0,"y":0,"width":100,"height":80,"in_viewport":true,"is_clipped":false}],"viewport":{"x":0,"y":0,"width":100,"height":80},"node_count":1,"is_truncated":false}"#;
        let message = format!("{DOM_OUTLINE_SENTINEL}n:{body}");
        let report = parse_dom_outline_report(&message, "n", 1, browser, 7).unwrap();

        assert!(parse_dom_outline_report(&message, "other", 1, browser, 7).is_none());
        assert_eq!(report.browser, browser);
        assert_eq!(report.document_version, 7);
        assert_eq!(report.title, "Fixture");
        assert_eq!(report.outline[0].text.as_deref(), Some("Hello"));
        assert_eq!(report.viewport_css.width, 100.0);
        assert!(dom_outline_script("n", 5).contains("considered >= 5"));
        assert!(dom_outline_script("n", 5).contains(&format!("{DOM_OUTLINE_SENTINEL}n:")));
    }

    #[test]
    fn select_statuses_classify_the_same_for_both_transports() {
        assert_eq!(classify_selection("selected"), SelectionOutcome::Selected);
        for status in ["no_such_element", "no_such_option"] {
            assert_eq!(
                classify_selection(status),
                SelectionOutcome::NoSuchTarget,
                "{status}"
            );
        }
        for status in ["ambiguous_element", "ambiguous_option", "refused"] {
            assert_eq!(
                classify_selection(status),
                SelectionOutcome::Refused,
                "{status}"
            );
        }
        for status in ["", "mystery", "SELECTED"] {
            assert_eq!(
                classify_selection(status),
                SelectionOutcome::Unknown,
                "{status}"
            );
        }
    }

    #[test]
    fn select_reports_carry_the_resolved_choice_and_verification() {
        let body = r#"{"status":"selected","value":"two","label":"Second","index":1,"count":3,"events":["input","change"],"verified":true,"is_truncated":false}"#;
        let report =
            parse_select_option_report(&format!("{SELECT_OPTION_SENTINEL}n:{body}"), "n").unwrap();
        assert_eq!(report.status, "selected");
        assert_eq!(report.value.as_deref(), Some("two"));
        assert_eq!(report.label.as_deref(), Some("Second"));
        assert_eq!(report.index, Some(1));
        assert_eq!(report.count, Some(3));
        assert_eq!(report.events, ["input", "change"]);
        assert!(report.verified);
        assert!(
            parse_select_option_report(&format!("{SELECT_OPTION_SENTINEL}n:{body}"), "x").is_none()
        );
    }

    #[test]
    fn scroll_into_view_reports_the_box_viewport_and_scroll_position() {
        let body = r#"{"found":true,"role":"button","in_viewport":true,"box":{"x":10.5,"y":40,"width":80,"height":24},"scroll":{"x":0,"y":320,"scroll_width":1280,"scroll_height":2400,"viewport_width":1280,"viewport_height":800}}"#;
        let report =
            parse_scroll_into_view_report(&format!("{SCROLL_INTO_VIEW_SENTINEL}n:{body}"), "n")
                .unwrap();
        assert!(report.found);
        assert!(report.in_viewport);
        assert_eq!(report.box_css.x, 10.5);
        assert_eq!(report.box_css.width, 80.0);
        assert_eq!(report.scroll.y, 320.0);
        assert_eq!(report.scroll.scroll_height, 2400.0);
        assert_eq!(report.scroll.viewport_height, 800.0);

        let missing = parse_scroll_into_view_report(
            &format!("{SCROLL_INTO_VIEW_SENTINEL}n:{{\"found\":false}}"),
            "n",
        )
        .unwrap();
        assert!(!missing.found);
        assert!(!missing.in_viewport);
    }
}
