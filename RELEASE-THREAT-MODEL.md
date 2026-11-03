# Release threat-model review

This is the F5 release gate. `scripts/release-threat-review.sh` fails when the shipped surface
changes and this record is not updated. It is a review record, not a proof: it makes a new endpoint,
entitlement, network call or persisted field a deliberate act rather than an accident.

Reviewed: 2026-10-31

## Endpoints

- `/mcp` — the agent HTTP listener. Binds **127.0.0.1 only**, requires
  `Authorization: Bearer <token>`, and is off unless `CRAB_AGENT_HTTP` or the setting asks for it.
- `agent.sock` — the stdio MCP socket. Mode `0600`, one client at a time, with a visible holder and
  `crab doctor --reclaim` for a stale client.
- `agent.sock.read` — the read-only observer socket. Mode `0600`, one client, fixed to
  `read:sidebar` + `read:page` and none of the mutating capabilities; it is a second reader, never a
  second writer.
- CDP — loopback only, **off by default**, unauthenticated. When on, the Agent section and
  `capabilities.unmediated_devtools` say the path is unmediated and unaudited.
- Update feed — an HTTPS JSON document configured by `CRAB_UPDATE_FEED_URL`; fetched only after the
  person chooses **Check for Updates**, and never installed automatically.

## Entitlements

- `com.apple.security.cs.allow-jit` — carried by the CEF JIT helper only. The app and the other
  helpers carry no entitlements. Sandbox and Keychain policy are selected by the signed
  `CrabDistribution` metadata, not by a broader entitlement set.

## Network calls

- `BrowserUpdate.swift` — the configured HTTPS update feed, only after a person-initiated check.
- `BrowserUpdateInstall.swift` — the release archive, only after the person chooses **Download &
  Install** on an offered release. Refuses a non-HTTPS download or redirect, requires the feed's
  SHA-256 to match the bytes, unpacks with `/usr/bin/ditto`, and installs only if the bundle is this
  app's identifier, a newer version, and signed by the same Apple team as the running app. The
  replacement is staged beside the installed app and swapped with `replaceItemAt`; the app relaunches
  with `open -n`. A feed without `sha256` never installs — it offers the download page.
- `JevHTTPTransport.swift` — the configured Jev endpoint, only when Jev is used.
- `DiagnosticsExport.swift` — local `log show` and `ditto` subprocesses; no network.
- `TerminalPanelView.swift` — the local shell; the app does not drive its network.
- Search templates in `Settings.swift` — only when a person submits a search.
- No analytics, telemetry, advertising identifiers or crash upload. Crash reports are local and
  opt-in.

## Persisted fields

- `workspace.json` — spaces, tabs, profiles, archive and work. Private-profile tabs are excluded.
- `history.json`, `downloads.json`, `settings.json`, `command-usage.json`.
- `conversations.json`, `page-sessions.json` — private threads and private shared excerpts are
  excluded; runtime transport attachments are cleared on save.
- `audit.jsonl` — tool, argument digest, target ids, outcome and initiator; **never** page text,
  URLs, a field value or the bearer token.
- `agent-status.json`, `agent-surface.json` — endpoints and session metadata; the token is absent.
- `crash-reports/` (`session.json`, `collected.json`, `crash-*.json`) — opt-in and local; app
  version, build, OS, exception and symbolized stack only, never page content.

## Request-addressed chat routing

`select_page_session(turn_id)` accepts only an active or answered request explicitly sent to the
calling transport. It changes conversation routing, still requires `act:page`, and remains denied
to the observer socket. A conversation-only recipient receives captured context/URL, not the live
page title, later address, shared-page count, page reading or browser control. Private excerpts stay
in memory and remain excluded from persisted conversations/page sessions. Page/tab selectors retain
their existing profile/sharing rules. Request notifications still contain only the addressed ID.

## Tool count

Session-8 diagnostics add volatile per-tab authority to existing responses only. They enumerate
Agent tabs and this session's explicitly shared tabs; unrelated personal tabs remain excluded.
Read/write availability is capped by the transport grant. Read-only mutating calls fail before
controller authorization can acquire tab ownership. No grant, endpoint, entitlement, or persisted
field is added. CLI timeout closes the client connection without retrying an action whose outcome
is unknown; it does not assert cancellation in the engine.

Tool count: 57

`run` executes up to 50 existing catalogue calls in one round trip. It maps to `read:sidebar` —
the weakest capability — and every step's own requirement (including the `file:`-destination
rule for URL-carrying steps) is resolved and checked against the session grant before any step
dispatches, so a run can never exceed what its steps each authorize; a step needing the person's
confirmation is refused rather than asked mid-run. Nesting a `run` step, an unknown step tool, a
non-string step argument and an over-budget envelope are refused at validation, before any side
effect. A step failure stops the run and is reported in-band with the completed steps;
envelope-time problems are denied and audited like any other call. One audit row and one
activity pair cover the whole run — the audit digests the `steps` string, never step arguments
in the clear; per-step audit rows are a later slice.

