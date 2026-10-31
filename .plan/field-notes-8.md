# Field notes 8 — reconciliation (2026-10-31)

Source: [FIELD-NOTES-8.md](../FIELD-NOTES-8.md). The 178-contact batch exercised only the Crab
surface; no CDP fallback was used. This pass addresses coordination and truthful outcomes without
adding user-facing helper rows.

| Finding | Delivered / remaining |
|---|---|
| N1 dead discovery says running | Fixed. `status` renders `no_browser` / not running from the existing PID check, suppresses dead/stale live-holder and endpoint claims, and adds `browser_running` / `status_current` JSON facts. Raw historical records remain labelled by those facts. A socket responsiveness probe is not added: file-only status remains safe while a writer holds the slot. |
| N2 writer contention / silent reclaim | Existing doctor already displays the holder and requires TTY confirmation, or explicit `--yes` in noninteractive use. Writer contention still fails closed. This pass makes a disconnected CLI repl report the loss and exit. A queue, compare-and-reclaim by holder name, and a graceful displaced-client event remain open; a process killed by the current reclaim cannot receive an event afterward. External relay supervision is outside the browser's process lifecycle. |
| N3 disconnected repl leaves a misleading prompt | Fixed for the CLI. Failed startup never prints a prompt (regression pins existing behavior); later idle disconnect now exits nonzero even with a live stdin writer. Closure is remembered if it races with request setup. A relay must still observe child exit and expose it; opening a FIFO with no reader can still block in the external driver. |
| N4 uninspectable / inconsistent authority | Fixed diagnostics: `get_cooperation.tabs`, `list_tabs.authority` and `get_tab.tab.authority` identify current control and reason, with grant-bounded read/write flags. Refusals name the tab and reason. Also fixed actual ownership drift: `set_field` and `click_at` now claim the same writer and require the same fresh read as other page inputs. Read-only denied writes cannot claim a tab. Automatic recovery of person control or a personal share by another session is deliberately not introduced. |
| N5 native select hang / no character keys | CLI wait is now bounded: ordinary calls 30 seconds, advertised waits plus five seconds, person answers 305 seconds. Expiry closes the connection, reports outcome unknown and stops buffered commands. Native-popup recovery, browser-side cancellation/deadlines, character-key semantics and `select_option` by visible label remain open. Current `set_field` can select by option value without opening the native popup. |
| N6 stale coordinates | Tool guidance now prefers fresh handles for controls and describes `click_at` as point delivery for canvas-style surfaces. Hit-test feedback remains open; no claim that input delivery verifies a website outcome. |
| N7 opaque repeated handles | Open renderer/API work: return id/name identity with a handle, without inventing a universally stable CSS selector. Needs a repeated-row fixture and document-replacement regression. |
| N8 split outline/handle metadata | Open alongside N7: add selector scoping to handle enumeration and verify nested/cross-origin frame behavior. No new overlapping inspection tool is added. |
| N9 verified means only field read-back | Fixed. `set_field` adds `verification_scope: "element_value"`; tool/result/docs explicitly require a fresh page read for website persistence. Corrected an older doc claim that ignored framework events necessarily cause `verified: false`: unchanged DOM can coexist with unsaved framework/server state. |

## Diagnosis and regressions

Ranked checks were stale-file formatting, stale holder state, and socket-close lifecycle. Dead-PID
inspection reproduced the exact N1 contradiction; text rendering used the existence of discovery,
not its classified health. A real host plus CLI child with stdin held open reproduced idle-disconnect
survival. A fake socket that initializes normally and never replies reproduces a stalled tool without
requiring the authenticated VAN page or its native popup. These are distinct claims: bounding the
client does not prove engine cancellation.

Controller tests reproduced missing writer attribution specifically for `set_field` and `click_at`.
Wire tests then exposed a related observer bug: controller authorization ran before policy denial,
allowing a refused write to acquire ownership. The early read-only capability check prevents that
side effect, and response metadata is capped by the same grant. No authority is inferred from page
text, persisted across restart, or expanded to unrelated personal tabs.

Fifteen added regressions cover dead/stale records, real refused/idle/stalled CLI children, deadline
budgets, single-writer attribution, scoped control reasons, wire projection, observer nonmutation,
and field-verification scope. The stalled-call regression waits for the actual 30-second deadline
and proves that a buffered later command never runs. Before/after diagnostics are in
`/private/tmp/crab-field8-{red,green,client-check,authority-red,authority-green,wire-red,wire-green}.log`.

## Next acceptance fixtures

1. Native `<select>` popup followed by keyboard input: reproduce on a scratch CEF page, then design
   cancellable browser-side waits without allowing queued writes after an apparent cancellation.
2. Repeated table rows with duplicate labels and field names: scope handles, return DOM identity,
   verify stale handles after navigation and behavior inside both iframe kinds.
3. Controlled relay supervision: report repl exit and FIFO writer failure promptly. Named reclaim
   needs compare-and-reclaim semantics, not a client-supplied name treated as identity.

## Final validation

- `./scripts/check.sh` passes: 1,748 executed tests (809 XCTest + 939 Swift Testing), engine seam,
  log hygiene, threat-model inventory and no-ambush gates. Final log:
  `/private/tmp/crab-field8-check-final.log`.
- The enriched-refusal regression also pins the person's activity outcome as denied, preserving
  the distinction between a deliberate block and a failure. Its red evidence is
  `/private/tmp/crab-field8-refusal-activity-red.log`; the final full suite passes it.
- A separate signed debug bundle, `dist/CrabScape-FieldNotes8.app`, passes signature/privacy checks.
  The person's normal app bundle and external relay were not replaced or stopped.
- `CRAB_BUNDLE=dist/CrabScape-FieldNotes8.app ./scripts/frame-smoke.sh` passes real CEF main,
  same-origin and cross-origin frame reads, cross-origin field write/read-back with explicit
  `verification_scope`, and a trusted handle click. Log: `/private/tmp/crab-field8-frame-smoke.log`.
- `python3 spike/tools/coop-handoff-probe.py --app dist/CrabScape-FieldNotes8.app --save-relaunch`
  passes cooperation interactions and passive last-edit restoration. Both launches exit naturally
  (0.28s / 0.50s observed wait), without a retry. Retained native evidence:
  `/private/tmp/crab-coop-handoff-2q21ounz`; runner log: `/private/tmp/crab-field8-native.log`.
  This successful run does not close the separately tracked intermittent CEF shutdown issue.

## Native-control follow-up

The subsequent [native-controls pass](native-controls.md) implements explicit JavaScript dialog
read/response, asynchronous tab-bound presentation, direct select-by-label/value, and native picker
routing. It reproduces both reported modal stalls locally and tests responsive recovery through
the Crab surface. This closes N5's semantic select route and the alert/select stall path for new
agent input; it does not claim generic OS-dialog automation or cancellation of an already running
page handler. Rich selector metadata and external relay supervision remain separate work.
