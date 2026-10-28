# Hill-climb ledger — agent work panel

| Field | Value |
|---|---|
| Surface | Agent work panel (380 pt cooperation column) + embedded request card, review list, observation block |
| Repo | `/Users/ladmin/WebProjects/crab-browser` |
| Harness | `hillclimb/capture.sh` → `HillClimbCapture` probe → `CGWindowListCreateImage`, 7 states × 3 viewports |
| Viewports | 900×650, 1280×800, 1600×1000 (window frame, points), DPR 2 |
| Data state | disposable `CRAB_SUPPORT_DIR` + frozen fixture on `127.0.0.1:8731` + seeded session/work |
| Rubric | `hillclimb/rubric.md` (frozen) |
| Budget | 8 iterations / 90 minutes (loop clock starts at iteration 1) |
| Decision | keep iff gate passes and Δ ≥ +2.0 |

**Setup findings that changed the binding, recorded here so they are not re-discovered later:**

1. `AgentSessionBar` — the bottom bar the surface was first bound to — is **not mounted** by
   `BrowserRootView`. The cooperation chrome this build actually renders is the 380 pt `AgentWorkPanel`.
   The bar is out of scope for the run; iterating on unmounted code would score zero pixels.
2. The panel is a **single scrolling column**. Requests and the Activity section sit below the fold at
   900×650 and are visible at 1600×1000. This is not a harness defect — it is the first thing the
   critics scored, and it is a candidate target for iteration 1.
3. The worktree is not clean (200+ uncommitted paths, including this surface). Reverts therefore restore
   a byte snapshot (`hillclimb/snapshot.sh`), never `git checkout`.

## Baseline — iteration 0

`iteration 0 | baseline | 33.83/100 | TC 3.67 · VH 3.33 · DR 4.00 · SC 2.67 · A 3.00 · C 4.67 · P 2.33 | hillclimb/runs/baseline/ | GATES PASSED`

| Viewport | Clarity | Hierarchy | Density | States | A11y | Consistency | Polish | Viewport score |
|---|---|---|---|---|---|---|---|---|
| 900×650 | 3 | 3 | 4 | 2 | 3 | 5 | 2 | 31.0 |
| 1280×800 | 3 | 3 | 4 | 3 | 3 | 4 | 2 | 31.5 |
| 1600×1000 | 5 | 4 | 4 | 3 | 3 | 5 | 3 | 39.0 |
| **Run** | **3.67** | **3.33** | **4.00** | **2.67** | **3.00** | **4.67** | **2.33** | **33.83** |

Artifacts: `hillclimb/runs/baseline/` (21 PNGs, `manifest.json`, `run.json`, `gate.json`, `app.log`).
Critic reports: `hillclimb/scores/baseline/`.

**Weighted headroom** — `weight × (10 − score)`, the target order for step 4a:

| Criterion | Score | Weight | Headroom |
|---|---|---|---|
| Task clarity | 3.67 | 20 | **126.7 ← target** |
| State coverage | 2.67 | 15 | 110.0 |
| Accessibility | 3.00 | 15 | 105.0 |
| Visual hierarchy | 3.33 | 15 | 100.0 |
| Density and rhythm | 4.00 | 15 | 90.0 |
| Polish | 2.33 | 10 | 76.7 |
| Consistency | 4.67 | 10 | 53.3 |

**Blind critic evidence (baseline, unedited):**

- 900: "`activity` and `request` are visually identical to `idle` … the three states the rubric cares most about are not actually shown"; "the `Conversation` header sliced by the composer"; "review card's top (`Check result`) and bottom (`View for dock`) cut off"; "small decision pills (~15 pt)"; "faint grey-on-grey helper text".
- 1280: "the parked request is clipped mid-sentence with no approve/deny control on screen"; "Review opens scrolled into the middle of a card with sliced text"; "selected tab ~2.8:1"; "agent picker is a raw default AppKit pop-up".
- 1600: "the 40 pt segmented control dominating every state"; "review/long top card clipped mid-control"; "`long` capture effectively identical to `review`"; "white-on-#9A9A99 selected segment ≈ 2.8:1, `denied` ≈ 1.8:1, timestamps ≈ 2.0:1, ~20 pt action pills".

## Trajectory

Paired blind A/B is the only comparable number: each iteration's "before" is re-scored in the same critic
draw as "after", because sub-agent severity varies between draws (the baseline scored 55.8 in one draw
and 43.2 in another). The single-set baseline (33.83) is therefore an **absolute** reference, not a point
on this trajectory.

