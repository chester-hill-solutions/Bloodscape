//! Bounded, fixed-script page text requests for the native CEF runtime.
//!
//! This module does not expose JavaScript evaluation. The only script builder
//! is private to the native page-text operation and interpolates bounded numeric
//! fields plus a runtime-minted correlation nonce.

use std::time::Duration;

pub const MAX_PAGE_TEXT_BYTES: usize = 32_768;
pub const DEFAULT_PAGE_TEXT_BYTES: usize = 8_192;
const PAGE_TEXT_SENTINEL: &str = "__crab_page_text__";

/// A request against one already-created browser's current top-level document.
#[derive(Clone, Debug)]
pub struct PageTextRequest {
    pub browser: crate::runtime::BrowserId,
    pub max_bytes: usize,
    pub offset: usize,
    pub mutation_gen: Option<u64>,
    pub include_option_lists: bool,
    pub timeout: Duration,
}

/// Opaque identity for an asynchronous page read.
#[derive(Clone, Copy, Debug, Eq, Hash, Ord, PartialEq, PartialOrd)]
pub struct PageTextRequestId(pub u64);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PageTextStatus {
    More,
    End,
    Empty,
    Stale,
}

/// Bounded page-authored text with the document identity it was read from.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PageTextResult {
    pub text: String,
    pub title: String,
    pub url: String,
    pub offset: usize,
    pub next_offset: usize,
    pub total_bytes: usize,
    pub mutation_gen: u64,
    pub status: PageTextStatus,
    pub document_version: u64,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct ParsedPageText {
    pub total_bytes: usize,
    pub offset: usize,
    pub mutation_gen: u64,
    pub text: String,
}

pub(crate) fn validate_request(request: &PageTextRequest) -> bool {
    (1..=MAX_PAGE_TEXT_BYTES).contains(&request.max_bytes)
        && request.timeout > Duration::ZERO
        // JavaScript Number can represent every integer only through 2^53-1.
        && request.offset <= 9_007_199_254_740_991usize
        && request
            .mutation_gen
            .is_none_or(|generation| generation <= 9_007_199_254_740_991u64)
}

pub(crate) fn script(nonce: &str, request: &PageTextRequest) -> String {
    let expected = request
        .mutation_gen
        .map(|value| value.to_string())
        .unwrap_or_else(|| "-1".to_owned());
    format!(
        r#"(function () {{
          try {{
            if (typeof window.__crabMutationGen !== 'number') {{
              window.__crabMutationGen = 0;
              try {{
                new MutationObserver(function () {{ window.__crabMutationGen += 1; }})
                  .observe(document, {{ childList: true, characterData: true, subtree: true }});
              }} catch (_) {{ /* A page can refuse observation; report its visible state honestly. */ }}
            }}
            var root = document.body || document.documentElement;
            var text = String(root ? (root.innerText || '') : '');
            if (!{include_options} && root && root.querySelectorAll) {{
              var selects = root.querySelectorAll('select');
              for (var i = 0; i < selects.length; i++) {{
                var select = selects[i];
                var count = select && select.options ? select.options.length : 0;
                if (count <= 20) continue;
                var selectText = String(select.innerText || '');
                if (!selectText) continue;
                var at = text.indexOf(selectText);
                if (at < 0) continue;
                var name = '';
                if (select.getAttribute) name = select.getAttribute('name') || select.getAttribute('id') || '';
                name = String(name).replace(/\s+/g, ' ').trim();
                if (name.length > 80) name = name.slice(0, 80);
                var summary = '[select' + (name ? ' ' + name : '') + ': ' + count + ' options collapsed]';
                text = text.slice(0, at) + summary + text.slice(at + selectText.length);
              }}
            }}
            if (!window.TextEncoder || !window.TextDecoder) return;
            var encoder = new TextEncoder();
            var decoder = new TextDecoder();
            var generation = (typeof window.__crabMutationGen === 'number') ? window.__crabMutationGen : 0;
            var expected = {expected};
            var requested = {offset};
            var budget = {budget};
            var bytes = encoder.encode(text);
            var total = bytes.length;
            var start = Math.min(requested, total);
            while (start < total && (bytes[start] & 0xC0) === 0x80) start++;
            var prefix = '{PAGE_TEXT_SENTINEL}{nonce}:' + total + ':' + start + ':' + generation + ':';
            if (expected >= 0 && generation !== expected) {{ console.log(prefix); return; }}
            var end = Math.min(total, start + budget + 1);
            var slice = decoder.decode(bytes.subarray(start, end), {{stream: end < total}});
            console.log(prefix + slice);
          }} catch (_) {{ /* No report means bounded caller timeout. */ }}
        }})();"#,
        include_options = if request.include_option_lists {
            "true"
        } else {
            "false"
        },
        expected = expected,
        offset = request.offset,
        budget = request.max_bytes,
        nonce = nonce,
    )
}

pub(crate) fn parse_report(message: &str, nonce: &str) -> Option<ParsedPageText> {
    let prefix = format!("{PAGE_TEXT_SENTINEL}{nonce}:");
    let body = message.strip_prefix(&prefix)?;
    let (total, rest) = body.split_once(':')?;
    let (offset, rest) = rest.split_once(':')?;
    let (generation, text) = rest.split_once(':')?;
    let total_bytes = total.parse::<usize>().ok()?;
    let offset = offset.parse::<usize>().ok()?;
    let mutation_gen = generation.parse::<u64>().ok()?;
    Some(ParsedPageText {
        total_bytes,
        offset,
        mutation_gen,
        text: text.to_owned(),
    })
}

