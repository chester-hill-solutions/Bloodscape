# Agent mode — the browser-side control surface

**Date:** 2026-11-18. **Status:** implemented; slices 1–5 (activity, pause/resume,
approval queue, sensitive-site gate, end session). Chat remains. This is a supporting design;
[MASTER-PLAN.md](../MASTER-PLAN.md) owns priorities and the next dispatch.
**Related:** `.plan/agent-first-browser-gaps.md` (gap 2), `.plan/harbour-design-target.md`,
`.plan/harbour-feel.md`, `AGENT-SURFACE.md` §6/§12.

## The product stance

Leaders (Atlas, Comet, Edge, Dia) ship two different things under one name: a **model** and a
**control surface**. CrabScape has no model of its own and should not pretend to. An agent connects
over the MCP endpoint; the browser's job is to make that agent **visible, bounded and stoppable**.
That is the whole of agent mode here:

1. the person can see which agent is connected and what it is doing,
2. the person can stop it, immediately and completely,
3. anything risky is approved in the browser, per action, not in the agent's UI,
4. the person can end the session and leave no authority behind.

Chat is *later* and optional: an in-app composer only makes sense once a model backend exists. The
current "Codex" column is a placeholder; it should read as a session surface, not as a chat app that
silently does nothing.

## What exists today (reconciled 2026-11-23)

| Piece | State |
|---|---|
| Grant and capability check | explicit at launch (`--agent-read`, `--agent-journey`, `--agent-interaction`); `PolicyEngine` denies anything outside the grant |
| Tab authority | connection-owned tabs only; foreign profile/space/tab refused |
| Page interaction | 20 executable tools in `crabscape` (6 sidebar reads + `capabilities`, tab open/navigate/wait, page text, DOM outline, handles, click, fill, scroll, scroll_into_view, screenshot, select_option, press_key) |
| Audit | per call: tool, target ids, outcome, argument digest; values never logged |
| UI | connection count, Pause/Resume, End session, live 20-row content-free activity feed; draft composer and `Send` remain disabled until a model backend exists |
| Approvals | built (`crab-app/src/approvals.rs` + `crab-agent/src/endpoint.rs`): 120 s approval queue with Allow once / Allow for session / Deny + static 23-host sensitive-site gate (native UI pixel/AX capture still open); `ask_user` / `request_permission` remain catalogue-only |
| Pause / stop | Pause/Resume stops and republishes the endpoint without quitting; End session revokes launch authority |

## The surfaces

### 1. Session header (built, tightened)

- Agent label, connection dot, `N own-tab clients` or `No agent connected`.
- A **Pause** control (built). Pause stops the endpoint, closes its sockets, removes discovery and
  clears the feed; Resume republishes the same grant and mode without relaunching the app. A restart
  test covers the stop/publish lifecycle. End session (below) is still the only way to revoke.
- The grant in words under the header on first connect: `read:sidebar, read:page, act:tabs(own),
  act:page`. One line, truncated, with the full list on hover/AX label.

### 2. Activity feed (built)

- The thread region shows the newest 20 **content-free** activity rows from the endpoint: local time,
  outcome badge, tool name.
- Outcomes use the existing kit tones: `allowed` → ok, `denied` → warn, `failed` → danger.
- No arguments, no page text, no selectors: the feed must be safe to show over a shoulder and safe
  to screenshot. The audit digest remains the forensic record.
- Empty state distinguishes "no agent connected" from "agent connected, no calls yet".
- Older entries age out of the endpoint's bounded ring; the file audit stays complete.
- Rows are plain text plus a badge, and carry AX labels (`12:04`, `allowed`, `click`).

### 3. Approval queue (built, P0)

The endpoint parks a call instead of answering it and hands the app an `ApprovalRequest`:

- `PolicyDecision::RequireConfirmation` (L3) and any provider-declared sensitive subject both park
  the call. `ApprovalRequest` carries the tool, capability, origin, page title, the one-line reason
  and a 120 s expiry.
- The app drains new requests on the agent poll and shows one at a time **in the page area** while
  the native CEF view is hidden (the same visibility seam the sign-in review uses):
  - what: human verb ("Click on the page", "Type into a field", "Open a page"),
  - where: origin and page title (never a field value or argument),
  - why: the policy sentence,
  - choices: **Allow once**, **Allow for this session**, **Deny**.