| Iter | Criterion | Hypothesis (mechanism) | Files | Gate | Before → After | Verdict | Critic one-liner |
|---|---|---|---|---|---|---|---|
| 0 | baseline | — | — | pass | 33.83 absolute | — | states invisible below the fold; clipped cards; low-contrast pills |
| 1 | Task clarity | Pin the whole pending-request block above the panel's scroll → Approve/Deny visible at every viewport → clarity +2, because at 900/1280 the card rendered below the fold and both critics reported no actions on screen. | 1 (`AgentWorkPanel.swift`) | pass | 55.83 → 63.17 (Δ +7.33) | **revert** — hard gate | "B better at 900 (+17) and 1280 (+10.5), but at 1600 it is worse (67.5 → 62.0): the pinned band costs review and long their first work card." |
| 2 | Task clarity | Pin the request block **only in the Conversation section** → the request is visible without scrolling, while Review keeps its space, because iteration 1's regression was caused by the band persisting into the review section. | 1 (`AgentWorkPanel.swift`) | pass | 43.17 → 51.67 (Δ +8.50) | **keep** | "B is better only because its pending request is fully legible, pinned above the scroll with complete copy and visible Approve/Deny; everything else is identical, so the win is narrow but real." |

### Iteration 1 — reverted, and why the rubric could not decide it

`score.py` returned **KEEP** (Δ +7.33). The brief's hard gates also require *no regression at any of the
fixed viewports*, and 1600×1000 fell 5.5 points. **`rubric.md` omitted that clause** when it transcribed
the brief's gate list — a rubric defect, not a mid-run judgement call. The gate was applied from the
brief; the rubric was **not** edited, and the defect is recorded here rather than patched (editing the
ruler mid-run is the anti-gaming failure). Captures were deleted per the revert rule; the critic JSON and
`decision.json` are kept in `hillclimb/scores/iter-1/` as the audit trail.

## Run incidents

**14:13–14:22 — concurrent edits to the working tree (environment, not harness).**

While iteration 4 was in progress another writer landed a `click_at` feature across the agent/engine
seam. Timeline:

| Time | Event |
|---|---|
| 13:57 | Iteration 3 gate passes (1452 tests) |
| 14:13 | `Sources/AgentSurface/ToolCatalog.swift` modified (+202 lines, `click_at`) |
| 14:15 | Iteration 4 gate **fails**: `cooperationContractsAreExplicit` expects `pageActions == [fill, press_key, scroll]` and the catalog now also exports `click_at`. Not caused by iteration 4 (which touches only `WorkInboxView.swift`). |
| 14:15 | `Tests/AgentSurfaceTests/CooperationTransportTests.swift` updated; the same test passes. The full suite is green again (749 tests, 1453 documented). |
| 14:17–14:19 | Iteration 4 re-captured and gated green — captures valid, 1 loop file + the other writer's files in the bundle |
| 14:21–14:22 | `AgentPageActing.swift`, `EngineTab.swift`, `CefEngineTab.swift`, `BrowserController.swift` modified — the tree moved again **after** iteration 4's gate |

Consequences, recorded rather than papered over:

1. `snapshot.sh revert` is **unsafe** for iteration 4: the snapshot now differs from the tree in five
   files that belong to the other writer. Reverting would delete their work. Iteration 4's own diff is
   therefore reverted by hand (three exact replacements) if the verdict is revert.
2. The scope gate (`≤3 changed files`) now counts their files too, so a fresh `changed` reads 6. The
   loop's own scope is one file; the gate cannot distinguish authorship without a per-iteration file
   list, which the ledger row records explicitly.
3. Iteration 4's `gate.json` was true at 14:18 and is **stale at decision time**. It is kept as evidence
   of what was gated, and the verdict below states which tree it applies to.
4. The run stops here rather than continuing blind: two consecutive gate failures end the loop, and a
   tree that changes between capture and decision makes every later comparison unfalsifiable.



### 1. Score trajectory

See the table above. Two iterations: one rejected (improved the mean, regressed the widest viewport), one
kept (narrower mechanism, no viewport regressed).

### 2. Net delta per criterion (paired baseline → final, worst-case draw)

