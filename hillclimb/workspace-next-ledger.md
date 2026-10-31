# Agent workspace — run 5 (2026-10-31)

Baseline: `eca79f1`, pushed to origin/main after a fresh 1,730-test check.
Mounted path: BrowserRootView → CooperationSection + AgentWorkPanel → BrowserTaskTraceView,
PersonTaskStatusView, PersonConversationChooser. Four iterations / 60 minutes; ≤3 product files per
iteration. Frozen ruler: [rubric](workspace-next-rubric.md), [critic](workspace-next-critic.md).
Eight states × three fixed window frames, DPR2, light appearance, loopback fixture, disposable profile.
Keep requires mean paired gain ≥2.0, no viewport regression, all gates, and no removed functionality.

The previous run’s final source hashes match the current baseline. The remote had no divergence;
18 local commits including the new workspace commit were pushed before this run began.

## Baseline

`workspace5-base-retry`: 24/24 validated images; `gate.json` reports
`{"check":"pass","console":"pass","failures":[],"mode":"baseline","ok":true}`.
Full check: 1,730 tests. Independent absolute review: 62.92/100 (900:53.50, 1280:65.25, 1600:70.00).
Task clarity and density tie for highest weighted headroom (70.0 each), then accessibility (62.5).

Capture incident: `workspace5-base` stopped after two frames because the native window lost key state.
It was never scored. The unmodified harness retry succeeded; no ruler or product edits were made.

## Trajectory

| Iteration | Target and mechanism | Product files | Gates | Paired score | Verdict |
|---|---|---|---|---|---|
| 1 | Compact composer | AgentWorkPanel | pass | 62.92→64.58 (+1.67) | revert |
| 2 | Compact page-text summary | AgentWorkPanel | pass | 62.92→66.67 (+3.75) | keep |
| 3 | Larger action targets | AgentWorkPanel, PersonTaskStatusView, mounted AgentRequestCard | pass | 66.67→68.08 (+1.42) | revert |

## Iteration 1 — composer rhythm

Hypothesis, before editing: place Clear draft beside Page context and reduce the composer’s internal
gaps from 6 to 4 points. The same controls and instructions will consume roughly 20 fewer vertical
points, improving density by at least one criterion point at 900 while giving every state more chat.
Scope: AgentWorkPanel.swift only. The editor retains its size and consent remains explicit.

Mapping, pre-recorded seed `workspace5-draw-1`: A=workspace5-base-retry, B=workspace5-i1.
Gates: {"check":"pass","console":"pass","failures":[],"mode":"iteration","ok":true};
1,730 tests, one product file. All non-panel pixels were identical (0% at all viewports).
Paired scores: 900 53.50→54.75 (+1.25), 1280 65.25→67.25 (+2.00),
1600 70.00→71.75 (+1.75), mean 62.92→64.58 (+1.67). **REVERTED**, below +2.0.
Small critic: “the long trace consume[s] the visible exchange”. Clear-draft relocation alone did not
create enough space. Critics also noticed empty-editor presentation differences; these were not the
intended mechanism and do not establish a new feature. Raw scores, source diff and gates retained in
`scores/workspace5-i1`; rejected captures removed. Exact baseline bytes restored.

## Iteration 2 — compact page-text summary

Hypothesis, before editing: combine the page identity and shared-text action into one heading row,
with one subordinate line showing attachment status. Replacing stacked Context/This page furniture
with a single page-text summary will improve task clarity and density by at least one point each,
and distinguish added chat text from the separate tab-access control. Scope: AgentWorkPanel.swift.
Every attachment, its stale marker, removal action, page title and error remains visible/reachable.

Mapping, pre-recorded seed `workspace5-draw-2`: A=workspace5-i2, B=workspace5-base-retry.
Gates: {"check":"pass","console":"pass","failures":[],"mode":"iteration","ok":true};
1,730 tests, one product file. Non-panel pixels: 0% changed at all sizes. Frozen harness hashes match.
Paired scores: 900 53.50→57.50 (+4.00), 1280 65.25→69.00 (+3.75),
1600 70.00→73.50 (+3.50), mean 62.92→66.67 (+3.75). **KEPT**.
Medium critic: “adding context distinct from the sidebar’s tab-sharing action”. No unique page,
attachment, source, consent or action information was removed; repeated labels were consolidated.

