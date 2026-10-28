# Ledger — task driver surface (run 2)

A second hill-climb run, on the cheap tier rather than the work panel. The first run's rubric is frozen
and explicitly excludes the sidebar; the trace card did not exist when it was written. This run has its
own ruler (`task-driver-rubric.md`) and its own states.

## Bindings

| Field | Value |
|---|---|
| **Surface** | Sidebar **Ask CrabScape to do this** + the work panel's step trace (`CooperationSection.swift`, `BrowserTaskTraceView.swift`, `AgentWorkPanel.swift` placement) |
| **Run command** | `hillclimb/capture.sh driver-baseline` |
| **Viewports** | `900x650`, `1280x800`, `1600x1000` (window frame, DPR 2) |
| **States** | `task-idle`, `task-running`, `task-done`, `task-stuck`, `task-error`, `task-long`, `task-needs-person` |
| **Budget** | 8 iterations / 90 minutes, max 3 files per iteration |
| **Rubric** | `hillclimb/task-driver-rubric.md` |
| **Decision rule** | keep if `runScore` ≥ +2.0 and no viewport regresses |

## Harness changes from run 1

- The probe's state list and seeding are **replaced** for this run: the seven cooperation-panel states
  are archived in `git` history and in `runs/` of the first run, not kept in the probe. A probe that
  captures both surfaces would double the shots and dilute the critique.
- Traces are injected through the existing `AgentWorkPanelCaptureOverride.forcedTrace` seam (DEBUG-only),
  so a capture needs no key, no network and no page.
- **Window key state** is asserted per shot (`window.isKeyWindow`), fixing defect 1 from run 1. The app is
  brought forward with `NSRunningApplication.activate(options:)` — `NSApp.activate(ignoringOtherApps:)` is
  deprecated on macOS 14 and can be ignored outright — then `orderFrontRegardless()` and `makeKey()`.
  A shot that cannot be keyed fails the run rather than being scored dimmed.
- `task-needs-person` runs **last** so its parked request cannot leak into the other states.
- Still light-appearance only. Dark mode remains an uncaptured gap; the rubric names it, so a dark
  iteration would need its own run rather than a silent edit of this ruler.

## Baseline

Command: `hillclimb/capture.sh driver-baseline`

Score: **pending critique.**

### First look (before scoring, recorded so it cannot be retrofitted)

- The trace card is the only object on this surface that carries the run's *evidence*; the sidebar
  carries only an outcome string. That split is the hypothesis this run tests.
- `task-idle` has to prove the field is discoverable **without** a run in progress — it is the state a
  person sees every day, and the other six are the states they see rarely.
- `task-running` has to look unfinished: a spinner and steps, no verdict. If it reads as done, the whole
  "watch it work" premise fails.
- `task-long` is the stress case: nine steps in a 380 pt column, above a composer that must stay reachable.

## Baseline score — 48.8

Blind, three independent critics (one per viewport), rubric v2. Raw JSON in `scores/driver-baseline/`.

| Viewport | Clarity 20 | Hierarchy 15 | Density 15 | States 15 | A11y 15 | Consistency 10 | Polish 10 | Score |
|---|---|---|---|---|---|---|---|---|
| 900×650 | 4 | 5 | 6 | 6 | 5 | 7 | 4 | **52.0** |
| 1280×800 | 5 | 4 | 6 | 5 | 4 | 6 | 4 | **48.5** |
| 1600×1000 | 4 | 5 | 5 | 5 | 3 | 6 | 5 | **46.0** |

Weighted headroom (`weight × (10 − mean)`): **clarity 113**, accessibility 90, hierarchy 80,
state coverage 70, density 65, polish 57, consistency 37.

### What all three critics saw

1. **The task field reads as disabled.** ~19–20 pt tall, a ~1.8–2.2:1 placeholder, and "Do it" as a
   faint 13 pt link. The blue **Share this tab** button is the loudest thing in the idle state.
2. **The sidebar never reflects the run.** It keeps showing the example placeholder ("find the price")
   while the panel says "Working" / "Goal looks met" — two contradictory answers to "what is it doing".
3. **No result artifact.** "Goal looks met" never says what it found; "what it just did" is a list of
   clicks with no answer.
4. **No forward step.** Running never marks the live step or says what happens next.
5. **"Needs you" is overloaded** — a run verdict and the unrelated page-context prompt share the label.
6. At 900×650 the task block is **below the sidebar fold** (confirmed in the pixels), and the parked
   request card is sliced by the composer.

## Iteration 1 — hypothesis (written before the change)

**Change:** in the sidebar, move the task block **above Connection** when a tab is shared; make the field
a 24 pt bordered control with a bordered **Do it** button; echo the live run in it — the submitted task
text, and `Working… / Done / Stopped / Failed` from `controller.browserTaskTrace`, with **Do it**
disabled while a run is in flight.

**Predicted delta:** clarity **+2**, accessibility **+1**, hierarchy **+1**, state coverage **+1** at every
viewport. Mechanism: the entry point stops being below the fold at 900 (visibility), the sidebar stops
contradicting the panel (one answer to "what is it doing"), and the control stops looking disabled
(24 pt, real button, readable placeholder).

