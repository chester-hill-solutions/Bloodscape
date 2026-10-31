# Agent workspace — run 4, 2026-10-31

Run 3 stopped after two key-window capture failures. Its two verified changes are the starting UI.
Same eight states, three viewports and weights; new frozen rubric `workspace-recovery-rubric.md`.
Only harness change: retry asynchronous window activation, waiting for settled key state on each
attempt, while retaining the post-settle key assertion. Snapshot `/private/tmp/crab-workspace-run4`.
Budget two design iterations / 45 minutes, at most three product files per iteration.

## Trajectory

| Iteration | Hypothesis | Files | Gates | Paired delta | Verdict |
|---|---|---|---|---|---|
| 1 | Bound trace history | BrowserTaskTraceView.swift | pass, 1,725 tests | +4.00 | keep |
| 2 | One stateful current-tab access card | CooperationSection.swift | pass, 1,725 tests | +4.17 | keep |

## Known limits

Light appearance only. Timestamps excluded from scoring. The task trace fixture seeds the panel
only, so sidebar run-state fidelity is not measured. Keyboard, focus and authority need functional
checks in addition to images. No screenshot score proves that an answer is correct.

## Baseline

24/24 captures and all gates passed (1,725 tests; console clean). Three independent absolute critics:
900 62.0, 1280 70.5, 1600 68.0; mean 66.83. State coverage and accessibility have the most weighted
headroom (60 each). The large and medium critics both identify the unbounded nine-step trace.

## Iteration 1 — hypothesis before implementation

Give step history a bounded scroll area that follows the latest step while retaining the task,
verdict, complete history and footer. Predicted state coverage +1 and density +1: a long run can
coexist with the page conversation rather than occupying its entire initial reading region.
Scope: BrowserTaskTraceView.swift only. No trace data or controls removed.

Iteration 1 **kept**, +4.0 (900 +2.5, 1280 +3.0, 1600 +6.5). A=workspace4-base,
B=workspace4-iter1, seed workspace4-20261031-1. Full gates passed, 1,725 tests, console clean.
The entire chat-empty image is pixel-identical at every size (0.0000% changed); only trace states
changed. Complete history remains scrollable. The attempt to follow the last step did not take effect
in the capture; that behavior needs correction independently of the demonstrated size improvement.

## Iteration 2 — hypothesis before implementation

Represent the active shared tab once as a stateful access card, with Take over / Let agent continue
in place, and retain re-sharing, goal, copy and stop-sharing in its menu. Other tabs keep their list.
Predicted clarity +1 and density +1: an already shared tab no longer asks to be shared again or
repeats its title in a second list. Scope: CooperationSection.swift only.

Iteration 2 **kept**, +4.17 (900 +3.5, 1280 +4.5, 1600 +4.5). A=workspace4-iter2,
B=workspace4-iter1, seed workspace4-20261031-2. Full gates pass, 1,725 tests, console clean.
All three preferred explicit Shared with / Take over. At 900 the access card's button can meet the
scroll boundary; the card title also needs an explicit natural height to resist compression.
Chat-empty page+panel pixels are unchanged (0.0000%) at all sizes. All underlying share, handback,
goal, copy and stop-sharing actions remain available; only the duplicate active-tab list row moved.

Run 4 closed at its two-iteration budget. The task-history and tab-access hypotheses were both kept.
Correctness follow-up before delivery: natural-height access card; native bottom anchoring for step
history; refuse live trace dismissal; bind new browser tasks to the active controllable shared tab.
These are behavior/overflow repairs, not additional styling iterations. They receive regression
coverage and a fresh final capture and direct comparison, rather than an invented per-step gain.

## Native-check finding and repair

The first final CEF handoff probe failed at `external request peer connected`: its peer called
get_person_turns with no page selected, disconnected on noPageSession, and never received a request.
Investigating the current contract exposed the actual personal-page dead end: the notification has
only a request ID, while page/tab selection required browser access, contradicting excerpt-only chat.

Added `select_page_session(turn_id)` for an active/answered request explicitly addressed to that
transport. It binds only the corresponding conversation; the observer still lacks act:page and
cannot select anything. Personal/private excerpt recipients see the captured address and a generic
Shared excerpt title, not live navigation/title or shared-page count. Live page reads and clicks stay
refused, cancelled/expired requests cannot establish authority, and recipient filtering remains exact.
No tab share/control grant is created. The native peer now retains addressed notifications and selects
by request ID before pulling. No native fixture assertion was removed or weakened.

Regression coverage: 3 new routing tests plus expanded existing schema and real-stdio tests; includes
unsent consent, wrong recipient, cancellation/expiry, private excerpts, snapshot metadata after
navigation, and typed foreign-page refusals. Full gates: 1,730 tests (798 XCTest + 932 Swift Testing).
This delivery repair does not alter the visual component bytes used in the final blind comparison.


## Final report — complete

### Direct original-to-final comparison

Both sets were captured with the same repaired, frozen harness and rubric, eight states × three
window frames at DPR 2. For `workspace4-original`, the three UI files were temporarily restored from
the clean starting commit with byte backups and an EXIT restoration trap; no user changes existed
at the start. `workspace-final` includes the overflow/run-state repairs. The later delivery repair
changes no visual component bytes, verified against the accepted snapshot.

