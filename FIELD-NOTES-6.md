# crab-browser — field notes, session 6

**Date:** 2026-10-31 · **App:** `dist/CrabScape.app`, relaunched twice during the run (pid 58075, then
86513) · **Client:** none — no MCP client in the driving host again, so the session ran over **CDP**
(`DevToolsActivePort`, IPv4 loopback, port 56457 then 62689) · **CDP:** on in both instances.

**The task:** finish two scheduled campaign emails in NGP VAN, then draft a third in HubSpot — real
production sends to 34k and 549 people, with an audience definition that had to be built in VAN's list
builder (survey response, activist codes, a "targeted emails sent ≥3 this month" exclusion) and a
branded marketing email cloned and edited in HubSpot.

**Verdict in one line:** the browser was never the problem — across two relaunches and several hundred
page loads the engine held up — but the *agent surface* was unreachable for the entire session, so
every load-bearing action happened over CDP and the person was consulted out-of-band.

---

## 1. What the surface would have carried, and didn't get to

| Need | Surface verb | Used instead | Why |
|---|---|---|---|
| find the two apps' tabs | `list_tabs` / `get_tab` | CDP `/json/list` | no client |
| read a page's rendered text | `get_page_text` | `Runtime.evaluate` | no client |
| click a control | `click` / `click_at` | `Input.dispatchMouseEvent` | no client |
| **read a canvas inside an OOPIF** | — | CDP target per frame | no verb exists (N2) |
| **write a hidden model field** | — | `set_field` exists, unreachable | no client, and the repl can't carry spaces (N1) |
| ask the person to log in | `ask_user` | chat message | repl argument parsing (N1) |
| confirm what changed | `screenshot` | `Page.captureScreenshot` (viewport only) | no client, full-page needs a metrics override (N6) |

That table is the finding. In session 5 the same thing happened for a different reason; this time the
cause was the same relay, the same whitespace rule, and the same missing JS verb.

---

## 2. Findings

### N1 — The `crab repl` argument parser still makes the conversation verbs unusable from a shell. (verified, repeatedly)

The machine runs a durable relay (`com.crabctl.driver`) that holds the single client slot with a
`crab repl`. The repl's parser is `trimmed.split(whereSeparator: \.isWhitespace)` — **values may not
contain spaces**, and there is no quoting. So:

```
crab> ask_user question=May-I-enable-DevTools-and-relaunch-CrabScape. options=["Yes","No"]
```

works (hyphens instead of spaces), while the natural sentence fails with `Argument 'is' is not key=value`.
For an agent whose whole job includes asking a human a question, the only available transport turns
every question into CLI-flavoured shorthand. Session 5 noted the same limit; it has not moved.

**Suggestion:** accept a quoted value in the repl (`question="…"`), or let `crab exec` connect while a
repl is attached (read-only verbs at minimum). The repl exists so a session can hold tab ownership; it
should not also be the reason the person cannot be asked anything longer than four words.

### N2 — The OOPIF is where the document lives, twice over. (verified)

Both apps put their real content in a cross-origin frame:

- VAN's Beefree canvas (`app.getbee.io`) — the email's rendered body.
- HubSpot's email canvas (`343172880.hubspotpreview-na3.com`) — where "is this draft empty?" is
  actually answerable.

In both cases the parent page's `innerText` contains none of it, and `document.querySelector` cannot
reach it. Attaching to the frame as its own CDP target and evaluating there works perfectly. This is
the second session in a row where the difference between "the editor is opaque" and "the editor is
readable" was frame addressing, and the surface still has no verb for it.

**Suggestion:** unchanged from N2 last time — `get_page_text` / `get_element_handles` on an OOPIF
target. The CDP work proves the data is one call away.

### N3 — Restarting the browser invalidates every cached coordinate, and the agent gets no signal. (verified, twice)

The app was relaunched mid-session (once by the person, once by me after it had quit). Consequences:

- `DevToolsActivePort` held the **old** port for a while; the first CDP call after restart fails with
  `ECONNREFUSED 127.0.0.1:56457` and looks like "CDP is off".
