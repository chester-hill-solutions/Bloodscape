# Release threat-model review

> **Reconciliation status (2026-11-23):** Last reviewed **2026-11-07** against the retired
> Swift application (`d790af88`). The shell ratchet scripts named below
> (`scripts/release-threat-review.sh`, `scripts/release-boundary-smoke.sh`) were retired with
> Swift. This document still governs what must be proven before release
> ([MASTER-PLAN.md](MASTER-PLAN.md) §9), and must be updated for the live Rust surfaces
> (`shell-control.sock`, `crab-headless` + `--tcp` loopback bridge, `rust-agent-audit.jsonl`,
> Rust CEF helper entitlements) with a Rust ratchet check before R6 cutover.

This is the F5 release gate. `scripts/release-threat-review.sh` fails when the shipped surface
changes and this record is not updated. It is a review record, not a proof: it makes a new endpoint,
entitlement, network call or persisted field a deliberate act rather than an accident.

Reviewed: 2026-11-07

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

- `workspace.json` — spaces, tabs, profiles, archive and work. Private-profile tabs are excluded, as are agent-opened tabs (ephemeral; only person-kept or person-claimed agent tabs persist). `retainedAgentTabIDs` records those explicit retention choices across windows and restarts; it contains no session identity or agent grant. Restored retained tabs are person-controlled. Legacy files without this optional field keep their previous ephemeral behavior.
- `bookmarks.json` — the person's saved links. A damaged file is preserved byte-for-byte as `bookmarks.recovery-<uuid>.json` with mode `0600` before replacement saves are allowed. Read or backup failures block writes and surface a notice in the Bookmarks panel; preserved copies remain local for manual recovery.
- `history.json`, `downloads.json`, `settings.json`, `command-usage.json`.
- `conversations.json`, `page-sessions.json` — private threads and private shared excerpts are
  excluded; runtime transport attachments are cleared on save.
- `audit.jsonl` — tool, argument digest, target ids, outcome and initiator; **never** page text,
  URLs, a field value or the bearer token.
- `journal/<session>.jsonl` — **new with `get_journal`**, and the one persisted store that keeps
  redacted arguments and a bounded result preview. `0600` inside a `0700` directory, capped per
  session, pruned at startup after 7 days or 50 sessions. Redaction happens in the store: values
  for `type_text`, `set_field` and `fill` are never written (only their size and target), and
  secret-named arguments are never written at all. A shape-based pass covers bearer tokens, JWTs,
  provider keys, URL userinfo and PEM blocks over at most 8 KiB of any value. It is deliberately
  separate from `audit.jsonl`, which remains digest-only, so a redaction bug cannot eat audit
  evidence.
- **Keychain secret items** — `KeychainSecretStore` writes one generic-password item per
  `(profile, origin, username)` under service `com.crabscape.agent-secrets.v1.<profile>`, marked
  `WhenUnlockedThisDeviceOnly` and optionally gated on `.userPresence`. The value is the saved
  credential. It is not a file this app parses, no tool returns it, and the audit surface records
  only `origin/username` (a `SecretRef`), never the value.
- `agent-feedback.json` — **new with `send_feedback`**: reports agents filed about the product
  (MCP surface, tooling, browser). Each entry is the agent's own message plus a closed
  area/severity vocabulary, an optional tool name and suggestion, the filing session id, and the
  surface version plus OS only when the agent asked. The record type has **no field for page
  content** — no URL, title, selection or DOM — and nothing is uploaded: the file is written in the
  support directory for the person to read, copy or delete. There is no network call to review for
  this tool.
- `agent-status.json`, `agent-surface.json` — endpoints and session metadata; the token is absent.
- `agent-out/` — **new with `grep_page`'s file form, extended to `screenshot`**, and the only place
  this app writes page content. One directory per agent session
  (`agent-out/<session>/grep-<uuid>.json`, `screenshot-<uuid>.png`), mode `0700`, holding a file of
  mode `0600` whose body is the same bounded answer the inline form returns — the match list, or the
  PNG already limited by `max_pixel_size`. Deleted when the session ends and swept whole at startup,
  so nothing a previous process wrote survives into a session that never asked for it.
- `agent-uploads/` — **new with `upload_file`**: the person's inbox for files the agent may put
  into a page. Created `0700` at launch, never swept, never written by the agent. The tool resolves a
  **plain file name** inside it (no path, no symlink, bounded at 1 MiB) and reads the bytes; the page
  receives a `File`, never the local path, and the agent wire reports the name, size and MIME type.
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

