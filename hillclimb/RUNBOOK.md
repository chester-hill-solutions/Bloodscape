# Hill-climb runbook — agent session bar + work panel

The loop this file operates is defined in the task brief ("Hill-Climb Loop: UI/UX Optimization").
This file is the **binding**, the exact commands, and the division of labour. It is not a summary:
every step below is one command or one sub-agent call, in order.

## 1. Bindings

| Field | Value |
|---|---|
| **Surface** | Agent work panel — the 380 pt cooperation column (`AgentWorkPanel.swift`, `WorkInboxView.swift`, `WorkObservationView.swift`, the embedded request card, `CooperationPanel.swift` where presented). The bottom `AgentSessionBar` is **not mounted** by `BrowserRootView` and is explicitly out of scope. |
| **Repo / path** | `/Users/ladmin/WebProjects/crab-browser` (Swift package, native macOS app, CEF) |
| **Run command** | `CRAB_CONFIGURATION=debug CRAB_BUNDLE_PATH=dist/CrabScape-HillClimb.app ./scripts/bundle.sh`, then the bundle's `Contents/MacOS/CrabApp` with the capture env vars — all wrapped by `hillclimb/capture.sh` |
| **Eval harness** | In-app `HillClimbCapture` probe (DEBUG-only) + `CGWindowListCreateImage` window capture, driven by `hillclimb/capture.sh`; 7 fixed states × 3 fixed viewports = 21 PNGs per run |
| **Viewports** | `900x650`, `1280x800`, `1600x1000` — **window frame** in points, DPR fixed at 2 |
| **Data state** | Disposable `CRAB_SUPPORT_DIR` under `/private/tmp`, frozen fixture served at `http://127.0.0.1:8731/`, seeded session + shared tab + work items defined in `HillClimbCapture.swift` |
| **Budget** | 8 iterations and 90 minutes wall clock, whichever comes first |
| **Frozen rubric** | `hillclimb/rubric.md` |
| **Ledger** | `hillclimb/hillclimb-ledger.md` |
| **Max files per iteration** | 3 |

Two consequences worth stating once:

- **This is a native window, not a page**, so a "viewport" is the window frame. A content-size
  viewport would drift whenever AppKit changes title-bar height. Every capture asserts
  `pixelSize == 2 × pointSize` and fails the run otherwise.
- **The worktree is not clean** (the person's in-progress work spans 200+ paths, including this
  surface). Reverts therefore restore a byte snapshot (`hillclimb/snapshot.sh`), never `git checkout`,
  which would delete the person's work rather than the loop's.

## 2. What is frozen

Frozen before the baseline, and never edited during the run:

- `hillclimb/rubric.md` — criteria, weights, decision threshold
- `hillclimb/critic.md` — the scoring prompt
- `hillclimb/capture.sh`, `hillclimb/console-gate.sh`, `hillclimb/gate.sh`, `hillclimb/snapshot.sh`,
  `hillclimb/score.py`
- `Sources/CrabApp/HillClimbCapture.swift` — states, seeding, viewports parsing
- `AgentWorkPanelCaptureOverride` in `Sources/Features/AgentWorkPanel.swift` — the single `DEBUG` seam that
  opens the panel's `@State` Activity disclosure; `nil` in the product
- `hillclimb/fixture/` — the two pages

Each run's `run.json` records the SHA-256 of the harness files, so "the ruler did not move" is
checkable rather than asserted. Changing any of them mid-run ends the run.

## 3. Baseline

```bash
hillclimb/snapshot.sh init                       # once; refuses if one exists
hillclimb/capture.sh baseline
hillclimb/gate.sh baseline --baseline            # proves the gates are green before any change
```

Then score the baseline **blind, alone** — same rubric, same images, no B set:

> One sub-agent per viewport. Give it `hillclimb/rubric.md` and that viewport's 7 baseline PNGs, ask
> for the seven criterion scores, one sentence each, plus the per-state notes and
> `"better": "n/a"`. Save as `hillclimb/scores/baseline/<viewport>.json`.

`hillclimb/score.py` expects an A/B mapping, so the baseline row is recorded by hand from those three
reports (mean of the three weighted viewport scores). Every later iteration is compared against the
**current best**, which starts as the baseline.

## 4. One iteration

