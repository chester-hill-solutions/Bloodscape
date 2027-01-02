//! Bounded, main-frame DOM expressions for the WPE named-world adapter.
//!
//! The caller installs/evaluates these expressions in its fixed app-owned
//! content world. Handles are document-local references, never DOM indices.

const MAX_TEXT_CHARS: usize = 32 * 1024;
const MAX_HANDLES: usize = 200;

/// Top-frame, isolated-world journal. Never retain event objects, messages,
/// URLs, field values or child-frame contents. A read does not consume loss.
pub(crate) const DOCUMENT_OBSERVER: &std::ffi::CStr = cr#"(() => {
  const doc = document;
  let id, seen, recent, errors, active;
  const reset = () => {
    id = crypto.getRandomValues(new Uint32Array(4)).join('-');
    seen = errors = 0;
    recent = [];
    active = true;
  };
  reset();
  const record = event => {
    if (!active || document !== doc) return;
    if (event.type === 'error') {
      if (!event.isTrusted || event.target !== window || !(event instanceof ErrorEvent)) return;
      errors++;
    }
    if (recent.length === 16) recent.shift();
    recent.push({kind:event.type, trusted:event.isTrusted});
    seen++;
  };
  for (const kind of ['error','input','change']) addEventListener(kind, record, true);
  addEventListener('pagehide', e => {
    if (!e.isTrusted) return;
    active = false;
    recent = [];
  }, true);
  addEventListener('pageshow', e => {
    if (e.isTrusted && e.persisted) reset();
  }, true);
  Object.defineProperty(globalThis, '__crabObserve', {value: () =>
    active && document === doc && Number.isSafeInteger(seen) ?
    {scope:'main', document_id:id, child_contexts:window.length, script_errors:errors,
     seen, dropped:seen-recent.length, recent:recent.slice()} : null});
})()"#;

/// Build a bounded page-text expression. Form-control values are deliberately
/// excluded; text, title, and URL are still page-provided content.
pub(crate) fn text(limit: usize) -> String {
    let limit = limit.min(MAX_TEXT_CHARS);
    format!(
        r#"(() => {{
  const limit = {limit};
  const body = document.body;
  const raw = body ? String(body.innerText || '') : '';
  const cut = raw.charCodeAt(limit-1);
  const text = raw.slice(0, cut >= 0xd800 && cut <= 0xdbff ? limit-1 : limit);
  return {{text, title: String(document.title || '').slice(0, 512), url: String(location.href || '').slice(0, 2048),
    observation:typeof globalThis.__crabObserve === 'function' ? globalThis.__crabObserve() : null,
    truncated: raw.length > text.length}};
}})()"#
    )
}

pub(crate) const REGISTRY: &str = r#"
  const registryKey = '__crabWpeDomV1';
  let reg = window[registryKey];
  if (!reg || reg.doc !== document) {
    reg = {doc: document, byHandle: new Map(), byElement: new WeakMap()};
    window[registryKey] = reg;
  }
  if (!reg.lifecycleInstalled) {
    const invalidate = () => {
      const current = window[registryKey];
      if (current) {
        current.cancelInput?.();
        delete current.input;
        delete current.upload;
        current.byHandle.clear();
        current.byElement = new WeakMap();
      }
    };
    window.addEventListener('pagehide', event => { if (event.isTrusted) invalidate(); });
    window.addEventListener('pageshow', event => { if (event.isTrusted && event.persisted) invalidate(); });
    reg.lifecycleInstalled = true;
  }
"#;

