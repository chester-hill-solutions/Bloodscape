# Field notes 5 — remediation plan

Status: **S1–S14 landed 2026-10-29.** 2026-10-29.
Source: [`FIELD-NOTES-5.md`](../FIELD-NOTES-5.md) — a two-hour campaign-email task in NGP VAN's
Targeted Email app, driven over CDP because no MCP client was attached.
Basis: the session's evidence plus a read of the current tree at `1ec488a` (agent surface, engine
seam, CLI, status and discovery files, and the page-verb tests).

**Landed (S1–S14):** `agent-status.json` (mode `0600`, atomic, kernel-reported peer identity),
holder-naming refusal, `crab repl` lease and stdin liveness, `crab doctor [--json]` with exit codes
`0/1/2/3`, `crab doctor --reclaim [--yes]`, `get_field` and `set_field` (fixed scripts, password/file
refusal, `input`/`change`, honest `verified`, selector + SHA-256 in the audit), `list_frames`, and
`frame_id` on the page reads, `wait_for_selector`, `get_field` and `set_field`. Frame handles carry
their frame and clicks add the measured parent-chain offset. **OOPIF measured on the pinned CEF:** a
cross-origin iframe appears in the frame tree, is script-reachable, and its field read/write and
handle click all work. `screenshot` accepts `full_page`; it measures the document, overrides the
device metrics, captures, restores the override in every exit path, and reports `page_height`,
`captured_height` and `is_truncated` (clamped at 16 000 CSS px). Verified live against a scratch
bundle: healthy `0`, held `2`, reclaim frees the slot, the next `crab exec` succeeds, the cross-origin
frame probe passes, and a 3× viewport page returns a taller image;
`./scripts/check.sh` passes with 1,680 executed tests (787 XCTest + 893 swift-testing). CDP attachment is measured from the kernel TCP table (0/1/0 across a client connect/disconnect), the Agent section states the four unmediated states, and `capabilities.unmediated_devtools` carries `audited: false` whenever CDP is on. The VAN-shaped fixture completes create/read/write/verify/delete over the surface, with no CDP, in `scripts/van-surface-smoke.sh` and `VANSurfaceFixtureTests`.

This file turns the six session-5 findings into one ordered workstream. `MASTER-PLAN.md` carries the
summary as **WS-G**; this is the detail. It does not restate the findings — it decides what to build,
in what order, with what acceptance evidence, and what is deliberately left alone.

---

## 1. What the session establishes

1. **The engine and the model held.** Two hours of a heavy AngularJS SPA with a cross-origin canvas,
   several full reloads, deletes, and model surgery produced no crash, lost tab, or renderer restart.
   The browser's core loop is not the problem this plan addresses.
2. **The agent surface did not carry the task.** The load-bearing steps were a hidden
   `textarea` carrying a 15 KB JSON model, its Angular scope, a two-step save, server-side plain-text
   regeneration, and a cross-origin Beefree canvas. Every one was reachable only through
   `Runtime.evaluate` or a second CDP target.
3. **The fallback silently downgraded the human contract.** Over CDP there was no cursor, no audit
   entry, no capability check, no approval prompt, and no provenance tag. The person could not see
   the agent, and the browser did not say so.
4. **The blocker that was the browser's fault was the socket, not the page.** A day-old `crab repl`
   held `agent.sock`; nothing in the browser, CLI, discovery file, or refusal message named it. The
   agent had to become a process detective before it could do any of the above.

So the work splits cleanly:

| Class | Findings | What it needs |
|---|---|---|
| Browser fault | N1, N6 | Observability and a reclaim path — no new page authority |
| Surface gap | N2, N3, N5 | Narrow read/act verbs and one capture option |
| Reporting gap | N4 | A truthful status surface when the transport is outside the boundary |

---

## 2. Constraints

These are not preferences. Each one follows from an existing locked decision or from a finding.

1. **No generic `execute_javascript`.** N3's honest reading is two field verbs, not a script engine.
   The fixed scripts this plan adds interpolate only a minted nonce and JSON-encoded caller values;
   no caller-supplied code crosses into the page.
2. **No change to the default CDP posture.** CDP stays off unless the person turns it on. Nothing
   here makes the fallback easier to enter.
