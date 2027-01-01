//! Safe, isolated-world form mutations for the WPE adapter.
//!
//! Results intentionally report only whether the requested effect was applied;
//! neither field contents nor option labels/values are returned to native code.

use crate::wpe_dom::{with_handle, ACTIONABLE};

/// Only ordinary native text fields; avoid page-defined setters, pickers and
/// credential/payment controls. Check the same node after each observable event.
pub(crate) fn fill(handle: &str, text: &str) -> String {
    let text = serde_json::to_string(text).expect("string serializes");
    with_handle(
        handle,
        &format!(
            r#"
  const wanted = {text};
  if (el.matches('input[type=password],input[type=file],[autocomplete~="current-password" i],[autocomplete~="new-password" i],[autocomplete~="one-time-code" i],[autocomplete*="cc-" i]')) return {{error:'forbidden_field'}};
  const textarea = el instanceof HTMLTextAreaElement;
  if (!textarea && !(el instanceof HTMLInputElement && ['text','search','tel','url','email'].includes(el.type))) return {{error:'not_editable'}};
  if (el.readOnly || el.matches('[aria-readonly=true]')) return {{error:'not_editable'}};
  {ACTIONABLE}
  const proto = textarea ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
  const setter = Object.getOwnPropertyDescriptor(proto, 'value').set;
  const probe = el.cloneNode(false);
  setter.call(probe, wanted);
  if (probe.value !== wanted || (el.maxLength >= 0 && wanted.length > el.maxLength)) return {{error:'invalid_value'}};
  const before = el.value;
  setter.call(el, wanted);
  for (const type of ['input','change']) {{
    el.dispatchEvent(new Event(type, {{bubbles:true, composed:type === 'input'}}));
    if (!el.isConnected || el.ownerDocument !== document) return {{error:'outcome_unknown'}};
    if (el.value !== wanted) return {{error:'effect_mismatch'}};
  }}
  return {{status:'filled', verified:true, changed:before !== wanted, characters:Array.from(wanted).length}};
"#
        ),
    )
}

/// Resolve one caller-specified selector or one live handle. Never use a
/// selector to recover from a stale handle.
pub(crate) fn select_option(
    handle: Option<&str>,
    selector: Option<&str>,
    label: Option<&str>,
    value: Option<&str>,
) -> String {
    let invalid = || "(() => ({error:'invalid_arguments'}))()".to_owned();
    let (wanted, by_label) = match (label, value) {
        (Some(label), None) => (label, true),
        (None, Some(value)) => (value, false),
        _ => return invalid(),
    };
    let wanted = serde_json::to_string(wanted).expect("string serializes");
    let body = format!(
        r#"
  const wanted = {wanted};
  if (!(el instanceof HTMLSelectElement)) return {{error:'not_a_select'}};
  if (el.closest('[inert],[aria-disabled=true]')) return {{error:'not_actionable'}};
  if (el.matches(':disabled')) return {{error:'disabled'}};
  if (el.options.length > 4096) return {{error:'out_of_range'}};
  const normalize = s => String(s).replace(/\s+/g, ' ').trim();
  const matches = Array.from(el.options).filter(option =>
      {by_label} ? normalize(option.label) === normalize(wanted) : option.value === wanted);
  if (!matches.length) return {{error:'no_such_option'}};
  if (matches.length !== 1) return {{error:'ambiguous_option'}};
  const chosen = matches[0];
  if (chosen.matches(':disabled') || chosen.parentElement?.matches('optgroup:disabled')) return {{error:'disabled_option'}};
  const changed = el.selectedOptions.length !== 1 || el.selectedOptions[0] !== chosen;
  el.selectedIndex = chosen.index;
  for (const type of ['input','change']) {{
    el.dispatchEvent(new Event(type, {{bubbles:true, composed:type === 'input'}}));
    if (!el.isConnected || el.ownerDocument !== document) return {{error:'outcome_unknown'}};
    if (el.selectedOptions.length !== 1 || el.selectedOptions[0] !== chosen) return {{error:'effect_mismatch'}};
  }}
  return {{status:'selected', verified:true, changed, selected_count:1}};
"#
    );
    match (handle, selector) {
        (Some(handle), None) => with_handle(handle, &body),
        (None, Some(selector)) => {
            let selector = serde_json::to_string(selector).expect("string serializes");
            format!(
                r#"(() => {{
  let targets;
  try {{ targets = document.querySelectorAll({selector}); }} catch (_) {{ return {{error:'invalid_selector'}}; }}
  if (!targets.length) return {{error:'no_such_element'}};
  if (targets.length !== 1) return {{error:'ambiguous_element'}};
  const el = targets[0];
  {body}
}})()"#
            )
        }
        _ => invalid(),
    }
}
/// Bind the exact input in the isolated world before opening the inbox entry.
/// A later call may consume this binding only in the same document.
pub(crate) fn bind_file(selector: &str, url: &str) -> String {
    let selector = serde_json::to_string(selector).expect("string serializes");
    let url = serde_json::to_string(url).expect("string serializes");
    format!(
        r#"(() => {{
  if (location.href !== {url} || !['http:', 'https:'].includes(location.protocol))
    return {{error:'document_changed'}};
  {registry}
  delete reg.upload;
  let targets;
  try {{ targets = document.querySelectorAll({selector}); }} catch (_) {{ return {{error:'invalid_selector'}}; }}
  if (targets.length !== 1) return {{error: targets.length ? 'ambiguous_element' : 'no_such_element'}};
  const el = targets[0];
  const eligible = () => el instanceof HTMLInputElement && el.type === 'file' &&
    !el.webkitdirectory && !el.matches(':disabled') && !el.closest('[inert],[aria-disabled=true]') &&
    el.isConnected && el.ownerDocument === document && location.href === {url};
  if (!eligible()) return {{error:'not_actionable'}};
  const token = crypto.getRandomValues(new Uint32Array(4)).join('-');
  reg.upload = {{el, eligible, token}};
  return {{token}};
}})()"#,
        registry = crate::wpe_dom::REGISTRY
    )
}