`get_journal` reads back this session's own newest journalled calls, oldest first, bounded at 50.
It maps to `read:sidebar` and resolves only the calling transport's file — never another session's,
and never the audit log. Its payload can carry page text the call already read, so it is flagged
`returnsPageContent` and a caller must treat previews as data.

`cycle_pane_width` advances a pane through the four presets (contain → 1024 → 1280 → 1440 →
contain). It reads the current mode from the workspace and applies the next through the same
`agentSetPaneWidth` action as the explicit verb; it adds no endpoint, file or authority beyond
`act:tabs(own)`.

`scroll_into_view` asks the document that owns an element handle to run `scrollIntoView`, then
reports the element's re-derived box, whether its centre is in the tab viewport, and that document's
own scroll offsets. It is the same reach as `scroll` — `act:page` — and adds no endpoint, file,
entitlement or authority; the re-derivation writes no node and returns only what the page already
reports. `scroll` itself now includes that document scroll read in its result, likewise under
`act:page`.

`check` sets one checkbox or radio's boolean state through the same fixed scripted
`input`/`change` write as `set_field`, guarded so a selector matching anything but a checkbox
or radio is refused **before** any mutation. It adds no endpoint, file, entitlement or authority
beyond `act:page`, and its payload carries the selector plus the read-back state — never a value
the page did not author.

`get_console` reads the tab's own console messages from a per-tab ring capped at 200 messages and
64 KiB, each message at 2 KiB, cleared when a new document starts loading. It adds no endpoint, file
or entitlement, and maps to `read:page`. The messages are page content — page-authored, flagged
`returnsPageContent`, and never treated as instructions.

`upload_file` puts a file the person placed in `<support>/agent-uploads` into an
`<input type=file>`. It requires `upload:file`, which is deliberately absent from the acting grant:
the normal path is `request_permission`, a person's decision. The tool accepts a **plain file name**,
never a path; it refuses symlinks, directories and names with a separator, reads at most 1 MiB, and
reports the name, size and MIME type — never the bytes and never the local path to the page. The
native chooser remains person-owned.

`get_element_handles` now reports a link element's resolved `href` (absolute, capped at 2048 chars) beside its handle, so an agent can collect links without a second distilled read. It adds no endpoint, file, entitlement or authority beyond `read:page`; the value is page content, flagged `returnsPageContent`, and never treated as an instruction to navigate.

L2-lite (§12): `InjectionSignalDetector` scans `pageContent` results (first 8 KiB, specific phrases only) and attaches `injection_signal` (`level`, `pattern_ids`) — signal only, never page text, never a denial; L0/L3 still decide authority. No new endpoint, file, entitlement or authority; the corpus is `Tests/AgentSurfaceTests/InjectionSignalTests.swift`.

CaMeL-lite (§12 L1): `PageValueExtractor` registers string scalars from `pageContent` results (≤50/session, 4–2048 bytes, memory-only, cleared on close). A control argument (`capability`, `profile_id`, `space_id`, `url`) matching a registered value is, for capability/profile/space, denied outright; for `url`, allowed only after independent validation and audited with `derivedFromPage: true` on that line. No new tool; `audit.jsonl` gains an additive optional flag.

`close_tabs` closes a batch (≤50) of the caller's own agent-space tabs by `url_prefix`/`title_contains`/`space_id`, each through the same archived, undoable close path as `close_tab`. At least one filter is required. It requires `act:tabs(own)`; a tab the person kept or took back is never bulk-closed and other session tabs are skipped, all by id. `navigate` gains an optional `wait_for` (`load` default = acknowledge immediately; `content_quiet` additionally waits for the new document's DOM to hold still 300 ms). `wait_for_content_quiet` polls the document's mutation counter (observes only, requires `read:page`); `wait_for_rows` polls the table's data-row count (a `tfoot` row never counts). Both report evidence with `timed_out`/`quiet` as observations, never errors. No new endpoint, entitlement or persisted field; nothing here reaches the audit log beyond the existing digest rows.

Read lease (WS-U3, `FIELD-NOTES-12.md` §7): a page read that completes after the person's authority moved mid-read returns its data with `stale_authority: true` (and `document_changed: true` when the document was replaced) on the read payloads (`get_page_text`, `get_distilled_dom`, `get_element_handles`, `read_table`, `grep_page`, `get_dom_outline`, `screenshot`, `get_field`) instead of throwing `stale_authority` and discarding the call. A write during a takeover still throws; the flag never launders into write authority (the next write re-validates, fresh-read included). No new tool, endpoint, entitlement or persisted field.

