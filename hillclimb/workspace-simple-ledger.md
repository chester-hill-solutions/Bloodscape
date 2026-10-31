# Agent workspace — run 6: fewer helpers (2026-10-31)

The user explicitly requested “too much info text” and “helpers” be reduced. This starts a new run
with that preference in the frozen [rubric](workspace-simple-rubric.md). Important consent, errors,
sources, recovery and authority stay explicit; repeated instructions and duplicate helpers may go.
Mounted surface and eight states/three sizes are unchanged. Two iterations / 30 minutes, ≤3 files.
Baseline is run 5’s accepted page-text summary. No unscored run-5 candidate is included.

## Baseline

Pending capture. The existing capture activation guard is retained unchanged.

## Trajectory

| Iteration | Mechanism | Files | Gates | Paired score | Verdict |
|---|---|---|---|---|---|

## Iteration 1 — remove duplicate guidance and helpers

User-selected target, recorded before editing: remove the duplicate task-status/helper row, repeated
empty/saving/revision instructions, duplicate Manage control, empty context filler, and the redundant
permission introduction. Keep direct actions and explicit sending consent, errors, quotes, history,
saving, recovery and authority. Reduce the idle connected-agent row to identity without a repeated
Connected subtitle or disabled jump helper. Scope: AgentWorkPanel.swift and CooperationSection.swift.
Predicted clarity +1 and density +2: the conversation/composer explain the workflow directly, and
permission decisions/history receive space formerly consumed by instructions. Optional shortcut and
passage-revision guidance moves to existing tooltips. This reduction is explicitly user-authorized.

## Stop: fixture contamination

Baseline capture/gates passed (1,730 tests); single-set scores were 55.25,67.50,71.25 (mean64.67).
The first candidate also passed compilation/tests/console, but the screenshot audit found literal
stray text “do” in chat-empty at larger sizes. The large critic independently flagged it. All critics
were stopped before scoring; no paired verdict was made and the candidate is not accepted evidence.
This exposes a missing input/data guard in the old native capture harness. The run is closed.
The implementation is retained as reviewable bytes for a new, guarded run; it is not shipped unscored.