| Criterion | Baseline | Final | Δ | Weight |
|---|---|---|---|---|
| Task clarity | 4.67 | 6.33 | **+1.67** | 20 |
| Visual hierarchy | 4.33 | 6.00 | **+1.67** | 15 |
| State coverage | 3.33 | 4.67 | +1.33 | 15 |
| Polish | 3.33 | 4.00 | +0.67 | 10 |
| Density and rhythm | 5.00 | 5.00 | 0.00 | 15 |
| Accessibility | 4.33 | 4.33 | 0.00 | 15 |
| Consistency | 5.00 | 5.00 | 0.00 | 10 |
| **Run** | **43.17** | **51.67** | **+8.50** | 100 |

The two largest gains are **Task clarity** and **Visual hierarchy**, both from the same mechanism: the one
state that is *waiting on the person* is now the first thing in the panel instead of the last.

### 3. Kept changes

- `Sources/Features/AgentWorkPanel.swift` — pending request cards are pinned above the Conversation scroll
  (and only there), so a blocked agent is answerable at every viewport without scrolling.

### 4. Reverted changes worth revisiting

- **Pin requests in both sections** (iteration 1). It was the bigger win at 900/1280 (+17 / +10.5) and the
  only reason it failed was that it also occupied Review's space at 1600 (−5.5). The fix that survived is
  narrower. A *better* version is still worth trying: a one-line request banner in Review that expands on
  click — that would keep the 900/1280 win without the 1600 cost. It was not attempted because it changes
  two behaviours in one iteration.

### 5. Remaining headroom

| Criterion | Final | Headroom | What actually blocks it |
|---|---|---|---|
| Accessibility | 4.33 | 85 | 20 pt Approve/Deny pills (< 24 pt), selected segment ≈ 2.8:1, disabled labels ≈ 1.3–2:1, unlabelled icon-only header controls. Fixable, but the contrast tokens live in shared `ChromeColors`, so it exceeds the 3-file scope in one step. |
| State coverage | 4.67 | 80 | `long` is pixel-identical to `review` in both sets; `activity` and `request` are below the fold at 900/1280; the panel has no empty state of its own. This is **information architecture, not styling** — three iterations have not been spent on it, but it should be escalated rather than ground. |
| Density and rhythm | 5.00 | 75 | Review opens scrolled to the middle of a card (`ScrollViewReader` lands on the request), so the first card is sliced under the tab strip; the Activity log's last row is clipped behind the composer. |
| Task clarity | 6.33 | 73 | The 40 pt segmented control still outweighs everything in the default state; "Needs you / Choose an excerpt" competes with the composer. |

### 6. Final diff and gates

One file, +12 / −1 lines, no content or control removed:

```diff
--- a/Sources/Features/AgentWorkPanel.swift
+++ b/Sources/Features/AgentWorkPanel.swift
@@ -67,6 +67,17 @@
             .labelsHidden().pickerStyle(.segmented).padding(.horizontal, 12).padding(.bottom, 10)
             Divider()
+            // A blocked agent is the one thing this surface is *waiting on the person* for, so in the
+            // Conversation section its card is pinned above the scroll instead of appended to the end of
+            // it: at 900×650 the scroll put "Approve / Deny" below the fold, so a waiting request looked
+            // like an idle panel. Review keeps its own space — the card is not part of that section's job.
+            if !controller.agentActivity.pendingRequests.isEmpty, !controller.isWorkInboxPresented {
+                questions
+                    .padding(.horizontal, 12)
+                    .padding(.vertical, 10)
+                    .background(Color.accentColor.opacity(0.06))
+                Divider()
+            }
             if controller.isWorkInboxPresented {
                 reviewInbox
             } else {
@@ -123,7 +134,6 @@
                         .padding(.horizontal, 12).padding(.vertical, 8)
                         Divider()
                         conversation
-                        if !controller.agentActivity.pendingRequests.isEmpty { questions }
                         Divider()
                         activity
```

Hard gates at the final tree: `./scripts/check.sh` — **PASS** (engine seam, no-ambush self-test, build,
1452 tests, documented count); console gate — **PASS**; 21/21 captures at DPR 2 — **PASS**; scope 1/3
files — **PASS**. Evidence: `hillclimb/runs/iter-2-after/gate.json`.

### 7. Known limits of this run

- **Critic anchoring.** Absolute scores move between sub-agent draws by >10 points on identical images.
  Only within-pair deltas are used for decisions; the trajectory is not an absolute trend line.
- **`long` does not measure long content.** It renders identically to `review`; the truncation behaviour
  the state exists to test is not observable. Fixing it means changing the fixture and re-baselining, which
  the freeze forbids mid-run — it belongs to the next run.
- **Only light appearance** was captured. Dark mode is unscored.
- **The 1600×1000 frame** fits the 1800×1169 desktop; a smaller display would fail the viewport check
  loudly rather than silently shrink the window.

