# Agent workspace — run 9: readable task evidence

Run date: 2026-11-01 UTC (2026-10-31 local). Starting commit: `06ec437`.
The user requested another UX hillclimb, then commit and push.

| Binding | Value |
|---|---|
| Mounted surface | BrowserRootView → CooperationSection + AgentWorkPanel → BrowserTaskTraceView |
| Ruler | [Frozen rubric](workspace-actions-rubric.md), [critic prompt](workspace-actions-critic.md) |
| Captures | Eight fixed states × 900×650, 1280×800, 1600×1000 point window frames; DPR 2 |
| States | chat-empty, chat-draft, chat-reply, chat-long, chat-disconnected, task-running, task-long, task-needs-person |
| Data | Disposable profile, loopback fixture, seeded models, input/data/key-window guards |
| Appearance | Dark, fixed and asserted on the disposable capture window |
| Budget | Two iterations / 45 minutes; ≤3 product files per iteration |
| Decision | Paired gain ≥2.0, no viewport regression, all hard gates pass; no content/control removal |
| Snapshot | `/private/tmp/crab-workspace-run9`, exact source bytes |

## Setup and baseline

The product tree started clean. Run 8 was closed before scoring: its copied ruler specified light
appearance, but the first screenshot audit found dark appearance. Its setup record remains in
[the closed ledger](workspace-controls-ledger.md). Run 9 explicitly sets and asserts darkAqua on the
DEBUG-only capture window; ordinary windows keep their existing appearance. The new ruler was frozen
before the new baseline. Its digests match both later attempts.

Baseline `runs/workspace9-base`: 24/24 captures, all key/DPR2/data guards passed. Empty-state drafts
have zero UTF-8 bytes. Full baseline gates passed: 1,772 tests (810 XCTest + 962 Swift Testing),
console clean, no failures. Three independent critics each reviewed all eight states at one viewport.

| Viewport | Absolute baseline score |
|---|---:|
| 900×650 | 55.00 |
| 1280×800 | 70.25 |
| 1600×1000 | 65.50 |
| Mean | 63.58 |

Baseline weighted headroom: density 67.5, accessibility 67.5, clarity 66.7, hierarchy 52.5,
states 50.0, polish 41.7, consistency 18.3. Density and accessibility tie for the first target.
The small critic reported that task trace allocation leaves almost no exchange in task-long;
medium/large critics also identified clipped trace fragments and compact controls.

## Trajectory

Only within-pair scores decide. Absolute scores from different critic draws are not comparable.

| Attempt | Mechanism | Product files | Gate | Paired score | Verdict |
|---|---|---:|---|---|---|
| 1 | Compact steps with labelled, visible metrics | 1 | Fail: autosave deadline | 71.08→73.45 (+2.37) | Revert, hard-gate veto |
| 2 | Independent reattempt of identical design | 1 | Pass | 68.83→71.67 (+2.83) | Keep |

### Iteration 1

Hypothesis, recorded before editing: put labelled confidence, goal and stuck on one visible metadata
line beneath the action, using the full action width and a compact row rhythm. A 90-point history
viewport should show three complete recent single-line steps rather than partial fragments while
retaining scrolling to every step. Predicted density +1, clarity +0.5 and accessibility +0.5 from
named metrics and 10-point metadata. Scope: BrowserTaskTraceView.swift only. No content, metric,
control or function removed; composer and authority controls stay intact.

Pre-recorded mapping, seed `workspace9-draw-1`: A=workspace9-base, B=workspace9-i1.
Paired viewport deltas: 900 +2.25, 1280 +2.55, 1600 +2.30; mean +2.37. All critics preferred
labelled confidence and complete recent rows.

Build, scope, captures and console passed, but the full suite had one issue:
SavedConversationTests.ongoingAnswerAndDraftUpdates reported “debounced answer was not saved” within
its existing three-second deadline. **Reverted regardless of the visual gain.** The raw test log,
gate, source diff, manifest and scores remain in `scores/workspace9-i1`; rejected screenshots were
removed. The visual arithmetic result is retained as `scoringVerdict`; the final verdict records the
gate veto. The unchanged test passed on the restored baseline in 0.272 seconds. This is evidence of
intermittency, not a fix or proof of the cause. No assertion or timeout was changed.

### Iteration 2

Hypothesis, recorded before reapplying: identical compact labelled-metric rows should repeat the
modest clarity/density/polish gain without a viewport regression. Use the remaining iteration to
capture, blind-score and gate a new independent attempt; do not weaken tests or broaden the design.
Scope: BrowserTaskTraceView.swift only. The two-consecutive-gate-failures stop rule still applies.

Pre-recorded mapping, seed `workspace9-draw-2`: A=workspace9-i2, B=workspace9-base. Three fresh,
independent critics read all 16 images at their viewport and received only images and the ruler.

