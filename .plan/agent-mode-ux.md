# Agent mode — the browser-side control surface

**Date:** 2026-11-18. **Status:** design; slices 1 (activity) and 2 (pause/resume) implemented.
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

## What exists today

| Piece | State |
|---|---|
| Grant and capability check | explicit at launch (`--agent-read`, `--agent-journey`, `--agent-interaction`); `PolicyEngine` denies anything outside the grant |
| Tab authority | connection-owned tabs only; foreign profile/space/tab refused |
| Page interaction | click, fill, press_key, select_option, scroll, handles, DOM outline |
| Audit | per call: tool, target ids, outcome, argument digest; values never logged |
| UI | connection count in the chat header; empty thread; draft composer is disabled |
| Approvals | none in the app; `ask_user` / `request_permission` / L3 confirmation are catalogue-only and are refused by the endpoint |
| Pause / stop | only by quitting the app |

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

### 3. Approval queue (next, P0)

The endpoint already classifies some requests as `RequireConfirmation` and refuses them. The next
step is to **ask instead of refusing**:

- `PolicyRequest` gains a stable `approval_id` and the endpoint parks the call instead of answering.
- The app shows a sheet over the page, not a modal alert:
  - what: tool + human verb ("Click a button", "Fill a field", "Open a file URL"),
  - where: origin and tab title (never the field value),
  - why: the policy line that triggered it,
  - choices: **Allow once**, **Allow for this session**, **Deny**.
- Timeout is the call budget (7 s for actions). Timeout = deny, with `confirmation_required` and
  `outcome_unknown` never conflated.
- The decision is audited as its own entry (`approval`, allowed/denied, same digest).
- Keyboard: Return = the focused choice, Escape = Deny. Focus returns to the composer/page after.

Keep the L3 set narrow: file navigation, JavaScript execution, secrets, uploads, and any first
action on a new origin. Do **not** ask per click on a site the person already allowed this session.

### 4. Sensitive-site gate (P0, policy + UI)

A static origin list (banking, government identity, webmail, health) that forces per-action approval
even when the grant holds `act:page`. The gate belongs in `PolicyEngine` (so it cannot be bypassed by
a different transport) and the sheet explains why. The list ships in the app, is versioned, and is
not user-editable in this slice.

### 5. End session (P0)

One control that stops the endpoint, clears the feed, and **revokes the launch grant** until the app
is relaunched with an explicit agent flag. Distinct from Pause: Pause can resume; End cannot.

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
- Native: extend `verify-rust-agent-interaction.py` with a denied L3 call and a paused-session call;
  assert the agent sees `confirmation_required`/`session_ended` and no input was delivered.
- UI: AX labels for the feed rows and the approval sheet; pixel capture once screen-recording
  permission is available to the harness. Window focus must not be required.

## Order

1. **Activity feed** — done; endpoint ring + panel rows + bound test.
2. **Pause / Resume** — done; endpoint lifecycle restart with a contract test.
3. **Approval queue** — policy park/answer + sheet + audit.
4. **Sensitive-site gate** — policy table on top of the queue.
5. **End session** — revoke and clear.
6. Composer/chat only after a model backend exists; until then keep the draft disabled rather than
   ship a field that cannot send.
