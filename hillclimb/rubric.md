# Hill-climb rubric — agent work panel

**FROZEN.** This file was written before the baseline and must not change during the run. Editing the
ruler is not improving the UI (`RUNBOOK.md` §5). If a criterion turns out to be mis-specified, the run
stops and a *new* run starts with a new rubric and a new ledger.

## Surface

The person↔agent cooperation chrome inside the browser window, which this build renders as a **380 pt
panel on the right** (the bottom `AgentSessionBar` exists in the tree but is not mounted by
`BrowserRootView`; iterating on it would be theatre and is out of scope):

- `Sources/Features/AgentWorkPanel.swift` — the person-opened panel (Conversation / Review / Activity)
- `Sources/Features/WorkInboxView.swift` — the review list and work cards
- `Sources/Features/WorkObservationView.swift` — the observation block inside a work card
- `Sources/Features/AgentRequestCard` (in `AgentSessionBar.swift`) — the request card the panel embeds
- `CooperationPanel.swift` where it is presented from the panel
- The panel's own rows: `PersonTaskStatusView`, conversation chooser, composer (only where they are part of
  the panel's layout)

Out of scope for this run: page content, sidebar, tab strip, omnibox, terminal, setup flow, and the
unmounted `AgentSessionBar` chrome. Changes that only make sense by editing those are out of scope, even
if they would raise a score.

## Scoring

Each criterion is scored **0–10 per viewport** by a blind critic that sees images only.

```
viewportScore = Σ (weight × criterionScore)        // max 100
runScore      = mean(viewportScore over all fixed viewports)
```

A criterion score of 10 is described below. A 5 means "competent but visibly unconsidered".

| Criterion | Weight | What 10 looks like on *this* surface |
|---|---|---|
| Task clarity | 20 | A first-time user can name what the agent is doing and what, if anything, is being asked of them, in under 3 seconds, at every viewport. The primary action (answer, approve, review) is unmistakable when one exists. |
| Visual hierarchy | 15 | Exactly one dominant element per state: the request card when one is pending, the task status when idle, the work card when reviewing. Nothing competes with it, including the page beside it. |
| Density and rhythm | 15 | Spacing, type scale and alignment in the panel header, rows, request card, work cards and log read as one system. 11–13 pt text, 4/8 pt spacing steps and 24 pt controls used consistently, not re-invented per row. |
| State coverage | 15 | Empty, idle, active, waiting-on-person, long-content, and disconnected states each look intentional at every viewport. Long titles truncate deliberately; an empty log says so; a parked request is legible. |
| Accessibility | 15 | Text meets contrast in light and dark; focus order is sensible and focus is visible; controls are ≥24 pt; icon-only controls have labels; the bar is operable without a pointer. |
| Consistency | 10 | Reuses `ChromeColors`, the existing 24 pt control size, `.plain` button style, and the label/help conventions of the sidebar and toolbar. No new visual language, no default AppKit styling. |
| Polish | 10 | No clipped or orphaned text, no misaligned edges between bar, cards and panel, no stray dividers, no truncated control labels, no jump between viewports. |

### Why these weights

Task clarity carries 20 because this surface exists to answer "what is the agent doing, and does it need
me?" — a beautiful bar that cannot answer that has failed at its only job. State coverage and
accessibility carry 15 each because a cooperation surface is *mostly* states: the moment one of them is
unconsidered, the person is looking at a surface that is either blank, clipped, or unusable without a
mouse.

## Hard gates (pass/fail; a fail vetoes the iteration regardless of score)

| Gate | How it is checked |
|---|---|
| Build | `./scripts/check.sh` completes; the script's own `build` step passes |
| Typecheck | Same step — Swift compiles the module; no `swiftc` type errors |
| Tests | Same step — full `swift test` suite passes |
| Repo invariants | Same step — engine seam, no-ambush self-test, documented test count |
| Console | `app.log` from the capture run contains no line matching `hillclimb/console-gate.sh` patterns, and the manifest has no probe failures |
| Viewports | All fixed states captured at all fixed viewports, DPR 2, every PNG ≥ 20 kB |
| Scope | ≤ 3 files changed in the iteration; no content, control or function removed to raise a score |

## Fixed conditions

- Viewports (window frame, points): **900×650, 1280×800, 1600×1000**, DPR **2**.
- States, in fixed order: **empty, idle, activity, request, review, long, disconnected** — as defined in
  the `manifest.json` of every run (`intent` per state).
- Data: the frozen fixture in `hillclimb/fixture/`, a disposable profile, the seeded work/session state
  in `Sources/CrabApp/HillClimbCapture.swift`. Identical for every run.
- Harness: `hillclimb/capture.sh` + the probe. Its digest is recorded in each `run.json`.

## Decision rule

```
keep  ⇔  runScore(candidate) − runScore(best) ≥ 2.0   AND every hard gate passes
```

A delta below 2.0 is treated as noise and the change is reverted. A change that fails any gate is
reverted regardless of its score. On revert, the ledger entry stays — a rejected change is a successful
iteration, and the record of what did *not* work is the loop's second product.

## Anti-gaming rules

1. Never edit this rubric, the harness, the viewport list, the state list or the fixture mid-run.
2. Never delete content, hide elements, collapse information or remove functionality to raise Density
   or Clarity. That is a regressed product with a better score.
3. Never cherry-pick a flattering viewport or state. All 21 captures, every iteration.
4. Never batch ideas. One iteration, one variable, one diff.
5. The agent that wrote the change never scores it. The critic sees images and this file only.
6. A change that cannot be explained in one sentence of mechanism is not a hill-climb step.
7. If a criterion is stuck at the same score for three iterations, escalate it as a content or
   information-architecture problem instead of restyling it a fourth time.