- The page target id changes (`96056D…` → `250B2C…`), so anything holding a target id breaks silently.
- Tabs that were restored come back with **stable tab ids** in crab's own model — the one identifier
  that survives. That is the right design, and it is exactly what an agent driving over CDP cannot use.

**Suggestion:** `crab status` that reports `running / not running / stale discovery file`, with the pid
and port. Half the failures this session began as "the socket file exists but nothing is behind it".

### N4 — The person contract, again, was the thing that degraded. (verified)

HubSpot had logged out (a restart cleared the session). The correct move is `ask_user`: "HubSpot wants a
login, sign in and I'll continue." That was impossible (N1), so the request went to a chat window — the
exact failure mode session 5 documented as N4. It cost one round trip and it meant the person had to
context-switch into the browser *without the browser asking them to*.

The same shape appeared in VAN twice: the Targeted Email session expired mid-task and the only recovery
is a CRM handoff performed by a human. The browser knew nothing about it.

### N5 — The single-client socket makes "one long job" and "one quick question" mutually exclusive. (verified)

Because the relay holds the socket for the whole session, and because it can only carry space-free
arguments, every ad-hoc call (`crab exec capabilities`, `crab doctor`) returns *"the browser is already
serving another client"*, and the reclaim path (`crab doctor --reclaim --yes`) would kill the very repl
that owns the tabs. There is no read-only second connection.

**Suggestion:** allow a read-only client alongside the writer (status, `list_tabs`, `get_cooperation`),
or let `crab exec --read-only` attach without taking the slot. Diagnosing "is the browser healthy"
should not require ending the session you are diagnosing.

### N6 — Full-page screenshots are still a metrics override away. (verified)

`Page.captureScreenshot` returned the viewport (2400px page → 1200px image) until
`Emulation.setDeviceMetricsOverride` was set. Same as session 5's N5. Also worth noting: `clip`
coordinates are **page** coordinates, not viewport — the naive "iframe rect + 120px" produced a
screenshot of the app chrome instead of the email.

### N7 — Two portals, one login, and no way for the agent to know which one it is in. (verified)

HubSpot served portal `41421574` by default; the campaign is `343172880`. Every URL with the campaign's
portal id silently redirected to the other account's dashboard until the host was changed to
`app-na3.hubspot.com` and `?portalId=343172880` added. Nothing in the browser's model says "this tab is
account A, not account B" — a `get_active_context` that surfaced the site's own account identity would
have saved several minutes and one wrong-account scare.

---

## 3. What held up

- **Two relaunches, several hundred navigations, dozens of full page postbacks** (VAN's WebForms builder
  reloads the whole document per criterion) — no renderer crash, no lost tab, no zombie process.
- **Session restore** brought the tabs back and crab's tab ids stayed stable.
- **Driving while not frontmost** never became an issue; the app was behind a terminal the whole time.
- **Input at coordinates** into Angular controls behaved exactly like a person's click — the failures
  this session were *timing*, not delivery.

---

## 4. What this task needed, ranked

1. **A reachable conversation channel** (N1, N5). Two of the three human interventions this session were
   "log in again". Both should have been `ask_user`, not chat.
2. **Frame addressing** (N2). Both editors are canvases; without frames the surface cannot see the
   document it is supposedly editing.
3. **`crab status`** (N3). "Stale discovery" versus "not running" is the difference between a relaunch
   and an hour of confusion.
4. **A read-only second client** (N5).
5. **`get_active_context` with account identity** (N7).
6. **Full-page screenshot** (N6).

None of these is new work invented by this session — they are N1/N2/N3/N4/N5 restated with a second
day of evidence behind them. That is itself the note: **the same five gaps cost time in back-to-back
sessions**, which is the argument for fixing them rather than annotating them again.

---

## 5. Method

CDP driver (`work/van/drive.mjs`, ~120 lines: `Runtime.evaluate`, `Input.dispatchMouseEvent`,
`Page.captureScreenshot`, `Emulation.setDeviceMetricsOverride`), port read from
`DevToolsActivePort`. Job-specific knowledge — the VAN list-builder recipe, the HubSpot clone-and-patch
sequence — is written up separately in the campaign repo
(`work/van/FIELD-NOTES-2026-10-31.md`), because it is about those apps, not about the browser.