pub(crate) fn cap_utf8(text: &str, max_bytes: usize) -> String {
    if text.len() <= max_bytes {
        return text.to_owned();
    }
    let mut end = max_bytes;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_owned()
}

pub(crate) fn report_utf16_limit() -> usize {
    // Text contains at most max_bytes + one UTF-8 byte, with at most that many
    // UTF-16 code units; the report header is under 128 units.
    MAX_PAGE_TEXT_BYTES + 256
}

/// Read only the small ASCII routing prefix from an incoming CEF UTF-16 string.
/// The caller can reject an unknown nonce before allocating/copying page text.
pub(crate) fn report_nonce_utf16(value: *const crate::cef150::cef_string_t) -> Option<String> {
    if value.is_null() {
        return None;
    }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < PAGE_TEXT_SENTINEL.len() + 2 {
        return None;
    }
    let units = unsafe { std::slice::from_raw_parts(value.str_, value.length) };
    if !units
        .iter()
        .take(PAGE_TEXT_SENTINEL.len())
        .zip(PAGE_TEXT_SENTINEL.bytes())
        .all(|(&unit, byte)| unit == u16::from(byte))
    {
        return None;
    }
    let rest = &units[PAGE_TEXT_SENTINEL.len()..];
    let end = rest
        .iter()
        .take(65)
        .position(|unit| *unit == u16::from(b':'))?;
    if end == 0 || end > 64 || rest[..end].iter().any(|unit| *unit > 0x7f) {
        return None;
    }
    Some(String::from_utf16_lossy(&rest[..end]))
}

pub(crate) fn has_report_sentinel_utf16(value: *const crate::cef150::cef_string_t) -> bool {
    if value.is_null() {
        return false;
    }
    let value = unsafe { &*value };
    if value.str_.is_null() || value.length < PAGE_TEXT_SENTINEL.len() {
        return false;
    }
    let units = unsafe { std::slice::from_raw_parts(value.str_, PAGE_TEXT_SENTINEL.len()) };
    units
        .iter()
        .zip(PAGE_TEXT_SENTINEL.bytes())
        .all(|(&unit, byte)| unit == u16::from(byte))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(max_bytes: usize, offset: usize, mutation_gen: Option<u64>) -> PageTextRequest {
        PageTextRequest {
            browser: crate::runtime::BrowserId(1),
            max_bytes,
            offset,
            mutation_gen,
            include_option_lists: false,
            timeout: Duration::from_secs(5),
        }
    }

    #[test]
    fn fixed_script_uses_inner_text_and_only_bounded_fields() {
        let script = script("nonce-1", &request(8192, 0, Some(7)));
        assert!(script.contains("root.innerText"));
        assert!(script.contains("new MutationObserver"));
        assert!(script.contains("expected = 7"));
        assert!(script.contains("budget = 8192"));
        assert!(script.contains("__crab_page_text__nonce-1:"));
        assert!(!script.contains("eval("));
    }

    #[test]
    fn parses_utf8_report_with_colons_and_applies_byte_cursor_safely() {
        let report = parse_report("__crab_page_text__n:12:3:4:é: ok", "n").unwrap();
        assert_eq!(report.total_bytes, 12);
        assert_eq!(report.offset, 3);
        assert_eq!(report.mutation_gen, 4);
        assert_eq!(report.text, "é: ok");
        assert_eq!(cap_utf8("ééé", 5), "éé");
    }

    #[test]
    fn stale_report_is_empty_and_still_carries_current_generation() {
        let result = parse_report("__crab_page_text__n:30:0:9:", "n").unwrap();
        assert_eq!(result.mutation_gen, 9);
        assert!(result.text.is_empty());
    }

    #[test]
    fn request_bounds_reject_oversize_and_unrepresentable_offsets() {
        assert!(validate_request(&request(32_768, 0, None)));
        assert!(!validate_request(&request(32_769, 0, None)));
        assert!(!validate_request(&request(8_192, usize::MAX, None)));
        assert!(!validate_request(&request(8_192, 0, Some(u64::MAX))));
    }

    #[test]
    fn utf16_router_reads_only_sentinel_and_bounded_nonce_prefix() {
        let mut units = "__crab_page_text__nonce-7:"
            .encode_utf16()
            .collect::<Vec<_>>();
        units.extend(std::iter::repeat_n(u16::from(b'x'), 40_000));
        let incoming = crate::cef150::cef_string_t {
            str_: units.as_mut_ptr(),
            length: units.len(),
            dtor: None,
        };
        assert!(has_report_sentinel_utf16(&incoming));
        assert_eq!(report_nonce_utf16(&incoming).as_deref(), Some("nonce-7"));

        let non_report = "ordinary console output".encode_utf16().collect::<Vec<_>>();
        let incoming = crate::cef150::cef_string_t {
            str_: non_report.as_ptr().cast_mut(),
            length: non_report.len(),
            dtor: None,
        };
        assert!(!has_report_sentinel_utf16(&incoming));
        assert_eq!(report_nonce_utf16(&incoming), None);
    }
}
