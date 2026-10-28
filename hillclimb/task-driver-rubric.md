# Hill-climb rubric — the task driver surface

**FROZEN for this run.** Written before the baseline; editing it mid-run ends the run (`RUNBOOK.md` §5).
This is a **new run with a new ruler**: the first rubric's surface explicitly excluded the sidebar, and
the trace card did not exist when it was written.

## Surface

The cheap tier — a bounded Jev-driven task on a tab shared with an agent:

- `Sources/Features/CooperationSection.swift` — the sidebar's **Ask CrabScape to do this** field, its
  hint, its outcome line, and the shared-tab block it sits under.
- `Sources/Features/BrowserTaskTraceView.swift` — the step trace card.
- `Sources/Features/AgentWorkPanel.swift` — where the trace is placed relative to a pending request,
  the conversation and the composer.

Out of scope: the browser's page content, tab strip, omnibox, terminal, setup flow, and the Review
section. Changes that only score by editing those are out of scope even if they raise a score.

## Scoring

Each criterion is scored **0–10 per viewport** by a blind critic that sees images only.

```
viewportScore = Σ (weight × criterionScore)        // max 100
runScore      = mean(viewportScore over all fixed viewports)
```

| Criterion | Weight | What 10 looks like on *this* surface |
|---|---|---|
| Task clarity | 20 | In under 3 seconds a first-time user can say **what CrabScape is doing, what it just did, and what it will do next**. The task field's purpose is obvious without reading documentation; a finished run's outcome is unmistakable. |
| Visual hierarchy | 15 | Exactly one dominant element per state: the task field when idle, the live step when running, the trace card's verdict when finished, the pending request when one exists. The trace never competes with the request card or the composer. |
| Density and rhythm | 15 | Header, task line, step rows and footer read as one system: 11–13 pt text, 4/8 pt spacing steps, 24 pt controls, aligned numeric columns. A nine-step trace stays scannable. |
| State coverage | 15 | Idle, running, done, stuck, waiting-on-person, error and long runs each look intentional at every viewport. A run with no result must not look finished; a failure must say why; a long trace must not bury the composer. |
| Accessibility | 15 | Text meets contrast in light and dark; the field and the dismiss control are reachable and visibly focused by keyboard; controls are ≥24 pt; the confidence and goal/stuck figures are legible without relying on colour alone. |
| Consistency | 10 | Reuses `ChromeColors`, the 24 pt control size, `.plain` buttons, the sidebar's heading and caption conventions, and the panel's existing card language. No new visual dialect for "a run". |
| Polish | 10 | No clipped or orphaned text, no misaligned edges between the sidebar field, the trace card and the panel, no stray dividers, no jump between viewports. |

### Why these weights

Task clarity carries 20 because this surface's only job is to make a bounded delegation legible: if a
person cannot tell *what it is about to do* before it does it, the feature is a slot machine. State
coverage and accessibility carry 15 each because this surface is mostly states — a trace with no result,
a stuck run, a failure, a nine-step scroll — and each one is a moment where the person decides whether
to trust it again.

## Hard gates (pass/fail; a fail vetoes the iteration)

| Gate | How it is checked |
|---|---|
| Build | `./scripts/check.sh` completes |
| Tests | Same step — full suite passes |
| Scope | The iteration changed **at most 3 files**, all inside the surface |
| No regression | No viewport scores below its baseline; a gain at one width never pays for a loss at another |
| Window key state | Every capture asserts `window.isKeyWindow`; a non-key window dims AppKit chrome and invalidates the comparison |

## Decision rule

Keep an iteration only when `runScore` rises by at least the noise floor (2.0 points, from the first
run's critic-anchoring finding) **and** no viewport regresses. Otherwise revert from the snapshot.