3. **No second mutation path.** `set_field` is a page action under `act:page`, reaches the engine tab
   directly like `click`/`type_text`, and is audited by the same broker. It does not go through the
   undoable controller path because there is no undo entry for a page's own state.
4. **Do not claim to audit CDP.** A DevTools client's actions are outside the surface by
   construction. The remedy is to say so, not to infer an audit from network traffic.
5. **Do not claim OOPIF support before measuring it.** CEF exposes frame identifiers and
   `CefFrame::ExecuteJavaScript`; whether a cross-origin out-of-process iframe appears in
   `get_frame_identifiers` on the pinned build is the first experiment, not an assumption.
6. **Do not claim a framework's model was updated.** `set_field` can set a DOM value and dispatch the
   events a framework normally listens for. Whether AngularJS's `ng-model` (or React's controlled
   input) accepts that is measured by a fixture and reported as `verified: false` when it does not.

---

## 3. Gap register

| ID | Finding | State in the current tree | Severity | Tasks |
|---|---|---|---|---|
| N1 | Single-client holder is invisible; a stale `crab repl` looks like a crash | `AgentSurfaceHost.accept` refuses the second channel and logs one line; the CLI reports "another client" but cannot name it. `AgentSurfaceDiscovery` carries only the app pid/startedAt. `crab repl` holds the socket until stdin ends and has no idle lease. | **P0** — blocks every session that hits it | S1–S4 |
| N6 | Misconfigured MCP client fails as "the browser is broken", silently | `crab mcp` prints a correct snippet, but there is no command that reports socket/client/grants/CDP without taking the slot. `crab` has help/version/mcp/tools/exec/repl only. | **P0** — collapses an hour into one command | S5 |
| N3 | `get_field`/`set_field` missing; hidden field model is unreachable | Page reads are text/DOM/handles/outline/selector; `agentFill` types into editable elements through native input and cannot write a hidden textarea. The engine's read channel is a nonce + console relay, so the read half already has a pattern. | **P1** — the task's write and read paths | S6–S7 |
| N2 | Cross-origin canvas is addressable as its own CDP target; the surface has one document per tab | `CefEngineTab` runs scripts through `CefBrowser.executeJavaScript`, which uses `withMainFrame`; the frame tree is not exposed above the seam. Handles carry no frame identity. | **P1** — canvas editors stay opaque | S8–S10 |
| N5 | Full-page screenshot needs a metrics override | `CefPageCapture` sends `Page.captureScreenshot` with `captureBeyondViewport: false`; only the viewport is returned. `screenshot` has `max_pixel_size` and no `full_page`. | **P2** — evidence quality | S11 |
| N4 | Driving over CDP is invisible to the person, by construction | `agentActivity.sessions` shows MCP sessions; `settings.remoteDebuggingEnabled` is known; nothing detects or reports a DevTools client attached while no MCP session exists. | **P1** — trust | S12–S14 |

---

## 4. WS-G — tasks

Ordering is deliberate: S0 removes the only hard blocker and makes every later session diagnosable.
S1 is the highest task coverage per unit of new authority. S2 and S3 are independent of each other
but share the read-relay plumbing. S4 is reporting and needs the status record from S0.

### Phase S0 — Reclaim and observability (N1, N6)

**Outcome:** a person or agent can answer "who is holding the socket, since when, and how do I get it
back?" without `ps aux | grep crab`, and a stale holder cannot survive indefinitely.

#### S1 — A status record the host maintains

Add a sidecar, `agent-status.json`, next to `agent-surface.json`. `AgentSurfaceDiscovery` stays a
stable map for clients (it changes rarely); status changes with every connection and must not churn
the file clients poll for the port.

Minimum schema:

```json
{
  "schema_version": 1,
  "host": { "pid": 10236, "started_at": "2026-10-27T21:00:00Z" },
  "listener": { "state": "listening", "socket_path": "...", "mode": "0600" },
  "stdio_client": {
    "session_id": "as_...",
    "name": "crab repl",
    "transport": "stdio",
    "peer_pid": 86659,
    "peer_executable": "/.../crab",
    "peer_started_at": "2026-10-28T14:50:21Z",
    "connected_at": "2026-10-28T14:50:22Z",
    "last_request_at": "2026-10-29T09:12:04Z",
    "capabilities": ["read:sidebar", "read:page", "act:tabs(own)", "act:page", "ask:user"],
    "read_only": false
  },
  "http": { "listening": false, "port": 0, "sessions": [] },
  "cdp": { "enabled": true, "address": "127.0.0.1", "port": 54028, "attached_clients": null, "detection": "unavailable" }
}
```