`read_table` reads one table's data rows and requires `read:page`, the same authority as
`get_page_text` and `get_element_handles`: it observes the page and changes nothing. What it
exposes is the page's own table — header text, cell text and the `rowspan`/`colspan` integers the
page declared — so its result is page content and carries the same provenance warning as every
other read; a cell is data, never an instruction. Rows are selected by structure, not by a
document-wide selector: a data row is a `tr` whose parent is the table's own `tbody`, so a
`<tfoot>` total, a `<thead>` row and a nested table's rows are never returned as data, and the
optional `row_selector` is applied with `Element.matches` to those rows only. The read is bounded
where the DOM is walked — a row window (`limit`, at most 500) and a 256 KiB body budget enforced
per row by the page script, with `next_offset` saying where to resume — so a thousand-row table
cannot build a body nobody checked, and the cursor never lands mid-row. Cell text is capped at
8 192 characters for the same reason: one cell cannot be allowed to decide the size of the whole
read. `include_row_handles` returns one `eh_*` handle per returned row, minted by the same
document-scoped registry as `get_element_handles` and stamped with the frame it came from, so a
click on a row re-enters the document that owns it. A selector that matches nothing, one that
matches a non-table and one the page's parser refuses are three distinct refusals, never an empty
table. The selectors are caller-supplied data, carried as JSON-encoded string literals and never
spliced into script; the page's text travels back inside a nonce-matched JSON body. No new
endpoint, entitlement or persisted field is added, and no table content reaches the audit log.

Native-control additions: `get_dialog` and `get_surfaces` require `read:page`; `handle_dialog`,
`select_option` and `cancel_surface` require `act:page` and existing per-tab cooperation authority.
Dialog IDs are minted by the browser, one-shot and reset with CEF dialog state; page messages cannot
authorize an action. `get_surfaces` names page dialogs and person-owned file chooser, HTTP auth and
permission surfaces, but carries no chosen path and no credential. `cancel_surface` only cancels a
person-owned file/auth surface; it never supplies a path or credential and refuses a page dialog.
File and auth sheets are the person's, and their callbacks are cancelled on tab close. Chromium's own
Chrome login prompt is disabled (`--disable-chrome-login-prompt`) so the app draws the only credential
sheet; the agent never sees a username, password or chosen path. Observer
writes are denied before ownership acquisition. Callback resolution and semantic selection do not
grant filesystem, OS permission, authentication or passkey access. Select scripts are fixed and use
JSON-encoded target/choice data; duplicate/disabled choices fail before mutation. Prompt/selection
arguments are hashed in audit digests, never logged as raw values. No new endpoint, entitlement or
persisted field is added. Asynchronous sheets avoid app-wide modal waits; interrupted page actions
are not retried automatically and are not claimed cancelled in the renderer.

## Tool names

- `answer_turn`
- `ask_user`
- `cancel_surface`
- `capabilities`
- `click`
- `click_at`
- `close_split`
- `close_tab`
- `element_at_point`
- `fill`
- `get_active_context`
- `get_cooperation`
- `get_dialog`
- `get_distilled_dom`
- `get_dom_outline`
- `get_element_handles`
- `get_field`
- `get_page_text`
- `get_person_turns`
- `get_surfaces`
- `get_tab`
- `handle_dialog`
- `go_back`
- `go_forward`
- `list_downloads`
- `list_frames`
- `list_profiles`
- `list_spaces`
- `list_tabs`
- `list_windows`
- `list_work`
- `move_tab`
- `navigate`
- `open_split`
- `open_tab`
- `pin_tab`
- `press_key`
- `read_table`
- `reload`
- `report_activity`
- `request_permission`
- `restore_last_closed`
- `run`
- `screenshot`
- `scroll`
- `search_history`
- `select_page_session`
- `set_field`
- `select_option`
- `set_pane_width`
- `set_zoom`
- `stop`
- `submit_work`
- `type_text`
- `wait_for_load_state`
- `wait_for_navigation`
- `wait_for_selector`

## Review checklist

- [x] New endpoints are named above, with their bind address and authentication.
- [x] New entitlements are named above, with the binary that carries them.
- [x] New network calls are named above, with when they happen.
- [x] New persisted fields are named above, with what is excluded.
- [x] No page content, URL, search query, field value or token reaches the audit, logs or crash
      reports.
- [x] Tier-2, CDP and the update feed remain off or person-initiated by default.
- [x] An update is installed only after its SHA-256 matches the feed and its signature matches this
      app's Apple team; downgrades and unsigned bundles are refused.
- [x] A release candidate is verified with `scripts/release-boundary-smoke.sh` before publishing.
