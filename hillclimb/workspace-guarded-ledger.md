# Agent workspace — run 7: guarded simplification (2026-10-31)

User direction: less info text and fewer helpers. [Frozen rubric](workspace-guarded-rubric.md),
[critic prompt](workspace-guarded-critic.md); two iterations / 30 minutes, ≤3 product files.
The guarded harness blocks live input only in the disposable QA window and asserts seeded data,
empty draft and key-window state. No live profile or normal browser is changed.
Baseline: pushed `eca79f1` UI bytes. Earlier candidate bytes are retained separately but are not
accepted until this new fixed comparison passes. Eight states × three fixed window sizes, DPR2/light.

## Baseline

24/24 validated frames, all key windows; chat-empty draft byte counts [0,0,0].
`gate.json`: check pass, console pass, failures [], ok true. Full suite: 1,730 tests.
Independent baseline mean61.42 (900:53.00,1280:64.50,1600:66.75).
Density is highest weighted headroom82.5, then accessibility65.0; all critics identify repeated guidance.

## Trajectory

| Iteration | Mechanism | Files | Gates | Paired score | Verdict |
|---|---|---|---|---|---|
| 1 | Remove duplicate guidance/helpers | AgentWorkPanel, CooperationSection | pass | 61.42→73.42 (+12.00) | keep |
| 2 | Quiet task diagnostics | BrowserTaskTraceView | pass | 73.42→72.00 (−1.42) | revert |

## Iteration 1 — direct conversation and composer

Hypothesis recorded before applying retained candidate bytes: remove repeated instructional text,
status-helper actions already present in the composer, duplicate Manage, and repeated connection
furniture. The page identity/text action becomes one row. Clarity should gain at least one point and
density two points as conversation and direct actions lead. Scope: AgentWorkPanel.swift and
CooperationSection.swift. Source evidence, sending consent, recipient selection, history, saving,
recovery and authority remain; optional instructions use existing tooltips. Stale revision targets
retain an actionable error and cannot enable Send. Native activity labels remain accessible.

Mapping pre-recorded seed `workspace7-draw-1`: A=workspace7-base, B=workspace7-i1.
Gates: {"check":"pass","console":"pass","failures":[],"mode":"iteration","ok":true}.
1,730 tests; all24 images, key/data guards and frozen digests pass. Page pixels: 0% changed at every size.
Paired 900:53.00→68.75 (+15.75),1280:64.50→75.75 (+11.25),1600:66.75→75.75 (+9.00).
**KEPT +12.00**. Small critic: “removes repeated guidance…gives answers, source evidence, recovery
and waiting-task content more visible space”. Essential decisions and recoverability were audited.

An unrelated `FIELD-NOTES-7.md` appeared outside the bound Sources/Package trees during review.
It was read for context, left untouched, and excluded from this work. Captured UI and harness bytes
were unchanged; the surface scope remains the two explicitly recorded files.

## Iteration 2 — readable task history

Hypothesis, before editing: show action history and the stop reason, moving model confidence,
goal/stuck checks and token usage to native hover/accessibility detail. With each step one compact
28-point row and a three-row viewport, the trace should improve clarity/density/polish by at least
half a criterion point each and expose more conversation. Scope: BrowserTaskTraceView.swift only.
All steps, task title, run state, stop reason and metrics remain available; no authority is changed.
The explicit user request for fewer info text drives this information-hierarchy change rather than
the remaining accessibility headroom, which a previous global sizing trial worsened through clipping.

Mapping seed `workspace7-draw-2`: A=workspace7-i2,B=workspace7-i1. Gates pass (1,730 tests,
one product file,24/24 key/data guards, frozen digests match). Unrelated chat images differ by
0–0.02%, confined to incidental right-edge timestamp/scroller paint; empty/draft states are exactly
identical. Every critic found the quieter traces easier to scan, but rejected the lack of a visible
way to inspect the metrics. Native hover/accessibility metadata existed, yet was not discoverable
from pixels. Scores:900 −2.25,1280 −1.00,1600 −1.00; mean −1.42. **REVERTED**.
This is a discoverability finding, not proof that metrics were deleted. Revisit with an explicit
optional details affordance before moving unique task data out of view. Rejected captures removed;
raw scores/diff/gates retained. Run stops at the two-iteration budget. The final UI is iteration1.