Rules:

- Written `0600`, atomically, in the same support directory resolution the discovery file uses.
- Updated at accept, at `initialize` (when the client's name is known), at disconnect, at every
  HTTP session open/close, and when CDP on/off changes.
- `last_request_at` is throttled (at most once every 5 s) so a chatty client does not turn every tool
  call into a disk write.
- Peer identity is captured from the **accepted fd**, before the channel is closed or handed on:
  `getsockopt(SOL_LOCAL, LOCAL_PEERPID)` for the pid, `proc_pidpath` for the executable, and the
  process start time from `KERN_PROC_PID` (or `proc_pidinfo`). These are kernel-reported and are not
  client-supplied.
- A missing or unreadable status file means "this build does not publish status" — not "no client".
  Readers must distinguish the two.
- No token, no page text, no argument values. Client name is untrusted display text: truncate,
  strip control characters, and never put it in a log unescaped.

**Acceptance:** round-trip a status record with and without a stdio client; an older app build (no
file) is reported as `status_unavailable`; the file is `0600`; killing the app leaves a readable last
snapshot with a dead host pid, and `crab doctor` classifies it as stale.

#### S2 — The refusal names the holder

When `crab` gets `.closed` immediately after `initialize`, read `agent-status.json` and report the
holder rather than a generic "another client":

```
the browser is already serving another client: crab repl, pid 86659
  connected 2026-10-28 14:50 (18h 22m ago); last request 2026-10-29 09:12
  executable /Users/.../crab
  socket /Users/.../agent.sock
  To reclaim: `crab doctor --reclaim` (or Disconnect all in the browser's Agent panel).
```

Fallback when status is unavailable: keep today's message, unchanged. The host's own log line at
refusal should name the same holder.

**Acceptance:** with a live `crab repl`, a second `crab exec capabilities` names the repl's pid and
connect age on the first attempt; after the holder exits, the same command connects immediately. A
status file written by an older build still yields the old message, not a crash.

#### S3 — The repl has a lease and notices a dead stdin

`crab repl` is the only long-lived client created by a person, and it is the one that survived a day.
Before connecting:

- `fstat(0)`: if stdin is a FIFO and `poll` reports `POLLHUP` with no writer, refuse to start and
  print the repair (`crab exec` or give the repl a terminal). A repl attached to a pipe nobody writes
  is not a session.
- Add an idle timeout, default 60 minutes, configurable with `crab repl --idle-timeout <duration>`;
  `--no-idle-timeout` is explicit. On timeout, print why and close the socket.
- In the read loop, treat `readLine == nil` as EOF and exit; do not spin on a dead stdin.
- The intended long-lived bridge (`crab-mcp`) keeps no TTL: it is spawned by the host's client and
  exits with it. A blanket host-side TTL would kill legitimate idle agents and is out of scope.

**Acceptance:** a repl on a FIFO with no writer refuses before connecting (socket remains free); a
repl with a 2-second test timeout exits and frees the slot; `SIGKILL` of the app/client leaves no
process the next session must hunt down beyond the status record.

#### S4 — One explicit reclaim path

Add `crab doctor --reclaim`:

- Reads the status record, confirms the host is alive, and names the holder.
- Refuses if the holder pid is not the app, is not a `crab`/`crab-mcp` executable, or is the caller.
- Asks for confirmation on a TTY; requires `--yes` when not a TTY.
- Sends `SIGTERM`, waits up to 5 s, then reports whether the slot is free. It never kills the browser
  and never sends `SIGKILL` without a second explicit flag.
- The browser's existing **Disconnect all** remains the person-facing path; S2/S13 make the holder
  visible next to it.

**Acceptance:** reclaim terminates a test repl and the next `crab exec` succeeds; refusing a
non-`crab` pid leaves the process untouched; `--json` reports the same facts without prompting.

#### S5 — `crab doctor`

A new CLI verb that **does not connect** (connecting would take or contend for the single slot, and
would be the exact failure it exists to diagnose):

```
crab doctor [--json]
```

Reports, in order:

1. Support directory and discovery path; discovery file present/parseable; host pid alive;
   `startedAt` age.
2. Socket path exists, mode, inode; status record `listener.state`.
3. Attached client: name, peer pid, executable, connected age, last request age, transport, session
   id, granted capabilities, read-only flag.
4. HTTP tier: listening, port, session count; token minted? (never the token).
5. CDP: enabled, address, port, `DevToolsActivePort` contents, attached-client count and detection
   quality (from S12).
6. The one-line repair for whatever is wrong.

Exit codes: `0` healthy; `1` no live browser (missing discovery or dead pid); `2` browser live but
socket contended/unavailable; `3` status/schema stale but browser live. `--json` emits the same facts
as one object for agents and scripts.

**Acceptance:** four scenarios produce four distinct, correct reports — no browser; browser with no
client; browser with a repl holding the slot; browser with a repl plus CDP enabled. `crab doctor`
never occupies the slot: a `crab exec` immediately after it succeeds.

### Phase S1 — Field verbs (N3)

**Outcome:** an agent can read and write the value of a form field, including a hidden one, without
script. `get_field` is `read:page`; `set_field` is `act:page`.

#### S6 — `get_field`

Tool schema: `tab_id`, `selector` (required), optional `max_bytes`, optional `frame_id` (S9).

Returns the field's **own** state:

```json
{
  "selector": "textarea[name=\"messageContent.DragAndDropJson\"]",
  "tag": "textarea",
  "type": null,
  "value": "{\"template\":...}",
  "value_length": 15321,
  "is_truncated": false,
  "checked": null,
  "selected": null,
  "provenance": "pageContent"
}
```

Rules:

- Supported: `input` (text-like, checkbox, radio), `textarea`, `select` (single and multiple).
  `contenteditable` returns `innerText` in v1 but is refused for `set_field`.
- `input[type=password]` is **refused** (`fieldRefused`) — this is the one new value-read path that
  would otherwise be a credential exfiltration primitive. `input[type=file]` is refused too.
- Exactly one match required. Zero → `noSuchField`; more than one → `ambiguousField(count)`, with the
  count; the repair is a more specific selector, not "use the first".
- `max_bytes` bounds the returned UTF-8 value. `value_length` is the field's whole length, so a
  caller can tell a prefix from the whole value. Default 64 KiB, ceiling 256 KiB.
- The value is page-authored (even when the caller wrote it), so the result carries
  `provenance: pageContent` exactly as the text read does.
- Implementation: a fixed script over the existing nonce + console relay, same timeout and same
  `noSuchItem` / `foreignItem` / `notAPage` / `noBrowser` / `timedOut` vocabulary as the other reads.
  The script walks `document` in the requested frame; the nonce and selector are the only
  interpolations, and the selector is JSON-encoded.

**Acceptance:** a fixture page with a 15 KB hidden textarea returns the exact bytes (byte-for-byte),
a truncated read reports `is_truncated: true` and the full length, a password field is refused, an
ambiguous selector names the count, a stale selector after a re-render returns `noSuchField`, and the
top-frame behaviour of every existing read is unchanged.

#### S7 — `set_field`

Tool schema: `tab_id`, `selector`, `value` (required), optional `frame_id` (S9).

Semantics:

1. Resolve exactly one field. Refuse password, file, submit/button/image/reset, and non-form
   elements.
2. Set the value the way the platform does: `input.value` for text-likes, `checked` for
   checkbox/radio, `select.value` (or per-option `selected`) for `select`, `textContent` for
   `contenteditable` only if that is enabled in a later pass.
3. Dispatch `input` and `change` (both bubbling, `composed: true` where supported) once each.
4. Read the field back once and compare with what was written. Return:
   `{selector, tag, type, value_length, events: ["input","change"], verified: true|false, reason?}`.
   `verified: false` is a **successful write that did not stick**, not a silent success and not a
   hard error; the agent must not claim the page accepted it.
5. Cap the value at 256 KiB UTF-8 and refuse larger with the limit named.

Framework honesty: the VAN session wrote the Angular scope directly. This verb deliberately does the
platform-level thing instead. A fixture that binds an AngularJS-style `input` listener and a native
`addEventListener('input')` must show both firing and the read-back matching. If `ng-model` does not
sync from the dispatched event, the result is `verified: false` and the documentation says the
fallback for that page is still CDP — it does not pretend the surface covers it.

Audit: the existing `argumentsDigest` already digests selector + value. Add two optional,
backward-compatible fields to `AuditEntry` for `set_field`: `targetSelector` (caller-authored, capped
and stripped of control characters) and `valueDigest` (SHA-256 of the UTF-8 value). The value itself
is never stored. Older audit files decode with both absent.

**Acceptance:** the 15 KB JSON model round-trips through `set_field` then `get_field` byte-for-byte;
an input listener fires exactly once per event type; the audit record contains selector and digest but
not the value or a substring of it; a write to a password field is refused; a write that a page
immediately rewrites returns `verified: false`; a value over the cap is refused before touching the
page.

### Phase S2 — Frame-addressable reads (N2)

**Outcome:** an agent can see and act inside a cross-origin iframe, including the canvas editor that
made session 5 depend on CDP.

#### S8 — `list_frames`

New `read:page` tool: `tab_id`, optional `max_frames` (default 32, ceiling 128).

Returns, per frame: opaque `frame_id`, `parent_frame_id` (null for the main frame), `name`, `url`,
`is_main`, `is_same_origin_as_top`. The URL is page content and carries `provenance: pageContent`.
The identifier is stable for the frame's lifetime and changes on navigation; it is never a
guessable index.

**Acceptance:** a fixture with a same-origin iframe and a cross-origin iframe lists all three
documents with the right parentage and origin relation; after the iframe navigates, its old id is
gone and the new one is present.

#### S9 — `frame_id` on the reads and acts

- Add optional `frame_id` to `get_page_text`, `get_distilled_dom`, `get_dom_outline`,
  `get_element_handles`, `wait_for_selector`, `get_field`, `set_field`.
- Omitted means the top document, exactly as today. This is the compatibility rule: every existing
  call keeps its current meaning.
- Frame-scoped results describe **that document**: title/url for a distilled read come from the
  frame, and text is the frame's rendered text, not the top page's.
- Unknown or stale `frame_id` → typed `noSuchFrame`, never a silent fall back to the top frame.
- Handles from `get_element_handles(frame_id:)` carry their frame in the registry. `click` and
  `type_text` need no new argument: they resolve the handle's recorded frame and refuse if the frame
  has gone. `click_at` in a frame is deferred (its coordinates are viewport-relative and would need a
  measured frame offset); the tool says so rather than guessing.
- `screenshot` of a frame is deferred for the same reason. A full-page capture is the top document.

**Acceptance:** `get_page_text(frame_id: iframe)` returns the iframe's text and the top read does not
change; a handle read in the iframe can be clicked and its event arrives in the iframe; a frame id
from before a navigation returns `noSuchFrame`; omitting `frame_id` is byte-identical to today's
results on the fixture.

#### S10 — Measure the OOPIF, then freeze the frame identity rules

This is a spike with a stop condition, not an open-ended promise.

1. Build a fixture whose iframe is cross-origin (a second loopback origin is enough) and whose
   content is rendered in a canvas-like structure.
2. Assert `get_frame_identifiers` includes it and that `CefFrame::ExecuteJavaScript` reaches it.
3. If CEF omits OOPIFs from the frame tree on the pinned build, **stop**: document the limit, keep
   same-origin frame support if that works, and say plainly that the canvas editor still needs CDP.
   `AGENT-SURFACE.md` must not advertise OOPIF reads until the measurement passes.
4. If it passes, freeze: frame id is opaque and per-document; panel/frame navigation invalidates it;
   handles are `(tab, frame, document generation, node)`; a report arriving with a stale nonce or
   from an unexpected frame is dropped, not attributed.

Vendor seam: `Vendor/CefSwift/Sources/CefKit/CefBrowser.swift` currently exposes only
`executeJavaScript` (main frame). The wrapper needs a frame-enumerating and frame-addressed execution
API so `CefEngineTab` can stay above CEF and the engine-seam gate keeps holding.

**Acceptance:** the measured note records pass/fail with the pinned CEF version; the fixture test
covers whatever is supported; no test asserts OOPIF support that was not observed.

### Phase S3 — Full-page evidence (N5)

**Outcome:** `screenshot` can return the whole document, or say honestly that it could not.

#### S11 — `full_page`

- Add `full_page: boolean` (default false) to `screenshot`.
- Engine: `capturePNG(fullPage: Bool, timeout:)`. Start from the **measured** session-5 path:
  `Page.getLayoutMetrics` → `Emulation.setDeviceMetricsOverride` with the viewport width and the
  content height → `Page.captureScreenshot` → `Emulation.clearDeviceMetricsOverride`, in a `defer`.
  `captureBeyondViewport: true` is a fallback to test, not the assumed answer.
- Bounds and honesty: cap captured CSS height (proposed 16 000 px) and report
  `page_height`, `captured_height`, `is_truncated`. `max_pixel_size` still bounds the long edge of
  the **delivered** PNG; a tall page downscaled to 1 200 px is allowed, but the result says the
  source was taller.
- Serialize captures per tab so two concurrent calls cannot interleave overrides. A failed capture
  must still clear the override; the acceptance test reads `window.innerHeight` afterwards.
- Result type gains `fullPage`, `pageHeight`, `capturedHeight`, `isTruncated`; existing fields and
  default behaviour are unchanged.
- A page that resizes the viewport itself (a canvas editor) may fight the override. If the measured
  height changes during capture, capture the clamped original and set `isTruncated: true` rather than
  retry forever.

**Acceptance:** a fixture three viewports tall returns an image taller than the viewport with
`full_page: true`; default `full_page: false` still returns the viewport; a 30 000 px page is clamped
and marked truncated; the override is cleared on success and on timeout; `max_pixel_size` still caps
the delivered long edge.

### Phase S4 — Honest fallback (N4)

**Outcome:** when someone drives the browser over CDP, the person can see that the browser is being
driven outside the surface, and the agent can report the same fact.

#### S12 — Measure whether CDP attachment can be observed

No false all-clear. This task produces a measured answer, not an assumption.

1. First check CEF: does any `CefBrowserHost` observer report a **remote** DevTools client, as opposed
   to the in-process `execute_dev_tools_method` results `CefPageCapture` already uses? Record the
   finding. If yes, use it.
2. If not, poll the loopback TCP table (`sysctl` net.inet.tcp, no subprocess) for `ESTABLISHED`
   sockets whose local port is the CDP port. The app's own capture is in-process and opens no TCP
   connection, so any established connection is an external client. Bound the poll to every 5 s and
   only while CDP is enabled.
3. If neither is reliable, `detection: "unavailable"` is the result. The UI then shows the static
   warning in S13 and never claims "no client attached".

**Acceptance:** with a CDP client connected, detection reports at least one client within 10 s; with
none, it reports zero or `unavailable`, never a guess; polling costs no measurable CPU at idle; the
finding is written into `AGENT-SURFACE.md` beside the CDP split.

#### S13 — The browser says it out loud

Add a truthful state to the person's surface and the agent's vocabulary.

Person-facing (Agent section, plus a badge on the existing cooperation dot):

- CDP off: no change.
- CDP on, no MCP session, no client observed: *"DevTools access is on. A local process can drive this
  browser outside the agent surface; those actions are not shown here and are not audited."* With a
  **Turn off DevTools** button.
- CDP on and a client observed: *"A DevTools client is driving this browser outside the agent
  surface. Its actions are not shown here and are not audited."*
- MCP session present **and** a CDP client observed: *"An additional DevTools client is attached.
  Its actions are outside the audit log."* The MCP session does not suppress the warning.
- `detection: unavailable`: the static warning only; never "no client".

Agent-facing: add one object to the `capabilities` tool result:

```json
"unmediated_devtools": {
  "enabled": true,
  "attached_clients": 1,
  "detection": "available",
  "audited": false
}
```

This lets an agent that is about to fall back say so in its own report, instead of discovering the
downgrade after the fact.

**Acceptance:** four state combinations drive four correct strings in a model test (no real CDP
needed); the warning cannot be permanently dismissed; turning CDP off clears it; `capabilities`
reports `audited: false` whenever CDP is enabled; no state ever claims "nothing is attached" when
detection is unavailable.

#### S14 — Documentation, gates, and the evidence artifact

- `AGENT-SURFACE.md`: a section on frames and field values next to the existing page-verb split; the
  fallback-honesty rule; the `doctor` contract; the explicit statement that CDP actions are
  unmediated and unaudited.
- `README.md` document table: add `FIELD-NOTES-5.md` and this plan.
- Gates to update in the same change as each task: `ToolCatalogTests` (schema/default/ceiling
  agreement), `PolicyEngineTests` (capability mapping for every new tool), `AgentVerbSurfaceTests`
  (new acting/read verbs and the mutation map), `AuditLogTests` (old records still decode; digest not
  value), `UnixSocketChannelTests` (status/peer identity), `AgentSurfaceDiscoveryTests` (status
  round-trip and missing-file distinction), `CrabCLIKitTests` (doctor flags and exit codes),
  `PageReadTests` / `PageActingTests` (top-frame regression, fields, frames), and a screenshot test
  for the override.
- Add one VAN-shaped integration fixture: an AngularJS-style page with a hidden 15 KB textarea behind
  a model, a cross-origin iframe, and a page three viewports tall. The session-5 procedure becomes a
  test that runs over the surface only. CDP is used once, by the S10 experiment, and nowhere else.

**Acceptance:** `./scripts/check.sh` passes with the executed count updated; the VAN-shaped fixture
completes create/read/write/verify/delete without a CDP connection; the only remaining session-5
step that needs CDP is the one S10 explicitly leaves out (if the OOPIF measurement fails).

---

## 5. Sequence and milestones

```
S0 phase ──► S1  S2  S3  S4  S5      reclaim + doctor      (no new page authority)
              │
              ├─► S6  S7             field verbs           (S9 only for frame-scoped fields)
              ├─► S8  S9  S10        frames                (independent of S6/S7)
              └─► S11                full page             (independent; small)
S0 phase ──► S12  S13  S14            honest fallback       (S13 needs S1/S5 status; S12 is a spike)
```

| Milestone | Contents | Exit criterion |
|---|---|---|
| **M-S0 — Reclaimable** | S1–S5 | A held socket is named, doctor explains it without taking the slot, and one command reclaims it |
| **M-S1 — Field-complete** | S6–S7 | The 15 KB hidden-model write/read is done over the surface, with a digest in the audit and an honest `verified` flag |
| **M-S2 — Frame-legible** | S8–S10 | Same-origin frames are read and acted in; OOPIF support is either measured and working or explicitly refused in the docs |
| **M-S3 — Evidence-complete** | S11–S14 | The whole document is capturable or honestly truncated; the person can see an unmediated CDP client; the agent can say so |

S0 is the only milestone that should precede any other work. The frame and screenshot work (S8–S11)
can run in parallel with the field work (S6–S7) if there are two owners; they touch different seams
until S9.

---

## 6. Verification

Each item is a command or a repeatable scenario, not a checklist opinion.

| Check | How | Pass condition |
|---|---|---|
| Build and gates | `./scripts/check.sh` | Seam, log hygiene, no-ambush, build, tests all pass; README count updated |
| Status round-trip | Unit test + a live app with and without a client | `agent-status.json` parses; missing file is `status_unavailable`, not "no client"; mode `0600` |
| Holder refusal | `crab repl`, then `crab exec capabilities` in a second shell | Message names the repl's pid and connect age on the first attempt |
| Reclaim | `crab doctor --reclaim` against a test repl | Repl exits; the next `crab exec` connects; a non-`crab` pid is untouched |
| Doctor never contends | `crab doctor` then `crab exec capabilities` back to back | Both succeed; doctor takes no slot |
| Doctor exit codes | Four states: no app, app/no client, app/repl, app/repl+CDP | `0/1/2/3` as specified; `--json` parses |
| Field read | Hidden 15 KB textarea fixture | Exact bytes; truncation reports the full length; password refused; ambiguous names the count |
| Field write | Same fixture + an AngularJS-style listener | `input` and `change` each fire once; read-back matches; `verified: true` |
| Framework refusal | A field a page rewrites immediately | `verified: false` with a reason; no claim that the page accepted it |
| Audit | Inspect the audit file after `set_field` | Selector and SHA-256 digest present; the value and its substrings absent; old records still decode |
| Frames | Same-origin + cross-origin iframe fixture | `list_frames` has correct parentage; `get_page_text(frame_id:)` reads the iframe; top read unchanged; stale id is `noSuchFrame` |
| OOPIF measurement | Fixture from S10 on the pinned CEF | A written pass/fail, not a guess; docs match the result |
| Full page | 3× viewport fixture and a 30 000 px fixture | Taller than viewport; default unchanged; clamp marked; override cleared after success and timeout |
| CDP honesty | CDP on with no MCP; CDP on with MCP; CDP client attached; detection unavailable | Four correct strings; `capabilities.unmediated_devtools.audited == false`; no false "none attached" |
| Session-5 regression | VAN-shaped fixture, surface only | Create/read/write/verify/delete complete without CDP; only S10's unmeasured case may still need it |

---

## 7. Risks

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| CEF omits OOPIFs from the frame tree on the pinned build | Medium | N2's main case stays CDP-only | S10 is a stop-condition spike; document the limit and do not advertise what was not measured |
| Framework models ignore the dispatched `input`/`change` | Medium | `set_field` does not replace the VAN scope write | `verified` is honest; the fixture measures it; CDP fallback stays documented for that page |
| `set_field` becomes a credential path | Low but severe | Password/secret exfiltration | Refuse `password` and `file`; one new read path, not a general JS bridge; security review sign-off in S14 |
| Full-page capture distorts or fights a responsive page | Medium | Misleading evidence | Metrics override is restored in `defer`; clamp + `isTruncated`; serialize per tab; report source height |
| TCP enumeration is unavailable or too costly | Medium | N4 detection degrades | `detection: unavailable` is a valid, honest state; the static warning remains; no subprocess |
| The status file becomes another stale artifact | Medium | Doctor lies | Host pid + startedAt + socket inode are cross-checked; stale is a distinct exit code |
| A TTL kills a legitimate long-lived agent | Low | Lost work | TTL applies to `crab repl` only; `crab-mcp` is exempt; reclaim is explicit and confirmed |
| New verbs expand the authority surface faster than the gates | Medium | Boundary erosion | Every tool maps through `PolicyEngine` and the verb-freeze test in the same change; S14 is not optional |

---

## 8. Non-goals

- No `execute_javascript` tool, no `evaluate` escape hatch, no `javascript:` navigation.
- No CDP enablement by default; no automatic fallback from a refused socket to CDP.
- No audit of CDP actions, no packet inspection, no attribution of a DevTools client to a session.
- No `set_field` on `contenteditable` in v1; no file inputs; no password fields.
- No frame screenshots, no frame `click_at` coordinates, no cross-origin frame support claim until
  S10 passes.
- No host-side TTL for `crab-mcp`; no forced disconnect without an explicit person or `--reclaim`
  action.
- No attempt to make a canvas editor's saved HTML equal its canvas. N2's second conclusion stands:
  the canvas is not the document, and the report must name `HtmlMessage` (or its equivalent) as the
  artifact a recipient sees.

---

## 9. Mapping back to the session

| Session finding | Ranked ask in `FIELD-NOTES-5.md` §4 | This plan |
|---|---|---|
| N1 — holder invisible | 1. A holder you can see and reclaim | S1–S4 |
| N3 — fields dead | 2. `get_field` / `set_field` | S6–S7 |
| N2 — frames opaque | 3. Frame-addressable reads | S8–S10 |
| N6 — no doctor | 4. `crab doctor` | S5 |
| N4 — silent downgrade | 5. Honest downgrade notice | S12–S14 |
| N5 — viewport screenshot | 6. `full_page` screenshots | S11 |

The measure of success is the same as the field notes' own: the session-5 procedure runs over the
surface, the person can see the agent, and if the agent has to leave the surface, both the browser and
the agent say so.

---

## 10. What is needed to start

- The reclaim phase (S1–S5) needs no decision: it is observability and a confirmed reclaim path.
- The field verbs (S6–S7) need the S9 `frame_id` slot only when frames land; the top-document verbs
  can ship first.
- S10 needs a pinned-CEF experiment, not a product decision.
- S3 needs one product answer: the default repl idle timeout (proposed 60 minutes).
- S12 needs one security answer: is loopback TCP enumeration acceptable in-process, or is the static
  warning the whole of v1?