/// The file bytes arrive as a function argument, never as script source.
/// Selection uses the DOM FileList setter, without opening the native chooser.
pub(crate) fn assign_file(token: &str, name: &str) -> String {
    let token = serde_json::to_string(token).expect("string serializes");
    let name = serde_json::to_string(name).expect("string serializes");
    format!(
        r#"
  const reg = globalThis.__crabWpeDomV1;
  if (!reg || reg.doc !== document || reg.upload?.token !== {token})
    return {{error:'document_changed'}};
  const {{el, eligible}} = reg.upload;
  delete reg.upload;
  if (!eligible()) return {{error:'stale_handle'}};
  const bytes = Uint8Array.from(atob(payload), c => c.charCodeAt(0));
  const file = new File([bytes], {name});
  const transfer = new DataTransfer();
  transfer.items.add(file);
  const verified = () => eligible() && el.files.length === 1 && el.files[0] === file;
  el.files = transfer.files;
  for (const type of ['input','change']) {{
    if (!verified()) return {{error:'outcome_unknown'}};
    el.dispatchEvent(new Event(type, {{bubbles:true, composed:type === 'input'}}));
  }}
  if (!verified()) return {{error:'outcome_unknown'}};
  return {{verified:true, delivered:true, files:[file.name]}};
"#
    )
}

#[cfg(test)]
mod tests {
    use super::{fill, select_option};

    #[test]
    fn fill_uses_handle_wrapper_and_never_interpolates_text_as_code() {
        let text = "'); window.pwned = true; //\n💙";
        let script = fill("eh_1", text);
        assert!(script.contains("const el"));
        assert!(script.contains("HTMLInputElement.prototype"));
        assert!(script.contains("['input','change']"));
        assert!(script.contains("dispatchEvent(new Event(type"));
        assert!(script.contains("verified:true") && script.contains("effect_mismatch"));
        assert!(script.contains("current-password") && script.contains("input[type=file]"));
        assert!(script.contains(&serde_json::to_string(text).unwrap()));
        assert!(script.contains(&format!(
            "const wanted = {};",
            serde_json::to_string(text).unwrap()
        )));
        assert!(!script.contains("return {status:'filled', value"));
    }

    #[test]
    fn select_requires_exclusive_target_and_choice_and_rejects_ambiguity() {
        for script in [
            select_option(None, None, Some("One"), None),
            select_option(None, Some("select"), None, None),
            select_option(Some("eh_1"), Some("select"), Some("One"), None),
            select_option(Some("eh_1"), None, Some("One"), Some("1")),
        ] {
            assert!(script.contains("invalid_arguments"));
        }
        let script = select_option(None, Some("select[data-x='q']"), Some(" A  B "), None);
        assert!(script.contains("document.querySelectorAll(\"select[data-x='q']\")"));
        assert!(script.contains("ambiguous_element") && script.contains("ambiguous_option"));
        assert!(script.contains("disabled_option") && script.contains("selected_count"));
        assert!(script.contains("['input','change']"));
        assert!(script.contains("dispatchEvent(new Event(type"));
        assert!(script.contains("normalize(wanted)"));
        assert!(!script.contains("label:"));
        assert!(!script.contains("value: String"));
    }
}