/// Build bounded discovery of visible, actionable-ish DOM elements.
///
/// The registry is capped at 1,024 live references. Old disconnected entries
/// are pruned; when full, it is reset, making prior handles stale.
pub(crate) fn handles(limit: usize, selector: Option<&str>) -> String {
    let limit = limit.min(MAX_HANDLES);
    let selector = match selector {
        Some(selector) if selector.len() <= 8 * 1024 => {
            serde_json::to_string(selector).expect("serializing a string cannot fail")
        }
        Some(_) => return "(() => ({error: 'invalid_selector'}))()".into(),
        None => "null".into(),
    };
    format!(
        r#"(() => {{
  const max = {limit};
  const requestedSelector = {selector};
  {REGISTRY}
  for (const [key, el] of reg.byHandle) if (!el.isConnected) reg.byHandle.delete(key);
  const selector = requestedSelector === null ? 'a[href],button,input,textarea,select,[role="button"],[role="link"],[contenteditable="true"]' : requestedSelector;
  try {{ document.querySelector(selector); }} catch (_) {{ return {{error: 'invalid_selector'}}; }}
  const walker = document.createTreeWalker(document, NodeFilter.SHOW_ELEMENT);
  const elements = [];
  const scanCap = Math.min(Math.max(max * 16, 128), 4096);
  let scanned = 0, truncated = false;
  while (walker.nextNode()) {{
    const el = walker.currentNode;
    scanned++;
    if (el.matches(selector)) {{
      const style = getComputedStyle(el), rect = el.getBoundingClientRect();
      if (style.display !== 'none' && style.visibility !== 'hidden' && Number(style.opacity || 1) > 0 && rect.width > 0 && rect.height > 0) elements.push(el);
    }}
    if (elements.length >= max || scanned >= scanCap) {{
      truncated = true;
      break;
    }}
  }}
  if (reg.byHandle.size + max > 1024) {{
    reg.byHandle.clear();
    reg.byElement = new WeakMap();
  }}
  const out = [];
  for (const el of elements) {{
    if (out.length >= max) {{ truncated = true; break; }}
    const style = getComputedStyle(el), rect = el.getBoundingClientRect();
    const visible = style.display !== 'none' && style.visibility !== 'hidden' && Number(style.opacity || 1) > 0 && rect.width > 0 && rect.height > 0;
    if (!visible) continue;
    let handle = reg.byElement.get(el);
    if (!handle || !reg.byHandle.has(handle)) {{
      const bytes = new Uint32Array(4);
      try {{ crypto.getRandomValues(bytes); }} catch (_) {{ return {{error: 'secure_random_unavailable'}}; }}
      handle = 'eh_' + Array.from(bytes, n => n.toString(16).padStart(8, '0')).join('');
      if (reg.byHandle.has(handle)) return {{error: 'handle_collision'}};
      reg.byElement.set(el, handle);
      reg.byHandle.set(handle, el);
    }}
    const tag = String(el.tagName || '').toLowerCase();
    const role = el.getAttribute('role') || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : (tag === 'input' || tag === 'textarea') ? 'textbox' : tag === 'select' ? 'combobox' : 'generic');
    const r = el.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
    const hit = x >= 0 && y >= 0 && x < innerWidth && y < innerHeight ? document.elementFromPoint(x, y) : null;
    const disabled = !!el.disabled || !!(el.matches && el.matches(':disabled'));
    const valueText = /^(input|textarea|select)$/.test(tag) ? '' : String(el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 160);
    out.push({{
      handle, role: String(role).slice(0, 64), tag,
      text: valueText, id: String(el.id || '').slice(0, 128) || null,
      box: {{x: r.left, y: r.top, width: r.width, height: r.height}},
      visible: true, enabled: !disabled,
      editable: !disabled && !el.readOnly && (tag === 'textarea' || (tag === 'input' && !['hidden','password','file','checkbox','radio','submit','button','reset'].includes(String(el.type || '').toLowerCase()))),
      receives_events: !!hit && (hit === el || el.contains(hit)),
      in_viewport: x >= 0 && y >= 0 && x < innerWidth && y < innerHeight
    }});
  }}
  return {{elements: out, truncated: truncated || elements.length > out.length}};
}})()"#
    )
}

/// One registry lookup for every handle-based operation. `body` is fixed
/// adapter code; caller strings must already be serialized as JSON literals.
pub(crate) fn with_handle(handle: &str, body: &str) -> String {
    let handle = serde_json::to_string(handle).expect("serializing a string cannot fail");
    format!(
        r#"(() => {{
  const reg = window['__crabWpeDomV1'];
  if (!reg) return {{error: 'stale_handle'}};
  if (reg.doc !== document) {{
    reg.byHandle.clear();
    reg.byElement = new WeakMap();
    return {{error: 'document_changed'}};
  }}
  const el = reg.byHandle.get({handle});
  if (!el) return {{error: 'stale_handle'}};
  if (!el.isConnected || el.ownerDocument !== document) {{
    reg.byHandle.delete({handle});
    reg.byElement.delete(el);
    return {{error: 'stale_handle'}};
  }}
  {body}
}})()"#
    )
}

