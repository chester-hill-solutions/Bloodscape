# `crab-agent`

The primary product composition is now [`crab-app`](../crab-app); see the
[product commands and V26 acceptance](../README.md). Sections below retain
capture-time native/provider evidence and its limits.

Reusable MCP authority, session, audit, catalog-wire, read-provider and bounded
own-tab journey code for the Swift-free Rust application. The complete 70-tool
catalog remains discoverable; 11 tools execute in the opt-in preview:
`capabilities`, six browser-state reads (`list_windows`, `list_spaces`,
`list_tabs`, `get_tab`, `get_active_context`, `list_profiles`), and four own-tab
tools (`open_tab`, `navigate`, `wait_for_navigation`, `get_page_text`).

## Historical V17 journey acceptance

The pagination mutation token tracks child and text changes; attribute/CSS-only
changes do not advance it.

Package the preview with `spike/rune-cef/package-rust-browser.py
--agent-journey`. It uses a dedicated nonprivate disposable profile and
connection-owned tabs. New tabs open in the background, and navigation refuses
the foreground tab. `get_page_text` runs one fixed script against the top
document, returning plain text only: 8 KiB default, 32 KiB maximum. Pagination
uses a mutation-generation token. It observes child/text changes, not
attribute- or CSS-only changes. The request rechecks document identity and
session ownership before returning. It does not read child frames or accept
arbitrary JavaScript; `content_quiet` waits are unavailable. Disconnect cancels
pending work and unclaims tabs without closing them.

The V17 actual-CEF MCP verifier completed once with 45 requests, one
abandoned/canceled read, and 42 audit events. A separate same-build GUI launch
verified native Find: three matches, Next from 1 to 2, Shift-Return from 2 to
1, no-match, and Escape restoring the draft and native keyboard input. The V16
background-open focus regression is fixed: CEF `on_set_focus` now vetoes
hidden/new browser focus, and Find focus survives opening background tabs A and
B. The MCP verifier quit with zero owned processes and removed socket,
discovery record, and private parent directory; the separate screenshot launch
was left open. No page markers appeared in runtime, CEF, or audit logs.

The Rust suites pass 126 tests (113 workspace, 13 consumer; 38 CEF tests, with
the nested child probe counted once). The final
[V17 journey receipt](../../spike/rune-cef/rust-agent-journey-validation.json)
records the MCP run and the same-build GUI relaunch. V14-V16 include earlier journey passes and failed Find
focus iterations; V17 is the accepted Find result. This is bounded preview
evidence, not a claim of full migration or a ledger promotion. `MASTER-PLAN.md`
is the sole active execution queue.

## Historical V12/V13 read-only endpoint

V12 and V13 used the distinct `--agent-read` endpoint. Its receipt remains at
[`rust-agent-read-validation.json`](../../spike/rune-cef/rust-agent-read-validation.json).
Those read-only runs are historical and do not describe the current journey
surface.
