# FIELD NOTES 14 — The surface stalls twice, and a real click fires a postback alert

Session: 2026-11-02 → 2026-11-03 UTC. Building 151 Liberalist saved searches (Voting
Association × Current Member, minus X-Not Eligible) by driving the list builder. This note
records only what the browser surface did and what it should do instead; the client-side
driver (CDP harness, Angular `triggerHandler`, checkpointed loop) belongs with the skill.

Two failures looked like one and ate most of the session. They are unrelated.

## 1. The handshake replays the whole audit log, synchronously

Every client connect re-reads `audit.jsonl` and decodes it **entry-by-entry with a date
formatter** before the connection can answer `initialize`. At 19,203 entries / 5.2 MB the
parse outruns the CLI's 30 s budget, so the first and every later attempt fails:

```
crab: could not talk to the browser after 5 attempts: the request deadline expired;
its outcome is unknown. The connection is closed. Inspect the page before retrying
```

`crab status` said healthy; `lsof` showed an accepted socket with no reply; `sample`
pinned the main thread in `AuditLog.load` under `DispatchQueue.main.sync`. The fix in the
field was rotating the log (`mv audit.jsonl …bak`), which made the symptom vanish — but the
next connect re-grows it and the stall returns once the log is big enough.

Why this bites: the client cannot distinguish "slow replay" from "wedged host" (§2), and a
log that grows without bound makes every reconnect slower forever.

The connect path should **not decode the whole file**: read the last N lines only (the
history replay wants the tail anyway), decode lazily, and do it off the handshake's
critical path so a large log never blocks `initialize`.

## 2. A main-thread status-item redraw loop wedges every tool call

Separate from §1, and independent of audit-log size. Under rapid agent connect/disconnect
churn the app's main thread spins in

```
-[NSStatusItem _updateReplicantsUnlessMenuIsTracking:] → _redrawReplicantSnapshot → NSView _viewDidChangeAppearance
```

Every tool call does `DispatchQueue.main.sync` (`AgentSurfaceHost.attachOutcomeAndChange`),
so the moment that loop spins, all tool execution hangs with the same deadline message as §1.
The process stays "running" and `crab status` stays "healthy" (it reads on-disk state, not
the surface — see FIELD NOTES 13 §1 and §5). Recovery is `kill -9` + relaunch.

The status item is CEF's web-app chrome, not project code, so the trigger is churn: each
`crab exec` is a new session, and each connect/disconnect redraws the indicator.

- Tool dispatch should not block on main-thread availability, or the indicator update
  should not redraw on every session event.
- At minimum `crab status`/`doctor` should probe the surface (a liveness `ping`) and report
  "wedged", not "healthy", when tool calls cannot be answered.

## 3. A refused connection crashes the CLI instead of reporting it

When the writer socket is full, `crab repl`/`crab exec` does not print "already serves N
agents" and exit — the process dies:

```
Abort trap: 6   (in connect() → fail() → write to a closed NSFileHandle)
```

Five `crab-*.ips` crash reports in `DiagnosticReports` are this. From the PTY wrapper's side
it presents as `OSError: [Errno 5] Input/output error` on the pty, which is indistinguishable
from the browser having died. A refusal is not a crash: report the slot-full state as a
normal error on stderr and exit non-zero without touching a closed handle.

## 4. A trusted click fires the default action, and the postback raises a blocking alert

The list builder is AngularJS. Its menu item is `<li ng-click="addNewStepOfType(st.ID)">`.
A `click` (or a CDP `dispatchMouseEvent`) is a *real* event, so it runs the handler **and**
the default action; the default posts back and VAN answers with a native `alert()`:

```
An unknown error occurred while processing the search.
```

The alert blocks the renderer: `Runtime.enable` and `Page.navigate` then time out, and the
page looks wedged again. Only `angular.element(li).triggerHandler('click')` — which fires
`ng-click` without the default — works, and that requires JS evaluation (CDP on).

Browser-side lessons:

- A native `alert`/`confirm`/`beforeunload` must be treated as dismissable page state, not
  a wedged page. The surface's `handle_dialog` can accept it, but CDP `Runtime.enable` /
  `Page.navigate` should also auto-handle `Page.javascriptDialogOpening` so a stray alert
  cannot deadlock a driver (this session patched `drive.mjs` to do exactly that).
- The surface should distinguish "click the element's handlers" from "click with the
  browser default action" — the two have different semantics on any app that binds
  `ng-click`/`onclick` and must not be conflated into one `click`.

## Suggested fixes, in cost order

1. Replay only the tail of `audit.jsonl` on connect, lazily, off the handshake path.
2. Treat a native JS dialog as a dismissable surface and expose/handle it on the CDP path.
3. `crab status`/`doctor` probe the surface (liveness `ping`) and report "wedged".
4. CLI: report "writer slot full" as a normal error; never write through a closed handle.
5. Decouple tool dispatch from the main thread's status-item redraw work.