pub(crate) const ACTIONABLE: &str = r#"
  if (el.closest('iframe,frame,object,embed,input[type=file],input[type=password],[inert],[aria-disabled=true]')) return {error: 'not_actionable'};
  if (el.disabled || el.matches(':disabled')) return {error: 'disabled'};
  const style = getComputedStyle(el), rect = el.getBoundingClientRect();
  if (style.display === 'none' || style.visibility !== 'visible' || Number(style.opacity) <= 0 || rect.width <= 0 || rect.height <= 0) return {error: 'not_visible'};
  const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
  if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return {error: 'outside_viewport'};
  const hit = document.elementFromPoint(x, y);
  if (!hit || (hit !== el && !el.contains(hit))) return {error: 'covered'};
  if (hit.closest('iframe,frame,object,embed,input[type=file],input[type=password]')) return {error: 'not_actionable'};
"#;

// Arm before dispatch. Only an event on this node in the same document can
// confirm delivery. The host consumes the promise once; it never retries.
const OBSERVE: &str = r#"
  reg.cancelInput?.();
  reg.input = new Promise(resolve => {
    let down = false;
    const stop = seen => {
      clearTimeout(timer);
      for (const type of types) window.removeEventListener(type, observe, true);
      delete reg.cancelInput;
      // Leave capture and allow synchronous handlers to run.
      if (seen) setTimeout(() => resolve(true), 0);
      else resolve(false);
    };
    const observe = event => {
      if (!event.isTrusted) return;
      const path = event.composedPath();
      if (reg.doc !== document || !path.includes(el)) return stop(false);
      if (event.type === 'keydown' || event.type === 'keyup') {
        if (path[0] !== el || document.activeElement !== el || event.key !== expectedKey) return stop(false);
        if (event.type === 'keydown') { down = true; return; }
        return stop(down);
      }
      stop(true);
    };
    reg.cancelInput = () => stop(false);
    const timer = setTimeout(reg.cancelInput, 1500);
    for (const type of types) window.addEventListener(type, observe, {capture:true, passive:true});
  });
"#;

pub(crate) fn point(handle: &str) -> String {
    with_handle(
        handle,
        &format!("{ACTIONABLE} const types = ['click']; {OBSERVE} return {{x, y}};"),
    )
}

/// Let WebKit commit the wheel listener region before dispatch. A hidden or
/// moving document cannot authorize a later dispatch when this call times out.
pub(crate) fn wheel(dx: f64, dy: f64, offsets: &str) -> String {
    format!(
        r#"
  {REGISTRY}
  reg.cancelInput?.();
  const x = Math.floor(innerWidth/2), y = Math.floor(innerHeight/2);
  const el = document.elementFromPoint(x,y);
  const eligible = () => el && el.isConnected && el.ownerDocument === document &&
    reg.doc === document && document.visibilityState === 'visible' && document.hasFocus() &&
    document.elementFromPoint(x,y) === el &&
    !el.closest('iframe,frame,object,embed,input[type=file],input[type=password],[inert]');
  if (!eligible()) return {{error:'not_actionable'}};
  let armed = false, finished = false, arm;
  reg.input = new Promise(resolve => {{
    const stop = value => {{
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      window.removeEventListener('wheel', observe, true);
      window.removeEventListener('scroll', sample);
      delete reg.cancelInput;
      resolve(value);
    }};
    const sample = () => stop({offsets});
    const observe = event => {{
      if (!armed || !event.isTrusted) return;
      if (event.composedPath()[0] !== el) return stop('target');
      if (event.clientX !== x || event.clientY !== y) return stop('position');
      if (event.deltaMode !== 0 || Math.abs(event.deltaX - ({dx})) > 0.001 ||
          Math.abs(event.deltaY - ({dy})) > 0.001) return stop('delta');
      window.removeEventListener('wheel', observe, true);
      // Delivery is proven. Sample on the first top-level scroll; a cancelled
      // wheel or an inner scroller may leave both top-level offsets unchanged.
      // Do not wait for inertial scrolling to stop or infer its distance.
      clearTimeout(timer);
      window.addEventListener('scroll', sample, {{once:true, passive:true}});
      timer = setTimeout(sample, 600);
    }};
    reg.cancelInput = () => stop(false);
    // The native preparation deadline bounds the two frames. If the view
    // stalls, also remove this listener even after the native call abandons it.
    let timer = setTimeout(() => stop(false), 3000);
    arm = () => {{
      clearTimeout(timer);
      armed = true;
      timer = setTimeout(() => stop('deadline'), 2400);
    }};
    window.addEventListener('wheel', observe, {{capture:true, passive:false}});
  }});
  await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  if (finished || !eligible()) {{
    reg.cancelInput?.();
    return {{error:'state_unavailable'}};
  }}
  arm();
  return {{x,y}};
"#
    )
}