## Final visual report

Direct baseline-to-final comparison is iteration1 (not a sum): **61.42→73.42 (+12.00)**.
900:53.00→68.75,1280:64.50→75.75,1600:66.75→75.75; every viewport improves.

| Criterion | Baseline | Final | Delta | Weight |
|---|---:|---:|---:|---:|
| Task clarity | 6.83 | 8.00 | +1.17 | 20 |
| Hierarchy | 5.83 | 7.67 | +1.83 | 15 |
| Density | 4.50 | 7.33 | +2.83 | 15 |
| States | 6.50 | 7.33 | +0.83 | 15 |
| Accessibility | 5.67 | 5.83 | +0.17 | 15 |
| Consistency | 8.00 | 8.00 | 0 | 10 |
| Polish | 6.00 | 7.17 | +1.17 | 10 |

Kept: compact page/text row, removal of duplicate task-helper block, repeated saving/revision/sharing
instructions, duplicate Manage and permission introduction, idle Connected subtitle and disabled
jump helper. Explicit consent and actionable errors remain, including stale revision protection.
Native source/revision, history/save, recovery and authority paths remain available.

Remaining headroom: targeted24-point control treatment; optional diagnostic details with a visible
entry point; a responsive page/sidebar/work-panel layout at900; repeated source-address presentation.
Full keyboard traversal, dark appearance and real-network latency remain outside this visual run.
The final data-guarded comparison supersedes earlier exploratory captures made without input guards.
Full final-tree behavior checks and source evidence are recorded below after field-note reconciliation.

## Final combined-tree verification and field-note follow-up

`./scripts/check.sh`: **ALL GATES PASSED**,1,733 tests (801 XCTest+932 Swift Testing), after the
MCP refusal repair. Three real-process regressions verify named contention, buffered initialization,
and stale-launch refusal protection; README matches the executed count.
`CRAB_CONFIGURATION=debug CRAB_BUNDLE_PATH=dist/CrabScape-HillClimb.app ./scripts/bundle.sh` passed
and verified the signature. Final visual files exactly match the accepted iteration1 snapshot;
frozen harness digests match, and `runs/workspace7-i1/final-source.diff` records the original-to-final UI.
The visual-stage gate remains its original1,730-test record. `final-check.json` records later checks.

`coop-handoff-probe.py --save-relaunch` initially passed every interaction and saved the last draft,
but exceeded the unchanged10-second quit deadline. Evidence:`/private/tmp/crab-coop-handoff-77realvq`.
The old runner discarded sampling errors and named a sample file that did not exist. It now uses
the same bounded `-mayDie` diagnostics as the pane probe, retaining sampler output/status/errors,
without extending the quit deadline or forcing a successful exit.

The retry passed all interaction, focus, consent, context/revision, takeover, fresh-read handback,
background-form, pause and actual quit/relaunch checks. Natural exits:0.44s first launch,0.18s restored
launch. Passive archive restoration and the last saved edit passed; recipients/consent/grants were
not restored. Evidence:`/private/tmp/crab-coop-handoff-yg_95azp`; console clean.
**The intermittent quit stall remains open**, as tracked in `.plan/cef-shutdown-latency.md`.
A passing retry does not establish a fix, and this run had no usable sample to identify its cause.
Logs:`/private/tmp/crab-workspace-final-check.log`,`/private/tmp/crab-workspace-final-bundle.log`,
`/private/tmp/crab-workspace-final-native.log`,`/private/tmp/crab-workspace-final-native-retry.log`.

The user subsequently supplied FIELD-NOTES-7 explicitly. It is retained unchanged and reconciled in
`.plan/field-notes-7.md`: MCP startup contention is fixed; `crab status` already exists; explicit
page reveal and external relay ownership remain open. No relay/service is killed or reconfigured.
The MCP repair occurs after the frozen visual run and changes no visual component bytes.