| Viewport | Baseline | Final | Delta |
|---|---:|---:|---:|
| 900×650 | 63.25 | 67.00 | +3.75 |
| 1280×800 | 71.25 | 73.00 | +1.75 |
| 1600×1000 | 72.00 | 75.00 | +3.00 |
| Mean | 68.83 | 71.67 | **+2.83** |

**Kept.** The small critic: “explicitly labels confidence and uses less height for the long trace,
preserving more visible conversation.” All three preferred the final trace; the medium critic found
the former right-aligned numbers a little easier to scan, reflected in the hierarchy tradeoff below.

## Final report

The final comparison above is directly baseline-to-final in one draw; gains are not summed across
attempts. The run stops at its two-attempt budget with one retained design change.

| Criterion | Baseline | Final | Delta | Weight | Final weighted headroom |
|---|---:|---:|---:|---:|---:|
| Task clarity | 7.00 | 7.67 | +0.67 | 20 | 46.7 |
| Visual hierarchy | 7.33 | 7.17 | −0.17 | 15 | 42.5 |
| Density and rhythm | 6.33 | 6.67 | +0.33 | 15 | 50.0 |
| State coverage | 7.33 | 7.67 | +0.33 | 15 | 35.0 |
| Accessibility | 6.00 | 6.17 | +0.17 | 15 | 57.5 |
| Consistency | 8.00 | 8.00 | 0 | 10 | 20.0 |
| Polish | 6.33 | 6.83 | +0.50 | 10 | 31.7 |

Clarity is the largest gain: confidence now has a name rather than an unexplained trailing number.
The long trace displays three complete recent rows instead of an orphaned preceding metric line,
in 18 fewer points. Every step and metric remains reachable by scrolling. Full-width action labels
also have more wrapping room. Conversation, source evidence, consent, recovery and authority actions
are preserved. Diff review confirms no control was removed or keyboard path changed.

### Kept changes and final diff

- BrowserTaskTraceView.swift: +7/−9 lines. One compact step treatment, 10-point index/metrics,
  explicit Confidence label, full-width action text, four-point step spacing, 90-point history cap.
- HillClimbCapture.swift: +7 lines, pre-baseline harness repair. Window-local dark appearance and
  assertion only in the environment-gated DEBUG probe.
- capture.sh: ruler paths now digest this run's frozen rubric and critic prompt.

The snapshot diff is `runs/workspace9-i2/final-source.diff`. The gate scope is one product file;
the harness repair was part of the frozen baseline. Rejected attempt 1 contained the same design;
it was independently retried rather than accepted through a failed gate. No other design was hidden
or combined into the accepted candidate.

### Final verification

Final `gate.json` (nonessential label/time fields omitted):

```json
{"check":"pass","console":"pass","failures":[],"mode":"iteration","ok":true}
```

Full `scripts/check.sh`: **ALL GATES PASSED**, 1,772 executed tests, including the autosave test.
Scope 1/3; 24/24 validated images; frozen harness digests match. Empty/draft images are exactly
0.00000% changed at every size. The center page crop is 0.00000% changed for all six audited states
at every size. All windows were key; no overlay or profile contamination was observed. Source hashes,
raw visual decision and native evidence are in `runs/workspace9-i2/final-check.json`.

Native verification:
`python3 spike/tools/coop-handoff-probe.py --app dist/CrabScape-HillClimb.app --save-relaunch` passed.
It exercised context/selection consent, real external MCP requests and replies, native input at zoom,
Unicode fill, focus-preserving background replies, takeover/handback with fresh reads, person review,
paused authority, saved conversations and actual quit/relaunch. Natural exits took 0.31s and 0.30s;
the last saved edit restored without restoring consent or connection grants. No real model was used.
Evidence: `/private/tmp/crab-coop-handoff-ksjxewpt`; runner log:
`/private/tmp/crab-workspace9-native.log`.

### Remaining headroom and known limits

- Accessibility remains the largest opportunity (57.5): existing small action/consent targets.
  Changes should be targeted so they do not crowd the 900-point window.
- Density (50.0): the persistent composer and two side surfaces leave little room at 900 points.
  A responsive layout decision is needed beyond compacting individual trace rows.
- Clarity (46.7): drafted questions could make the consent prerequisite easier to understand without
  adding repeated helper copy. Empty conversation space remains a separate design question.
- Hierarchy (42.5): grouped metrics are clearer, but losing a right-aligned number column slightly
  reduces numerical scanning. A future layout should preserve the explicit Confidence label.
- Dark appearance only is scored. Relative timestamps are incidental. Sidebar task-state fidelity,
  complete manual Tab/Shift-Tab traversal, and long real-network calls remain unmeasured. Native
  interaction checks cover focus/consent paths but do not establish a full accessibility audit.
- The earlier autosave deadline miss remains recorded; the passing final suite does not fix its cause.
- The native probe passed all assertions, but its app log contains two CEF blink.mojom.WidgetHost
  message-rejection lines. They are retained as diagnostics; the native log is not claimed clean.
  The required frozen screenshot console gates passed on both baseline and accepted final capture.