/// Authorize and focus the same node before arming trusted key observation.
pub(crate) fn key(handle: &str, key: &str) -> String {
    let allowed_named = matches!(
        key,
        "ArrowLeft" | "ArrowRight" | "Backspace" | "Home" | "End" | "Space" | "Enter"
    );
    let allowed_char = key.len() == 1
        && matches!(key.as_bytes()[0], b'a'..=b'z' | b'0'..=b'9' | b'.' | b',' | b'-');
    if !allowed_named && !allowed_char {
        return "(() => ({error:'unsupported_key'}))()".into();
    }
    let event_key = if key == "Space" { " " } else { key };
    let expected = serde_json::to_string(event_key).expect("string serializes");
    with_handle(
        handle,
        &format!(
            r#"
  const expectedKey = {expected};
  const protectedField = 'input[type=password],input[type=file],input[type=email],[autocomplete~="username" i],[autocomplete~="current-password" i],[autocomplete~="new-password" i],[autocomplete~="one-time-code" i],[autocomplete*="cc-" i],[name*="password" i],[id*="password" i],[name*="username" i],[id*="username" i]';
  const authorize = () => {{
  if (el.matches(protectedField) || el.closest(protectedField)) return {{error:'forbidden_field'}};
  const editable = el instanceof HTMLTextAreaElement ||
    (el instanceof HTMLInputElement && ['text','search','tel','url'].includes(el.type));
  const enterTarget = expectedKey === 'Enter' && el.matches('button,input[type=button],input[type=submit]');
  if (!editable && !enterTarget) return {{error:'not_editable'}};
  if (el.readOnly || el.matches('[aria-readonly=true]') || el.closest('[inert],[aria-disabled=true]')) return {{error:'not_editable'}};
  return null;
  }};
  const before = authorize();
  if (before) return before;
  {{ {ACTIONABLE} }}
  el.focus({{preventScroll:true}});
  if (!el.isConnected || el.ownerDocument !== document || document.activeElement !== el) return {{error:'focus_failed'}};
  const after = authorize();
  if (after) return after;
  {ACTIONABLE}
  const types = ['keydown','keyup'];
  {OBSERVE}
  return {{x, y}};"#
        ),
    )
}

/// A coordinate has no handle. Bind its top-document hit once, even when
/// there has been no prior discovery. Do not target embedded browsing contexts.
pub(crate) fn click_at(x: f64, y: f64) -> String {
    format!(
        r#"(() => {{
  const x = {x}, y = {y};
  if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) return {{error:'outside_viewport'}};
  const el = document.elementFromPoint(x, y);
  if (!el || !el.isConnected || el.ownerDocument !== document ||
      el.closest('iframe,frame,object,embed,label,input,textarea,select,[inert],[aria-disabled=true],:disabled')) return {{error:'not_actionable'}};
  const types = ['click'];
  if (!el.matches('canvas,button,a[href],[role=button]')) return {{error:'not_actionable'}};
  {REGISTRY}
  {OBSERVE}
  return {{x, y}};
}})()"#
    )
}

#[cfg(test)]
mod tests {
    use super::{handles, point, text, MAX_HANDLES, MAX_TEXT_CHARS};

    #[test]
    fn text_is_an_expression_with_journey_shape_and_hard_cap() {
        let script = text(usize::MAX);
        assert!(script.starts_with("(() => {"));
        assert!(
            script.contains("return {text, title:")
                && script.contains("url:")
                && script.contains("truncated:")
        );
        assert!(script.contains(&format!("const limit = {MAX_TEXT_CHARS};")));
        assert!(!script.contains("JSON.stringify"));
    }

    #[test]
    fn handles_are_bounded_opaque_and_do_not_read_control_values() {
        let script = handles(usize::MAX, None);
        assert!(script.contains(&format!("const max = {MAX_HANDLES};")));
        assert!(script.contains("crypto.getRandomValues"));
        assert!(!script.contains("Math.random"));
        assert!(script.contains("return {error: 'handle_collision'}"));
        assert!(script.contains("eh_' + Array.from"));
        assert!(script.contains("byHandle: new Map()"));
        assert!(script.contains("receives_events:") && script.contains("in_viewport:"));
        assert!(script.contains("/^(input|textarea|select)$/"));
        assert!(!script.contains("el.value"));
        assert!(!script.contains("JSON.stringify"));
        assert!(
            script.contains("addEventListener('pagehide'")
                && script.contains(
                    "addEventListener('pageshow', event => { if (event.isTrusted && event.persisted) invalidate(); }"
                )
        );
    }