A=workspace4-original, B=workspace-final, seed workspace-20261031-final, recorded before images were
viewed. Three independent critics read every state at their viewport. The final number is a direct
paired measurement, **not a sum of earlier deltas**.

| Window | Original | Final | Delta |
|---|---:|---:|---:|
| 900×650 | 32.0 | 69.0 | +37.0 |
| 1280×800 | 36.5 | 78.0 | +41.5 |
| 1600×1000 | 49.0 | 79.0 | +30.0 |
| Mean | 39.17 | 75.33 | **+36.17** |

### Net criterion change and remaining headroom

| Criterion | Original | Final | Delta | Weighted headroom |
|---|---:|---:|---:|---:|
| task_clarity | 4.00 | 8.67 | +4.67 | 26.7 |
| visual_hierarchy | 3.33 | 7.33 | +4.00 | 40.0 |
| density_rhythm | 3.33 | 7.00 | +3.67 | 45.0 |
| state_coverage | 3.00 | 8.00 | +5.00 | 30.0 |
| accessibility | 4.67 | 6.33 | +1.67 | 55.0 |
| consistency | 6.33 | 8.33 | +2.00 | 16.7 |
| polish | 3.33 | 6.67 | +3.33 | 33.3 |

The greatest gains are state coverage and clarity: answers now lead the thread; permissions and the
composer stay in the window; the current tab has one named controller and an immediate Take over.
Accessibility remains the largest measured opportunity: many existing source/history/maintenance
controls are below 24 pt. Empty/draft states still spend too much space on persistence instructions.
At 900 the fixed sidebar and panel leave a narrow page; that needs a responsive layout decision,
rather than another round of decorative changes. Nested trace scrolling and waiting-summary
boundaries remain visible in the evidence and should be tested in the next interaction pass.

### Kept changes

- `AgentWorkPanel.swift` (+41 / −58): content before administration, one recipient/Manage row,
  compact composer, clear You/agent boundaries, source metadata after the answer, bounded requests.
  Medium critic: “presents the exchange and its actions directly”.
- `CooperationSection.swift` (+68 / −17): current tab access represented once, named recipient,
  Take over / Let agent continue, other-tab list; access precedes connection maintenance when connected.
  Natural-height titles and regular-sized actions prevent the small-window access-card compression.
- `BrowserTaskTraceView.swift` (+16 / −4): bounded history, visible scrollbar, native bottom anchor,
  24 pt dismiss target disabled during a run. Small critic: “visibly reaches its final steps”.
- `BrowserTaskPage.swift` (+13 / −1): live trace dismissal cannot clear the one-run guard;
  browser task target is the active shared tab with a connected session and agent control.
- Delivery repair: request-addressed conversation routing, scoped snapshot metadata, no page grant;
  common host/schema and window routing plus regression and native-peer coverage.

No scored design candidate was reverted. The earlier sidebar attempt was discarded after capture
focus failures, then measured in run 4 after fixing the harness. Do not revisit the discarded images
as design evidence. Revisit empty-state information architecture and small control targets next.

### Final gates and native evidence

`./scripts/check.sh`: **ALL GATES PASSED**, 1,730 executed tests (798 XCTest + 932 Swift Testing).
The preview bundle rebuilt and verified its strict signature. Both final visual sets validated all
24 images and had clean console logs. The native cooperation log is also clean.

`python3 spike/tools/coop-handoff-probe.py --app dist/CrabScape-HillClimb.app --save-relaunch`:
**passed**, including exact selection/context consent, real external MCP replies and revisions,
background focus, Unicode input, managed tab opening, page zoom input, takeover/handback, review
without restoring browser writes, page observations, live-form handoff, pause enforcement and a
real graceful quit/relaunch restoring the last saved draft without consent or connection grants.
Evidence: `/private/tmp/crab-coop-handoff-f6_l8_v5/`; runner log:
`/private/tmp/crab-workspace-native-verified.log`. No real model or outside site was used.

The managed-opening fixture was corrected to request a new tab instead of `popup=yes`: current CEF
routing intentionally permits native user-initiated popups for OAuth. Assertions on the managed-tab
case were retained; production popup routing was not changed.

The final visual component bytes match the accepted snapshot. Original bytes from clean commit
`1c8ef75` and the final source diff are recorded in `runs/workspace-final/final-source.diff`;
`final-check.json` records current source hashes and final verification. The earlier `gate.json`
remains the 1,727-test visual-stage record; it is not overwritten to imply it ran later code.

### Known limits

Light appearance only. Relative timestamps are excluded from scoring. Task traces are injected only
into the panel, so sidebar run-state fidelity needs its own fixture. Native checks cover real focus,
consent and input; a complete manual Tab/Shift-Tab traversal of every scrollable control remains owed.
No content, consent, source or revision functionality was removed to improve a score. Scrolling
retains the full request, trace, answer, metadata and action sets. Screenshot scores do not establish
answer correctness, dark-mode contrast, or responsiveness during a long real-network model call.