**Scope:** `Sources/Features/CooperationSection.swift` (1 file).

### Iteration 1 — A/B mapping (recorded before scoring)

Coin flip decided **A = `iter1`**, B = the other. Critics see `A_<state>.png` / `B_<state>.png` only;
the mapping is applied when the scores are read, never before.

### Iteration 1 — **KEPT**, +6.75

Paired blind scoring (A = iteration 1, B = baseline; mapping recorded above before scoring):

| Viewport | B | A | Δ |
|---|---|---|---|
| 900×650 | 38.75 | 49.00 | +10.25 |
| 1280×800 | 38.50 | 41.00 | +2.50 |
| 1600×1000 | 41.00 | 48.50 | +7.50 |
| **mean** | **39.42** | **46.17** | **+6.75** |

All three critics chose A. No viewport regressed. The predicted mechanism held: the field is above the
fold at 900 (critic: "the labelled field is visible without scrolling"), and the sidebar now echoes the
run instead of showing the example placeholder.

**Critic anchoring is confirmed again**: the same baseline scored 48.8 in the solo baseline pass and
39.4 in this paired pass. Only the within-pair delta is used from here on.

### What the critics still say (both variants)

1. **The field still reads disabled** — ~1.8:1 placeholder, and "Do it" is a grey pill because an empty
   field disables it. This is now the single most repeated complaint at every viewport.
2. **No result artifact** — "Goal looks met" never states what was found.
3. **Running has no forward step** and no stop control.
4. **"Needs you" is overloaded** by the run verdict and the page-context prompt.

## Iteration 2 — hypothesis (written before the change)

**Change:** make the entry point look like a control: a custom field with a white well, a 4.5:1
placeholder and a visible accent focus ring; **Do it** always enabled and prominent, focusing the field
when it is empty rather than greying out.

**Predicted delta:** accessibility **+2**, clarity **+1** at every viewport. Mechanism: the two lowest
contrast elements on the surface become the two highest, and an always-present primary button answers
"where do I type this?" without requiring the person to infer it from a grey pill.

**Scope:** `Sources/Features/CooperationSection.swift` (1 file).

### Iteration 2 — A/B mapping (recorded before scoring)

A/B is iteration 2 against **iteration 1** (the current best, not the baseline). Coin flip decided
**A = `iter2`**, B = the other.

### Iteration 2 — **KEPT**, +10.83

A = iteration 2, B = iteration 1 (mapping recorded before scoring).

| Viewport | B (iter 1) | A (iter 2) | Δ |
|---|---|---|---|
| 900×650 | 53.00 | 67.00 | +14.00 |
| 1280×800 | 49.50 | 58.00 | +8.50 |
| 1600×1000 | 42.50 | 52.50 | +10.00 |
| **mean** | **48.33** | **59.17** | **+10.83** |

All three critics chose A. The predicted mechanism held exactly: the field stopped reading as disabled
("the white 26 pt bordered field reads unmistakably as an input" at 1600; "the white field and blue Do it
are in charge" at 900), and accessibility rose at every viewport.

**Harness defect found in this pair:** the 1600 `task-needs-person` capture of **B** has the ⌘K palette
open over the page — a stray overlay no state sets. It depressed B's polish score there, so the 1600
delta is inflated. The keep still stands on the two clean viewports (+14.0, +8.5), but the next capture
must dismiss overlays before every shot and fail the run if any is present.

**Current best:** iteration 2, +17.58 over the baseline across the two paired comparisons
(+6.75 then +10.83). Absolute numbers are not comparable across passes; only deltas are.

### What the critics still say after iteration 2

1. **The sidebar row is the same pixels in all seven states.** It echoes the *last* run but never changes
   to Working / Done / Stopped / Failed during a run, so it still disagrees with the panel.
2. **No result artifact.** "Goal looks met" never states the answer that was found.
3. **Developer strings in a person's surface**: `p = 92%`, "Jev answered 401", "goal 10% · stuck 6%".
4. **"Needs you" is overloaded** by the run verdict and the page-context prompt.

## Run status — closed after 2 iterations

Stopped deliberately, not converged: the budget allowed 8, but the work moved to the demo surface (the
pane split cursor and the multi-pane recording). **Result: +17.58 over baseline** across two paired
comparisons (+6.75, +10.83), no viewport regressed in either.

Remaining headroom, recorded so a future run starts from evidence rather than memory:

1. **The sidebar row is the same pixels in all seven states.** It echoes the last run but does not become
   the run: no `Working · step 2`, no `Done`, no `Stop`. Highest weighted headroom by far.
2. **No result artifact.** "Goal looks met" never states what was found.
3. **Developer strings on a person's surface**: `p = 92%`, "Jev answered 401", `goal 10% · stuck 6%`.
4. **"Needs you" is overloaded** by the run verdict and the page-context prompt.
5. **Harness**: dismiss overlays before every shot and fail if one is present (the 1600 B contamination).

The ruler (`task-driver-rubric.md`) and the probe states stay as they were, so a future run can resume
with the same harness.