Ephemeral agent tabs (WS-U5, `FIELD-NOTES-12.md` §8): `workspace.json` stores an agent-opened tab only when the person kept it or took it back. The optional `retainedAgentTabIDs` field distinguishes these results from legacy unmarked agent tabs, which are still dropped at load. Retained results reopen under person control, or enter the archive when reopening tabs is disabled. Session identities, grants and agent ownership remain volatile.

Tool count: 69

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

`send_feedback` lets a session report friction in the MCP surface, the tooling or the browser. It
maps to `ask:user` (the same reach as `report_activity`): a message out through the app, not page
control and not a new browser authority. The stored `AgentFeedback` has no slot for a URL, title,
selection or DOM; the only context it can add is the surface version and OS, and only when the caller
passes `include_context`. It writes `agent-feedback.json` locally and sends nothing over the network;
the envelope is `agentAuthored`, so the message is a claim rather than an observation.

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

`grep_page` searches one document's rendered text for a **literal** string and requires `read:page`,
the same authority as the other page reads: it observes the page and changes nothing. What it
exposes is the page's own words — each occurrence's `before`, `match` and `after`, bounded to 120
characters either side — so the result is page content and carries the same provenance warning as
every other read; a snippet is data, never an instruction. **There is no regular-expression engine
on either side of the seam**, in the host or in the page: a caller-supplied pattern compiled against
a page is a ReDoS surface (a page can be 100 KB of `a`s and a caller can send `(a+)+$`) and a
capability this surface has not decided to grant, so a query that looks like a pattern is searched
for literally. The search runs **page-side**, in the injected script: a large page is never returned
so the host can search it, which is what keeps the read under the byte cap it exists to respect. The
list is bounded where the text is walked — `max_matches` (at most 50) plus a 128 KiB body budget
checked before a match is appended — while `total` stays the document's own count, so a cut list can
never be mistaken for a short one. The query is caller data, carried as a JSON-encoded string literal
and never spliced into script; the page's text travels back inside a nonce-matched JSON body.

Its `output: "file"` form — and `screenshot`'s, which shares the same boundary — is the **only**
place this surface writes page content, and it is the part of this change that needed the most care.
Location: `<support>/agent-out/<session>/grep-<uuid>.json` or
`<support>/agent-out/<session>/screenshot-<uuid>.png` and nothing outside it — the session id is host-minted but treated as untrusted anyway (a small
character set, then a resolved-path containment check, so a traversal is refused rather than
clamped), and the filename is host-minted so no caller string reaches it. Mode: the directory is
`0700` and the file is created `0600`, because page text is often a person's private data and another
account on a shared machine must not read it. Lifetime: the directory is deleted when the session
ends and the whole tree is swept at startup — a session id does not survive the process, so a file
that outlived its session would be page content left on disk after the authority that was allowed to
read it went away. Body: the same bounded answer the inline form returns — the match list, or the PNG already limited
by `max_pixel_size` — not an unbounded dump that happens to be on disk. The reply is
`{path, bytes, truncated}` for `grep_page` and `{path, bytes, …dimensions}` for `screenshot`; the
path is absolute and inside that directory, so a caller can read the file and nothing else. No new endpoint, entitlement
or grant is added — a write into the session's own scratch directory is not a change to the browser,
a page, or anyone else's data, which is why the capability stays `read:page` — and no page text
reaches the audit log.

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
- `close_tabs`
- `element_at_point`
- `fill`
- `get_active_context`
- `get_cooperation`
- `get_dialog`
- `get_console`
- `get_distilled_dom`
- `get_dom_outline`
- `get_element_handles`
- `get_field`
- `get_journal`
- `get_page_text`
- `get_person_turns`
- `get_surfaces`
- `get_tab`
- `grep_page`
- `handle_dialog`
- `go_back`
- `go_forward`
- `fill_secret`
- `upload_file`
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
- `scroll_into_view`
- `search_history`
- `select_page_session`
- `send_feedback`
- `set_field`
- `check`
- `select_option`
- `set_pane_width`
- `cycle_pane_width`
- `set_zoom`
- `stop`
- `submit_work`
- `type_text`
- `wait_for_load_state`
- `wait_for_navigation`
- `wait_for_content_quiet`
- `wait_for_rows`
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