- **Allow for session** is keyed by session id + origin; it never persists across sessions or to
  another origin. **Allow once** always re-asks. L3 requests with no origin are never remembered.
- A decision dispatches with a fresh call budget; a parked call is not counted against the client's
  original 7 s action budget.
- Expiry answers `confirmation_required` ("the approval window closed"); disconnect answers
  `session_ended`; a deliberate **Deny** answers `denied`. None of these claim the action ran.
- Both the request and the outcome land in the audit file and the activity feed.
- Keyboard: Return = Allow once, Escape = Deny. The background page cannot act while the sheet is
  open.

### 4. Sensitive-site gate (P0, policy + UI)

A static origin list (banking, government identity, webmail, health) that forces per-action approval
even when the grant holds `act:page`. The gate belongs in `PolicyEngine` (so it cannot be bypassed by
a different transport) and the sheet explains why. The list ships in the app, is versioned, and is
not user-editable in this slice.

### 5. End session (built, P0)

One control that stops the endpoint, clears the feed, and **revokes the launch grant** until the app
is relaunched with an explicit agent flag. Distinct from Pause: Pause can resume; End clears the
stored support directory and mode, so the header's Resume does nothing afterwards. The app-level
pause/resume test asserts that End cannot be undone by Resume.

## Data flow

```
agent ──MCP──▶ endpoint thread ──policy──▶ [allow] provider (UI thread)
                        │                         │
                        ├── audit file            └── result
                        ├── activity ring ──▶ chat panel (poll)
                        └── approval request ──▶ sheet ──▶ decision
```

- Activity flows endpoint → `State.agent_activity` on the existing main-thread poll; no new thread.
- Approval must not block the UI thread. The endpoint parks the pending call and the app answers
  through a command channel, the same shape as `Command::Initialize`/`Command::Call`.
- The sheet is rendered in Rune above the page, like the profile switcher, not over the native CEF
  view with an AppKit alert.

## Failure modes to design for

| Failure | Expected behaviour |
|---|---|
| Agent disconnects mid-call | action result is `outcome_unknown` if input may have been delivered; feed shows `failed` |
| Person ignores the sheet | call times out, answer is `confirmation_required`, no input delivered |
| Pause during a pending action | cancel the native action, answer `session_ended`/cancelled, clear the sheet |
| End session while the agent reconnects | discovery and socket are gone; reconnect fails honestly |
| Two agents connected | one approval sheet per call, labelled with the session name; no shared "allow all" |
| Ambiguous origin (redirect after approval) | approval binds the origin at request time; a navigation voids it and re-asks |

## Verification

- Unit: policy gate table (sensitive origins, L3 set), approval state machine, activity bound.
- Endpoint: parked call + decision → one result, audit has both entries, timeout denies.
- Native: the packaged verifier covers the interaction verbs and the screenshot refusal. Approval
  parking/deny/disconnect is covered by `crab-agent/tests/approval_contract.rs` against the real
  endpoint and a stub provider; a native approval journey still needs UI automation.
- UI: AX labels for the feed rows and the approval sheet; pixel capture once screen-recording
  permission is available to the harness. Window focus must not be required.

## Slices

1. **Activity feed** — done; endpoint ring + panel rows + bound test.
2. **Pause / Resume** — done; endpoint lifecycle restart with a contract test.
3. **Approval queue** — done; endpoint park/answer, page-area sheet, audit and bounded tests.
4. **Sensitive-site gate** — done; policy list + provider origin resolution + Return/Escape.
5. **End session** — done; stop, clear and drop the stored grant.
6. Composer/chat — not started; it needs a model backend. The draft stays disabled rather than
   shipping a field that cannot send.

## Remaining verification limits

- The approval sheet is contract-tested and compile-checked, not pixel- or AX-verified here; the
  environment denies screen capture and assistive access.
- The native verifier covers the interaction verbs and the `not_displayed` screenshot refusal. It
  does not drive an approval decision end-to-end; that path is covered by `approval_contract.rs`.
