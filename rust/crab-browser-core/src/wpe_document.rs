//! Bounded document inspection and scrolling expressions for the WPE adapter.

const MAX_OUTLINE_NODES: usize = 2_000;

/// Return a bounded, top-document-only DOM outline without control values.
pub(crate) fn outline(max_nodes: usize) -> String {
    let max_nodes = max_nodes.clamp(1, MAX_OUTLINE_NODES);
    format!(
        r#"(() => {{
  const max = {max_nodes};
  const nodes = [], headings = [], links = [];
  const root = document.body || document.documentElement;
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
  let truncated = false, scanned = 0, size = 0;
  while (walker.nextNode()) {{
    if (++scanned > 4096 || nodes.length >= max) {{ truncated = true; break; }}
    const el = walker.currentNode, tag = el.localName;
    if (/^(script|style|noscript|template|svg|path)$/.test(tag)) continue;
    const r = el.getBoundingClientRect();
    const isControl = /^(input|textarea|select|option)$/.test(tag);
    let own = '';
    if (!isControl) {{
      let count = 0;
      for (let child = el.firstChild; child && count++ < 64 && own.length < 160; child = child.nextSibling)
        if (child.nodeType === Node.TEXT_NODE) own += child.data.slice(0, 160);
    }}
    const text = own.replace(/\s+/g, ' ').trim().slice(0, 160);
    const role = el.getAttribute('role') || (tag === 'a' ? 'link' : tag === 'button' ? 'button' : tag === 'select' ? 'combobox' : isControl ? 'textbox' : 'generic');
    const x = r.left + r.width / 2, y = r.top + r.height / 2;
    let depth = 0;
    for (let p = el.parentElement; p && p !== root; p = p.parentElement) depth++;
    const node = {{
      tag: tag.slice(0, 64), role: role.slice(0, 64), depth, text,
      id: el.id.slice(0, 128) || null,
      classes: (el.getAttribute('class') || '').slice(0, 256).split(/\s+/).filter(Boolean).slice(0, 16),
      label: (el.getAttribute('aria-label') || '').slice(0, 160) || null,
      box: {{x: r.left, y: r.top, width: r.width, height: r.height}},
      in_viewport: x >= 0 && y >= 0 && x < innerWidth && y < innerHeight,
      is_clipped: r.left < 0 || r.top < 0 || r.right > innerWidth || r.bottom > innerHeight
    }};
    size += JSON.stringify(node).length;
    if (size > 240000) {{ truncated = true; break; }}
    nodes.push(node);
    if (/^h[1-6]$/.test(tag) && headings.length < 50) headings.push({{level:Number(tag[1]), text}});
    if (tag === 'a' && el.hasAttribute('href') && links.length < 50) links.push({{text, href:String(el.href).slice(0, 1024)}});
  }}
  return {{title:document.title.slice(0,512), lang:document.documentElement.lang.slice(0,64) || null,
    url:location.href.slice(0,2048), headings, links, outline:nodes, node_count: nodes.length, is_truncated: truncated,
    viewport:{{x:0, y:0, width:innerWidth, height:innerHeight}}}};
}})()"#
    )
}
/// Scroll an existing registry handle into view after the shared live-node checks.
pub(crate) fn scroll_into_view(handle: &str) -> String {
    crate::wpe_dom::with_handle(
        handle,
        r#"
  el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'});
  const r = el.getBoundingClientRect();
  const root = document.scrollingElement || document.documentElement;
  return {box: {x: r.x, y: r.y, width: r.width, height: r.height}, scroll: {x: root.scrollLeft, y: root.scrollTop}, in_viewport: r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth};
"#,
    )
}

#[cfg(test)]
mod tests {
    use super::{outline, scroll_into_view};

    #[test]
    fn outline_is_bounded_top_document_and_excludes_form_values() {
        let script = outline(usize::MAX);
        assert!(script.contains("const max = 2000;"));
        assert!(script.contains("createTreeWalker(root, NodeFilter.SHOW_ELEMENT)"));
        assert!(script.contains("node_count: nodes.length, is_truncated: truncated"));
        assert!(script.contains("const isControl"));
        assert!(!script.contains("el.value"));
        assert!(!script.contains("contentDocument"));
    }

    #[test]
    fn scroll_into_view_uses_shared_live_handle_validation() {
        let script = scroll_into_view("eh_test");
        assert!(script.contains("scrollIntoView"));
        assert!(script.contains("in_viewport"));
    }
}