    #[test]
    fn selector_is_json_quoted_and_invalid_selectors_never_fall_back() {
        let script = handles(4, Some("button[data-x=\"quoted\"]"));
        assert!(script.contains(r#"const requestedSelector = "button[data-x=\"quoted\"]";"#));
        assert!(script.contains("document.querySelector(selector)"));
        assert!(script.contains("return {error: 'invalid_selector'}"));
        let invalid = handles(4, Some(&"x".repeat(8 * 1024 + 1)));
        assert_eq!(invalid, "(() => ({error: 'invalid_selector'}))()");
    }

    #[test]
    fn point_quotes_untrusted_handle_and_only_returns_revalidated_coordinates() {
        let script = point("x'); window.pwned=true; //");
        assert!(
            script.contains("'error': 'stale_handle'") || script.contains("error: 'stale_handle'")
        );
        assert!(
            script.contains("document_changed")
                && script.contains("covered")
                && script.contains("disabled")
        );
        assert!(script.contains("isConnected") && script.contains("elementFromPoint"));
        assert!(
            script.contains("reg.byHandle.delete") && script.contains("reg.byElement.delete(el)")
        );
        assert!(script.contains(r#"byHandle.get("x'); window.pwned=true; //")"#));
        assert!(!script.contains("click("));
        assert!(script.contains("event.isTrusted") && script.contains("path.includes(el)"));
        assert!(
            script.contains("removeEventListener(type") && script.contains("clearTimeout(timer)")
        );
    }

    #[test]
    fn click_at_binds_the_top_document_hit_without_a_handle_scan() {
        let script = super::click_at(20., 40.);
        assert!(script.contains("document.elementFromPoint(x, y)"));
        assert!(script.contains("outside_viewport") && script.contains("iframe,frame,object"));
        assert!(script.contains("event.isTrusted") && script.contains("path.includes(el)"));
        assert!(!script.contains("querySelector"));
    }

    #[test]
    fn wheel_requires_delivery_before_sampling_and_never_fakes_a_scroll() {
        let script = super::wheel(-35., 120., "sampleOffsets()");
        assert!(
            script.contains("event.isTrusted") && script.contains("event.composedPath()[0] !== el")
        );
        assert!(script.contains("event.deltaX - (-35)") && script.contains("event.deltaY - (120)"));
        assert!(
            script.contains("stop(sampleOffsets())")
                && script.contains("removeEventListener('wheel'")
        );
        assert!(!script.contains("scrollBy(") && !script.contains("dispatchEvent("));
    }

    #[test]
    fn wheel_arms_only_after_both_frames_and_original_hit_recheck() {
        let script = super::wheel(0., 120., "sampleOffsets()");
        assert!(script.contains("document.hasFocus()"));
        assert!(script.contains("document.elementFromPoint(x,y) === el"));
        let (_, after) = script
            .split_once("requestAnimationFrame(() => requestAnimationFrame(resolve))")
            .unwrap();
        let (check, _) = after.split_once("arm();").unwrap();
        assert!(check.contains("finished || !eligible()") && check.contains("reg.cancelInput"));
    }

    #[test]
    fn enter_requires_the_original_focused_target_and_trusted_pair() {
        let script = super::key("eh_1", "Enter");
        assert!(script.contains("document.activeElement !== el"));
        assert!(script.contains("path[0] !== el") && script.contains("event.key !== expectedKey"));
        assert!(script.contains("['keydown','keyup']") && script.contains("stop(down)"));
        assert!(script.contains("input[type=password]") && script.contains("one-time-code"));
        assert!(!script.contains("dispatchEvent"));
    }

    #[test]
    fn key_allowlist_is_exact_and_observes_key_text_after_focus() {
        for allowed in [
            "ArrowLeft",
            "ArrowRight",
            "Backspace",
            "Home",
            "End",
            "Space",
            "Enter",
            "a",
            "7",
            ".",
        ] {
            let script = super::key("eh_1", allowed);
            assert!(script.contains("const expectedKey = "));
            assert!(script.contains("el.focus({preventScroll:true})"));
            assert!(script.contains("event.key !== expectedKey"));
            assert!(script.contains("document.activeElement !== el"));
        }
        assert!(super::key("eh_1", "Space").contains("const expectedKey = \" \";"));
        for rejected in [
            "Tab", "Delete", "!", "Escape", "Control", "A", "é", " ", "Meta+a", "ArrowUp",
        ] {
            assert_eq!(
                super::key("eh_1", rejected),
                "(() => ({error:'unsupported_key'}))()"
            );
        }
    }
}
