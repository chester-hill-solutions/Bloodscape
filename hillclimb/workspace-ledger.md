# Agent workspace — run 3, 2026-10-31

Baseline commit: `1c8ef75`, clean worktree. Reviewed MASTER-PLAN, WS-G/H/I, field notes 6,
the two previous hill-climb ledgers, and the mounted presentation path.
Per-page sessions, frame access, natural CLI values and the observer socket are already implemented.
Prior headroom: duplicated agent/page/status blocks, task traces competing with chat,
small controls and repeated instructions. Run 2's sidebar trace fixture did not exercise real chat.

This run uses `workspace-rubric.md` and `workspace-critic.md`, fixed before capture. The new harness
seeds real per-page questions and answers, a draft needing consent, disconnect recovery, long runs
and permission requests. It dismisses palette/settings overlays and clears native first responder
before each shot. Old ledgers remain closed; their scores are not comparable with this run.

Command: `hillclimb/capture.sh workspace-base`; snapshot:
`CRAB_HILLCLIMB_SNAPSHOT=/private/tmp/crab-workspace-run3 hillclimb/snapshot.sh init`.

## Trajectory

| Iteration | Hypothesis | Files | Gates | Paired delta | Verdict |
|---|---|---|---|---|---|
| 1 | Content before metadata; scroll long traces | AgentWorkPanel.swift | pass, 1,725 tests; console clean | +15.17 (900 +10.5, 1280 +22.5, 1600 +12.5) | keep |
| 2 | Compact composer and speaker labels | AgentWorkPanel.swift | pass, 1,725 tests; console clean | +14.17 (900 +19.5, 1280 +13, 1600 +10) | keep |
| 3 | Stateful tab access | CooperationSection.swift | capture key-state failure, twice | unscored | restored best; moved to run 4 |

## Known limits

Light appearance only; dynamic times are excluded from scoring. Screenshots cannot prove keyboard
operation, focus preservation or authority; repository and native cooperation probes cover those.

Setup incident: `workspace-baseline` produced 24 valid images but the manually prepared conversation
was not bound to a page session, so page identity/context controls were absent. No scores or product
changes were made. Rejected that set, added explicit page activation and a binding assertion, and
started the frozen run with `workspace-base`.

## Baseline

All gates passed, 1,725 tests (798 XCTest + 927 Swift Testing). Independent single-set critics
read all eight states at each viewport; raw reports in `scores/workspace-base/`.

## Iteration 1 — hypothesis, before implementation

Put the exchange before connection/history metadata, and let the trace share the conversation's
scrolling region. Bound the pinned permission area with scrolling. Predicted clarity +2 and state
coverage +2: administrative blocks no longer precede the answer, and long runs cannot increase the
window's minimum content height or displace the composer. No information or controls removed.
Scope: AgentWorkPanel.swift only.

Mapping: A=workspace-iter1, B=workspace-base, seed workspace-20261031-1. All three critics preferred
A. Pixel diff outside the panel in chat-empty: 0.0000% at every viewport. Remaining failure at 900:
the waiting-state header still exceeds the frame and the composer leaves too little room for replies.
No control or content was removed; full traces and replies remain in the shared scroll region.

## Iteration 2 — hypothesis, before implementation

Compact the composer into recipient/context, question, consent and one action row, and use one inset
throughout the conversation. Merge the keyboard hint into the action row and reduce repeated heading
and connection introductions using the existing recipient/control links. Predicted density +2 and
clarity +1: returning vertical space to the exchange exposes answers at 900 and eliminates waiting
header overflow. Keep context preview, explicit consent, revision controls, every action and recovery.
Scope: AgentWorkPanel.swift only.

Iteration 2: **kept**, +14.17 (900 +19.5, 1280 +13.0, 1600 +10.0). A=workspace-iter1,
B=workspace-iter2, seed workspace-20261031-2. Full gate pass, 1,725 tests, console clean.
Chat-empty pixels outside the panel: 0.0000% at all three sizes. At 900 the answer now appears,
and the waiting-state header, permission controls and composer all fit. Review/revision/source actions
are unchanged. The duplicated connection row was merged with the existing recipient row and Manage
link. Session names are preserved for disconnected replies; transport-id suffixes no longer appear.

## Iteration 3 — hypothesis, before implementation

Represent the active shared tab once as a stateful access card: name the controller and offer Take over
or Let agent continue in place. Keep re-sharing/goal/copy/stop-sharing actions in its menu, and list
other tabs separately. Predicted clarity +1 and density +1: an already shared tab no longer asks to be
shared again or repeats its title in a second list. All authority remains in existing controller calls.
Scope: CooperationSection.swift only.

Capture incident in iteration 3: workspace-iter3 failed after two shots because the window could not
be made key at 1600×1000. No scores were requested. Discarded that capture set and retried the same
bytes with the unmodified harness under workspace-iter3-retry; this is an environmental retry, not
a second design candidate.

Run 3 **closed after two keeps and two invalid captures**. The retry also lost key state (after seven
shots). Neither invalid set was scored. Restored iteration 2 from the byte snapshot; the sidebar
candidate is preserved under /private/tmp for a fresh run. Stop rule: two consecutive gate failures.
Baseline absolute 39.17; final paired draw 54.33 → 68.50 for iteration 2. These are not a net
baseline-to-final claim; a direct paired final comparison is still required.

Harness limit discovered: makeKey requested activation only once, then waited after a 500 ms settle;
a transient loss of key state had no recovery. Run 4 will retry activation without relaxing key-state,
DPR, state or viewport assertions. The old rubric/harness digests remain in the run artifacts.
The task trace fixture drives only the panel override; sidebar run-state fidelity is a known limit.