Assumes the target criterion has been chosen by weighted headroom
(`weight × (10 − mean score)`) and the hypothesis written down first — two sentences: the change, and
the predicted delta with its mechanism. If there is no predicted delta, there is no iteration.

```bash
# 4c. implement minimally — max 3 files, one idea
hillclimb/capture.sh iter-N-after                # 4e. same harness, unmodified
hillclimb/gate.sh iter-N-after                   # 4d. scope + check.sh + console
```

**4f. Score blind.** Three sub-agents in parallel, one per viewport. For each viewport:

1. Copy the frozen prompt from `hillclimb/critic.md`.
2. Fill `{{VIEWPORT}}`, `{{A_DIR}}`, `{{B_DIR}}` — with A/B assigned by a coin flip recorded *before*
   looking at any image:

   ```bash
   python3 - <<'PY'
   import json, random, sys
   random.seed(sys.argv[1] if len(sys.argv) > 1 else "hillclimb")
   a, b = "baseline", "iter-N-after"
   if random.random() < 0.5: a, b = b, a
   print(json.dumps({"A": a, "B": b}))
   PY
   ```

3. Save the three JSON reports as `hillclimb/scores/iter-N/<viewport>.json` plus the `mapping.json`.
4. The sub-agent must not be told the hypothesis, the diff, or the iteration number. Do not pass it.

**4g. Decide mechanically.**

```bash
hillclimb/score.py hillclimb/scores/iter-N --best baseline --candidate iter-N-after
```

`keep` iff the printed verdict is KEEP (Δ ≥ 2.0) **and** `gate.json` says `"ok": true`. Otherwise:

```bash
hillclimb/snapshot.sh revert
rm -rf hillclimb/scores/iter-N hillclimb/runs/iter-N-after
```

On a **keep**, advance the snapshot to the new best before starting the next iteration, so the next
revert undoes one change rather than two:

```bash
hillclimb/snapshot.sh advance
```

Keep the ledger entry either way. A revert does not delete the reasoning.

**4h. Ledger.** Append the row (format in §7). If the change was kept, the candidate becomes the new
**best**; the next comparison is against it, not against the baseline.

## 5. Anti-gaming

The rubric's rules apply. Three operational additions:

- The critic is a **different agent** from the one that made the change, and it receives images only.
- The orchestrator must read its own diff before capturing and answer one question: *did this remove
  content, collapse information, or hide a control?* If yes, the iteration is void even if the critic
  likes it — the critic cannot see what is no longer there.
- No viewport or state is ever skipped. `capture.sh` fails the run if any of the 21 is missing.

## 6. Stop conditions

Whichever hits first:

- 8 iterations or 90 minutes,
- 3 consecutive reverts, or best score unchanged for 4 iterations,
- 2 consecutive gate failures,
- the change needs more than 3 files.

## 7. Ledger row

```
iteration N | criterion | hypothesis | files changed | gate | score before → after | verdict | critic one-liner
```

Mandatory fields, even on a revert: the hypothesis and the critic's one-liner are the durable output.

## 8. What the critic cannot check (orchestrator's job)

- Controls and content that were **removed** (blind A/B cannot see an absence it never knew about).
- Focus order and keyboard operation (screenshots show focus rings only if something is focused).
- Dark mode (not in this run's frozen state set — a known gap, recorded in the final report).
- Whether a delta came from the intended mechanism (the hypothesis).

## 9. Known limits of this harness

- **Relative timestamps** in the activity log ("2 min ago") drift between runs; the seed offsets are
  fixed, so the *pattern* is stable but the literal string is not. A critic comparing such a string
  would be comparing noise; the rubric does not reward it.
- **The Activity log's expanded state** is SwiftUI view state with no controller path, so the probe sets
  `AgentWorkPanelCaptureOverride.forceActivityExpanded` for that one state. The seam is `DEBUG`-only and
  `nil` in the product.
- **The panel scrolls.** Requests and the Activity section sit below the fold at 900×650 and are visible
  at 1600×1000. The capture uses the default scroll position (top), identically in every run; a change
  that surfaces them without scrolling is exactly the kind of improvement this run can measure.
- **CEF paint timing** is settled by a 500 ms beat per capture, not by a compositor callback. A blank
  capture is caught by the ≥ 20 kB size check, not by pixel equality.
