# Own-tab journey fixture provenance

These are deterministic sanitized wire examples, derived from the current Swift source contracts and not from a live browser/profile:

- `journey-open-result.json`: `BrowserSnapshot.action("open_tab", ...)` in `Sources/AgentSurface/BrowserSnapshot.swift` (`appState`, `tab_id`, optional `url`).
- `journey-navigation-result.json`: `BrowserSnapshot.navigationWait` and `NavigationObservation` (`pageContent`, URL/title/loading/timeout/observed timestamp).
- `journey-page-text-result.json`: `BrowserSnapshot.pageText` and `AgentPageText` (`pageContent`, UTF-8 byte count, cursor, mutation generation, status and identity flags). Its six-byte text demonstrates that byte count is UTF-8 bytes, not characters.

IDs, URL, title, text and timestamp are fixed fixture values. No personal data, provider call, network capture or live engine output is included.
