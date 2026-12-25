# Hill-climb rubric — Blood native workspace window

**FROZEN before the baseline.** Written before any baseline capture exists and never edited during the
run. Editing the ruler is not improving the UI. If a criterion turns out to be mis-specified, **stop the
run** and start a new one with a new rubric and a new ledger.

## Surface

The Blood/AppKit native CrabScape workspace window chrome, judged as one surface:

- `blood/ui/native/ui.m` — the entire AppKit workspace window host: sidebar (space title, profile/space
  popup, tab table, New Tab/Close), toolbar (back, forward, reload, stop, address field, zoom out/in,
  Split Right/Down, Handoff, Cookies, Library), and pane host (embedded WKWebView panes, split layout,
  empty-pane placeholder).
- `blood/ui/ui.blood` — the FFI surface through which the window is opened and run.

Out of scope:

- Website pixels rendered by WebKit inside page panes (the frozen fixture pages; in the
  `loading` and `error` states WebKit keeps the previous fixture page while a provisional
  navigation is in flight or fails, and any error-page content would be out of scope). Page styling
  measures nothing about CrabScape chrome.
- The native macOS menu bar, window traffic lights and title bar (the harness crops the 32 pt title
  bar; it is activation-dependent and already out of scope).
- Separate modal windows not in the captured state set: Library History / Bookmarks / Downloads
  panels, Cookies JSON viewer, approval alerts (recorded in the ledger's known limits).
- The system-drawn parts of the NSMenu that opens for the `profiles` popup; the sidebar label, the
  menu item labels and the popup's placement relative to the window are in scope.
- Hover, drag, focus-ring and keyboard traversal behaviour that static screenshots cannot show.

**Mounted-check (done):** traced `run_cli` → `cmd_ui` in `blood/app/cli.blood` builds the multi-space
state JSON → `crab.ui.Ui.open_workspace` (`blood/ui/ui.blood`) → `crab_ui_open_workspace`
(`blood/ui/native/ui.m`) constructs the `NSWindow`, sidebar, toolbar and pane host and shows it, then
`crab.ui.Ui.run` → `crab_ui_run` runs the event loop. This is the product's only workspace window.

## Scoring

Each criterion is scored **0–10 per viewport** by a blind critic that sees images only.

```
viewportScore = Σ (weight × criterionScore)        // max 100
runScore      = mean(viewportScore over all fixed viewports)
```

A 5 means "competent but visibly unconsidered". A 10 is described concretely below.

| Criterion | Weight | What 10 looks like on *this* surface |
|---|---|---|
| Task clarity | 20 | In under 3 seconds a newcomer can say which profile and space they are in, which tabs exist and which one is active, where the active page is, whether it is loading/settled/failed, and how to open a tab, split, hand off or reach the Library — at every viewport. |
| Visual hierarchy | 15 | The page is the dominant element; sidebar, tab list and toolbar read as one quiet chrome layer. The active tab, active pane and primary controls are unambiguous; nothing competes with the page. |
| Density and rhythm | 15 | One spacing, type and control system: consistent tab row height and padding, toolbar control heights and gaps, sidebar width, and pane gap. Nothing is cramped at 960 pt or sparse at 1600 pt; the address field and toolbar keep breathing room. |
| State coverage | 15 | Empty, idle, loading, error, split, long tab list and open profile/space switcher each look intentional at every viewport. Empty names the next action; loading and error are distinguishable; long lists scroll with readable truncation; the switcher shows the current choice and alternatives clearly. |
| Accessibility | 15 | Contrast holds for labels, secondary text, selected rows and disabled controls; every control is at least 24 pt; icon-only controls are recognisable and named; tab rows and toolbar buttons are operable without a pointer; no label is clipped into meaninglessness. |
| Consistency | 10 | Reuses the AppKit control vocabulary and the product's own sidebar/toolbar geometry across states. No one-off visual language for splits, long lists or the switcher; icons, labels and bezels agree. |
| Polish | 10 | No clipped or orphaned text, no truncated-into-nothing titles, no misaligned edges, no stray dividers or gaps, no jarring shift between viewports. Address, titles and toolbar labels degrade gracefully. |

### Why these weights

One paragraph per non-default weight: the skill's default shape is kept so the run uses the proven
arithmetic and an untouched `score.py`. Task clarity carries 20 because a browser workspace exists to
answer "where am I and what is happening?"; density carries 15 because the native chrome has a fixed
toolbar and sidebar that must stay usable from 960 to 1600 pt; state coverage and accessibility carry
15 each because the empty, split, long-list and switcher states are where the current window is least
considered and where a person can lose their place.

## Hard gates (pass/fail; a fail vetoes the iteration regardless of score)

| Gate | How it is checked |
|---|---|
| Build | `hillclimb/blood-ui-capture.sh` builds `crab.app.main` into the run work directory |
| Check / tests / lint | `blood check && blood test && blood lint` (the repo's full gate) |
| Console | `hillclimb/blood-ui-console-gate.sh` finds no error / Auto Layout / fatal line in the capture log |
| Captures | Exactly 21 PNGs (7 states × 3 viewports), each ≥ 15 kB (the empty state at 960 is intentionally sparse at ~19 kB; 15 kB still rejects blank shots), DPR 1 ± 0.01, content pixel size equals the fixed viewport, window frontmost/main, no unintended overlay; states must not render identically |
| Scope | ≤ 3 files changed inside `blood/ui` by the byte snapshot; no empty-diff iteration |
| **No regression** | **No viewport scores below the current best.** A gain at one width never pays for a loss at another. |
| Removal | No content, control or function removed to raise a score (orchestrator checks the diff; the critic cannot see an absence) |

## Fixed conditions

- Viewports (window **content area**, points, smallest first): **`960x640`, `1280x800`, `1600x1000`**,
  DPR **1**. The capture display is 3840 × 1600 at a 1:1 backing scale; the harness asserts DPR 1
  exactly and fails otherwise. The harness sets the window frame to width × (height + 32) points,
  centers it on the display, activates it and asserts frontmost/main, then crops the 32 pt native
  title bar so the judged pixels are exactly the content area. 960 pt is the minimum sensible width
  for the 250 pt sidebar plus toolbar.
- States, in fixed order: **`empty`, `idle`, `loading`, `error`, `split`, `long`, `profiles`** —
  defined in `hillclimb/blood_ui_capture.py` and recorded in every `manifest.json`:
  - `empty` — workspace with no tabs: empty sidebar, pane shows its placeholder.
  - `idle` — one tab on the frozen booking fixture, settled; the main active state.
  - `loading` — the settled booking tab navigated through the real address bar to the fixture's
    `/slow` path (30 s delay), captured while the request is still in flight.
  - `error` — the settled booking tab navigated through the real address bar to a closed loopback
    port; the window's failure presentation (address bar, title, pane).
  - `split` — two panes side by side: booking form left, trip notes right; two tabs; right pane active.
  - `long` — 20 tabs (2 pinned + 18 unpinned) with mixed long titles; sidebar overflows and scrolls;
    trip notes active.
  - `profiles` — two profiles and three spaces; active space `Personal — Research`; the sidebar
    profile/space popup is open showing all choices (the person is mid-decision).
- Data: disposable support directory per shot, frozen fixture under `hillclimb/fixture` served on
  `127.0.0.1:8751`, slow path 30 s, closed error port 8759. No network, no real profile, no
  clock-dependent strings in the chrome (History panel is out of scope).
- Harness: `hillclimb/blood-ui-capture.sh` + `hillclimb/blood_ui_capture.py`. Its SHA-256 and the
  fixture's are recorded in each `run.json`.

## Decision rule

```
keep  ⇔  runScore(candidate) − runScore(best) ≥ 2.0
         AND every hard gate passes
         AND no viewport regresses
```

A delta below 2.0 is noise. A gate failure is a revert regardless of score. On revert the ledger entry
stays: a rejected change is a successful iteration, and the record of what did *not* work is the loop's
second product.

## Anti-gaming rules

1. Never edit this rubric, the harness, the viewport list, the state list or the fixture mid-run.
2. Never delete content, hide elements, collapse information or remove functionality to raise Density or
   Clarity. That is a regressed product with a better score.
3. Never cherry-pick a flattering viewport or state.
4. Never batch ideas. One iteration, one variable, one diff.
5. The agent that wrote the change never scores it. The critic sees images and this file only.
6. A change that cannot be explained in one sentence of mechanism is not a hill-climb step.
7. If a criterion is stuck at the same score for three iterations, escalate it as a content or
   information-architecture problem instead of restyling it a fourth time.