## Final report

### 1. Score trajectory

| Iter | Criterion | Hypothesis (mechanism) | Files | Gate | Before → After | Verdict | Critic one-liner |
|---|---|---|---|---|---|---|---|
| 0 | baseline | — | — | pass | 33.83 absolute | — | states invisible below the fold; clipped cards; low-contrast pills |
| 1 | Task clarity | Pin the whole request block above the scroll → Approve/Deny visible everywhere → clarity +2 (at 900/1280 the card was below the fold). | 1 | pass | 55.83 → 63.17 | **revert** — viewport regression | gained +17/+10.5 at 900/1280, lost 5.5 at 1600 |
| 2 | Task clarity | Same idea, Conversation section only → the request is visible while Review keeps its space (iteration 1's loss came from the band persisting into Review). | 1 | pass | 43.17 → 51.67 | **keep** | "fully legible, pinned above the scroll … the win is narrow but real" |
| 3 | Accessibility | Replace the segmented picker (white on #9A9A99 ≈ 2.8:1, 40 pt) with a 26 pt primary-on-tint switcher → 4.5:1+ and ≥24 pt in all six panel states. | 1 | pass | 53.00 → 57.92 | **keep** | "fixes the two accessibility gates A fails … at the cost of 10 pt of chrome" |
| 4 | Task clarity | Anchor Review to the top of the first card instead of the pre-reorder id → the claim title reads first. | 1 | pass (stale) | 65 vs 56 / 48.5 vs 46 / 51 vs 43.5 | **revert — invalid measurement** | all three critics preferred the new set, but the window was inactive in one run: 96% of the title bar and 85% of the panel differed while page pixels were identical |

Direct final measurement (baseline vs final, same critic draw, all three viewports): **42.33 → 57.83, Δ +15.50**.
Iteration 1's revert, iteration 2's keep and iteration 3's keep were each verified afterwards by pixel diff:
unchanged states were **0.00%** different, title bar **0.00%**, page **0.00%** — those three comparisons are sound.

### 2. Net delta per criterion (direct paired baseline → final)

| Criterion | Baseline | Final | Δ | Weight |
|---|---|---|---|---|
| Task clarity | 4.00 | 6.67 | **+2.67** | 20 |
| Visual hierarchy | 4.33 | 6.33 | **+2.00** | 15 |
| State coverage | 3.33 | 5.00 | +1.67 | 15 |
| Accessibility | 3.67 | 5.33 | +1.67 | 15 |
| Polish | 3.33 | 5.00 | +1.67 | 10 |
| Density and rhythm | 5.33 | 5.67 | +0.33 | 15 |
| Consistency | 6.00 | 6.00 | 0.00 | 10 |
| **Run** | **42.33** | **57.83** | **+15.50** | 100 |

Largest gains: **Task clarity (+2.67)** and **Visual hierarchy (+2.00)** — both from making the one state
that is waiting on the person the first thing in the panel, and from the section switcher no longer
outweighing everything else in a 380 pt column.

### 3. Kept changes

Both are in one file, `Sources/Features/AgentWorkPanel.swift`:

1. **Pending request pinned above the Conversation scroll** (+11/−1). At 900×650 the request used to
   render below the fold, so a waiting agent looked like an idle panel.
2. **Section switcher rebuilt as an explicit 26 pt control** (+33/−10). The native segmented picker drew
   white on #9A9A99 (≈2.8:1) and stood 40 pt tall; the replacement is `primary`-on-tint at ≥4.5:1 with a
   ≥24 pt target, using the app's existing `.plain` button convention.

Final loop diff: **1 file, ≈ +44 / −11 lines**, no content, control or function removed.

### 4. Reverted changes worth revisiting

- **Pin requests in both sections** (iteration 1). The bigger win at 900/1280 (+17 / +10.5), rejected only
  for the 1600 regression (−5.5). Iteration 2 recovered most of it by scoping to Conversation. A one-line
  request banner in Review that expands on click would likely recover the rest.
- **Anchor Review to the top of its first card** (iteration 4). All three critics preferred it, but the
  measurement was confounded (below) and a stale gate cannot be accepted. The change is a 3-line edit to
  `WorkInboxView.revealReadyWork`; it should be the first iteration of the **next** run, re-captured under
  the fixed harness.
- Worth revisiting with a bigger change than the loop allows: **the composer's resting footprint** (~40%
  of the panel height in every state) and **the `long` state**, which renders identically to `review` and
  therefore never tests truncation.

### 5. Remaining headroom (final)

| Criterion | Final | Headroom | What actually blocks it |
|---|---|---|---|
| State coverage | 5.00 | 75 | `long` is pixel-identical to `review` (fixture, not styling); `activity` is below the fold at 900/1280; `empty` has no panel state at all. **Information architecture** — escalate, do not restyle. |
| Accessibility | 5.33 | 70 | Approve/Deny ≈ 16–20 pt, "Choose page context" ≈ 16 pt, log `denied` 1.8:1 / timestamps 2.0:1, unlabelled icon-only header controls. Fixable, but contrast tokens live in shared `ChromeColors`. |
| Task clarity | 6.67 | 67 | The idle panel is still a wall of bookkeeping ("Conversations (0)", "Temporary until saved", disabled "Save on this Mac") above a large composer, with the agent's own status hidden in a disclosure. |
| Density and rhythm | 5.67 | 65 | The pinned band squeezes the status card under it at 900; the composer band slices the "Agent says" line at 1280. |
| Visual hierarchy | 6.33 | 55 | One dominant element is now the request, but in idle the composer still competes with "Needs you". |
| Polish | 5.00 | 50 | Activity's last row clipped behind the composer; mid-word tool-name truncation; orphaned action row under the review list. |
| Consistency | 6.00 | 40 | Third-party-free, but the panel mixes three button weights and two badge styles. |

### 6. Final diff and gates

`Sources/Features/AgentWorkPanel.swift` only — two hunks:

```swift
// 1. after the section switcher, before the section body
// A blocked agent is the one thing this surface is *waiting on the person* for, so in the
// Conversation section its card is pinned above the scroll instead of appended to the end of
// it: at 900×650 the scroll put "Approve / Deny" below the fold, so a waiting request looked
// like an idle panel. Review keeps its own space — the card is not part of that section's job.
if !controller.agentActivity.pendingRequests.isEmpty, !controller.isWorkInboxPresented {
    questions
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.accentColor.opacity(0.06))
    Divider()
}
```

```swift
// 2. replaces Picker(...).pickerStyle(.segmented)
private var sectionSwitcher: some View {
    HStack(spacing: 3) {
        sectionButton("Conversation", selected: !controller.isWorkInboxPresented) {
            controller.openAgentWorkPanel()
        }
        sectionButton("Review", selected: controller.isWorkInboxPresented) {
            controller.openWorkReview()
        }
    }
    .padding(3)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Agent work section")
}
```

and the matching `questions` line removed from inside `conversationWorkspace`'s `LazyVStack`.

**Gates on the final kept tree: PASS** — `./scripts/check.sh` (engine seam, no-ambush self-test, build,
1452 tests, documented count), console gate PASS, 21/21 captures at DPR 2, scope 1/3 files.
Evidence: `hillclimb/runs/iter-3-after/gate.json`.

**Caveat, stated because it is true at hand-off:** the working tree has since been changed by another
writer (`ToolCatalog`, `AgentPageActing`, `EngineTab`, `CefEngineTab`, `BrowserController`). A `check.sh`
run *now* tests their work as well as mine; it is green, but it is no longer the same tree that was gated
for iteration 3.

### 7. Harness defects found (fix before the next run)

1. **Window key state is uncontrolled.** Buttons render grey and the whole AppKit chrome dims when the
   window is not key; CEF page pixels are unaffected. Iteration 4's comparison was destroyed by exactly
   this (96% title-bar / 85% panel difference, 0% page difference). Fix: `NSApp.activate(ignoringOtherApps: true)`
   before each shot, assert `window.isKeyWindow`, record it in the manifest, and fail the run if false.
2. **The `long` state does not measure long content** — identical to `review` at every viewport. Fix the
   fixture (distinct long work item, scroll to it) in the next run's baseline.
3. **Reverts must be scoped per iteration.** Realised mid-run: the snapshot advanced only after a keep,
   so iteration 4's revert had to be done by hand because the tree had also changed under it. The loop
   needs the per-iteration file list it already records, plus a revert that refuses when unlisted files
   differ.
4. **`rubric.md` omitted the brief's "no regression at any viewport" gate.** Iteration 1 was decided by
   the brief, not the frozen file. The next rubric must include it explicitly.
5. **Critic anchoring.** Identical images scored 55.8 in one draw and 43.2 in another. Only within-pair
   deltas are interpretable; three critics per iteration reduce but do not remove this.
6. **Light appearance only**; dark mode was not captured.