Review correction: the medium critic initially missed Clear draft. A full-size reinspection located
it in both 2560×1600 images around x1840–1944,y1440–1462; they corrected affected judgments.
The original report is retained as `scores/workspace5-i2/1280x800-original-review.txt`. No hypothesis,
source diff or chronology was supplied. This was a factual correction, not an overridden score.

## Iteration 3 — secondary action targets

Hypothesis, before editing: use the native large control size for compact conversation, saving,
status, permission and sending actions, and a 24-point dismiss target on request cards. Consistent
native targets should improve accessibility by at least one point without losing controls or text.
Scope: AgentWorkPanel.swift, PersonTaskStatusView.swift, AgentSessionBar.swift (mounted request card).

Mapping, pre-recorded seed `workspace5-draw-3`: A=workspace5-i3, B=workspace5-i2.
Gates: {"check":"pass","console":"pass","failures":[],"mode":"iteration","ok":true};
1,730 tests, three product files. Non-panel pixels: 0% changed at all sizes; frozen digests match.
Paired scores: 900 57.50→59.25 (+1.75), 1280 69.00→70.00 (+1.00),
1600 73.50→75.00 (+1.50), mean 66.67→68.08 (+1.42). **REVERTED**.
Accessibility gained 1.67 criterion points but density, state coverage and polish fell. Both permission
choices remained visible, but the card outline clipped and conversation space shrank. Revisit 24-point
secondary targets after fixing the information hierarchy; globally changing native sizes was too coarse.
Raw scores, source diff and gate records retained; rejected captures removed. Exact best bytes restored.

## Iteration 4 — one source summary

Hypothesis, before editing: render source kind and address on one line when they fit, retaining the
existing stacked layout when they do not, and display the metadata once beside matched quotes.
Consolidating repeated addresses will improve density by one criterion point and hierarchy/clarity
by half a point, while preserving the complete address, captured-earlier cue, every quote and action.
Scope: AgentWorkPanel.swift only; no new disclosures or removed source information.

Iteration 4 was not scored. The capture failed key-window validation on its last frame (23/24),
and the user then explicitly redirected the work to removing excessive info text and helpers.
The unscored source-layout candidate was restored to the accepted iteration-2 bytes. Run 5 is closed;
a new rubric will evaluate the user’s requested reduction without treating duplicate helper text
as required content. No invalid or unscored design was kept.

## Final report

The direct baseline-to-best paired comparison is iteration 2: **62.92→66.67 (+3.75)**,
with no viewport regression (900:+4.00, 1280:+3.75, 1600:+3.50). These are not summed deltas.
The final tree exactly matches that accepted snapshot; its 1,730-test, console and capture gates pass.

| Criterion | Baseline | Best | Delta | Weight |
|---|---:|---:|---:|---:|
| Task clarity | 6.50 | 7.33 | +0.83 | 20 |
| Hierarchy | 6.00 | 6.50 | +0.50 | 15 |
| Density | 5.33 | 5.83 | +0.50 | 15 |
| State coverage | 6.67 | 6.83 | +0.17 | 15 |
| Accessibility | 5.83 | 5.83 | 0 | 15 |
| Consistency | 8.00 | 8.00 | 0 | 10 |
| Polish | 6.17 | 6.50 | +0.33 | 10 |

Kept: AgentWorkPanel.swift +15/−33: compact page identity/text action and distinct “Add page text”.
Reverted: composer-only spacing (+1.67) and global larger controls (+1.42), each below threshold.
Unscored: source consolidation, abandoned after a capture validation failure and user steering.

Remaining headroom: helper/status rows repeat what the composer already says (clarity/density),
fixed panel/rail widths crowd the page at 900 (architecture), and small controls still need targeted
24-point treatment (accessibility). Trace metadata starts partway through a row at its inner scroll
boundary. The next run targets the user’s explicit request for less info text and fewer helpers.

Limits: light appearance, frozen local data, incidental relative times, no manual full keyboard walk.
A capture cannot prove focus order, answer correctness or long-network-call behavior. Original review
and factual correction preserved. Native behavior is checked again at the final combined tree.
