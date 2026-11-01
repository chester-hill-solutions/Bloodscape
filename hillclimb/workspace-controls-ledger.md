# Agent workspace — run 8: readable actions (2026-11-01)

Current clean starting commit: `06ec437`. User requested another UX hillclimb, then commit and push.
Mounted path verified: BrowserRootView → CooperationSection + AgentWorkPanel → BrowserTaskTraceView.
[Frozen rubric](workspace-controls-rubric.md), [critic prompt](workspace-controls-critic.md).
Eight fixed states × three window frames, DPR2/light; disposable profile and loopback fixture.
Budget: two iterations / 45 minutes; ≤3 product files per iteration. No content or control removal.
Snapshot: `/private/tmp/crab-workspace-run8`. Blind critics: one independent agent per viewport.

## Baseline

Pending capture and full gates. The existing input/data/key-window guards remain unchanged.

Setup incident: the first sandboxed capture could not bind its loopback server and published no
images. The authorized harness was retried with local process permissions. Baseline checks were
started during bundle creation and passed (1,772 tests), but its console gate ran before capture
published app.log. That invocation is setup evidence only, not an accepted gate. The complete gate
will run after validation; future capture/gate steps are sequential. No scored measurement is affected.

## Closed before scoring — appearance mismatch

The first screenshot audit showed dark appearance although the copied rubric specified light.
No baseline score or design decision is accepted. Critics were stopped. Run 9 restarts with a
window-local dark appearance override and a new frozen rubric; run 8 is setup evidence only.
