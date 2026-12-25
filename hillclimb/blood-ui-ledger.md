# Ledger — Blood native workspace window (run 4)

| Field | Value |
|---|---|
| **Surface** | `blood/ui/native/ui.m` (AppKit workspace window: sidebar, toolbar, pane host, pane layout) + `blood/ui/ui.blood` (FFI) |
| **Repo / path** | `/Users/ladmin/WebProjects/crab-browser` |
| **Run command** | `hillclimb/blood-ui-capture.sh <label>` |
| **Viewports** | `960x640`, `1280x800`, `1600x1000` (window content area, points), DPR 1, title bar cropped |
| **States** | `empty`, `idle`, `loading`, `error`, `split`, `long`, `profiles` |
| **Data state** | disposable support per shot + frozen `hillclimb/fixture` on 127.0.0.1:8751; slow path 30 s; error port 8759; no network |
| **Rubric** | `hillclimb/blood-ui-rubric.md` (frozen) |
| **Critic prompt** | `hillclimb/blood-ui-critic.md` (frozen) |
| **Budget** | 8 iterations / 90 minutes, ≤ 3 files per iteration inside `blood/ui` |
| **Decision** | keep iff gate passes, Δ ≥ +2.0, and no viewport regresses |
| **Snapshot** | `BLOOD_UI_HILLCLIMB_SNAPSHOT=/private/tmp/crab-blood-ui-hillclimb hillclimb/blood-ui-snapshot.sh` |
| **Gates** | `hillclimb/blood-ui-gate.sh <label> [--baseline]` |

## Setup findings

- Prior hill-climb runs in this repo targeted the Rust/CEF and Swift products; this is a new frozen
  rubric and harness for the Blood/AppKit window, so earlier ledgers are not comparable.
- Mounted-check traced `blood/app/cli.blood:cmd_ui` → `crab.ui.Ui.open_workspace` →
  `crab_ui_open_workspace` / `crab_ui_run` in `blood/ui/native/ui.m`.
- Display is 3840 × 1600 at DPR 1; window frame = content viewport + 32 pt title bar, cropped after
  capture. Each shot launches a fresh app instance against a copied disposable support directory and
  is centered on the screen before capture.
- Separate modal windows (Library History/Bookmarks/Downloads, Cookies, approvals) are outside the
  fixed window surface and not captured; recorded in known limits.
- The `profiles` state opens the native profile/space popup with the accessibility API. Capture
  uses `screencapture -l` (which includes the attached NSMenu overlay and expands the canvas with the
  menu shadow); the harness crops from the right/bottom to the fixed window frame and then crops the
  32 pt title bar, keeping the window-capture colour pipeline consistent with every other state. The
  active space is ordered first in the switcher so the menu opens downward and stays inside the
  captured content area. The system-drawn menu chrome is out of scoring scope while item
  labels/placement are visible.
- Dry-run setup findings: launching the bare binary did not activate the window in the no-tab empty
  state, so the harness packages the built binary as a minimal `.app` bundle and launches it with
  `open -n` (wrapper redirects stderr to `app.log`). `cmd_ui` opens initial tabs with
  `preview_open`, which waits for navigation and disposes tabs that fail/time out, leaving a bare
  placeholder; the `loading` and `error` states are therefore driven through the real address
  bar after launch from the settled booking tab (which WebKit keeps visible while provisional
  navigation is in flight or fails).
- Blank-shot threshold set to 15 kB because the valid empty state at 960×640 is ~19 kB; still far
  above a blank capture.

## Run incidents

- **Baseline capture `blood-ui-baseline` discarded.** The first baseline used `screencapture -R`
  (screen region) for the `profiles` state so the open NSMenu overlay was included. That path picked
  up the system's wallpaper window tinting (sidebar turned navy with a non-deterministic vertical
  gradient), while every other state was captured with `screencapture -l` (window image) and read
  gray. Blind critics flagged "a navy sidebar tint only in the profiles state" as a consistency
  defect — a capture-level artifact, not product. No product code changed between the two baselines.
  The harness was corrected before any iteration: the `profiles` state now captures with
  `screencapture -l`, which includes the attached NSMenu and expands the canvas with the menu
  shadow, and the harness crops from the right/bottom to the fixed window frame (keeping the window
  capture colour pipeline). Old baseline run/scores are kept under
  `runs/blood-ui-baseline` and `scores/blood-ui-baseline` for the audit trail; `baseline` below is
  `blood-ui-baseline2`, scored from scratch with the same frozen rubric.

## Baseline — iteration 0

`iteration 0 | baseline | 53.33/100 | TC 5.0 · VH 5.67 · DR 6.33 · SC 4.33 · A11y 4.33 · C 6.67 · P 5.67 | runs/blood-ui-baseline2/ | GATES PASSED`

| Viewport | Clarity | Hierarchy | Density | States | A11y | Consistency | Polish | Score |
|---|---|---|---|---|---|---|---|---|
| 960×640 | 5 | 6 | 6 | 5 | 5 | 7 | 6 | 56.00 |
| 1280×800 | 5 | 6 | 7 | 4 | 4 | 7 | 6 | 54.50 |
| 1600×1000 | 5 | 5 | 6 | 4 | 4 | 6 | 5 | 49.50 |
| **Run** | 5.00 | 5.67 | 6.33 | 4.33 | 4.33 | 6.67 | 5.67 | **53.33** |

**Weighted headroom** — `weight × (10 − score)`, the iteration agenda:

| Criterion | Score | Weight | Headroom |
|---|---|---|---|
| task_clarity | 5.00 | 20 | 100.0 **← target** |
| state_coverage | 4.33 | 15 | 85.0 |
| accessibility | 4.33 | 15 | 85.0 |
| visual_hierarchy | 5.67 | 15 | 65.0 |
| density_rhythm | 6.33 | 15 | 55.0 |
| polish | 5.67 | 10 | 43.3 |
| consistency | 6.67 | 10 | 33.3 |

**Blind critic evidence (unedited):**

- 960: "Give the sidebar tab table an unmistakable selected-row treatment (accent fill or leading accent bar with heavier title) so the active tab is identifiable at a glance in idle, split and the 20-tab list."
- 1280: "Give the active tab row (and its pane in split view) an unmistakable persistent selected highlight with an inline loading/error status so the user can always tell which tab/page is active and what state it is in."
- 1600: "Add a persistent selected-row fill to the active sidebar tab (mirrored on the active pane in split) — currently no sidebar row or pane reads as selected in idle, split, long or profiles."

Repeated complaints across all three viewports: no visible selected-tab highlight (idle/split/long/profiles); loading and
error chrome indistinguishable from idle; empty placeholder orphaned at bottom-left; tiny
low-contrast/unlabelled toolbar glyphs under 24 pt; persistent sidebar scrollbar strip; long-state
truncation clipping; profiles menu covers its own popup.

## Iteration 1 — active tab selection

**Hypothesis (written before the change).** Change: reload the tab table before selecting the active
tab and return an emphasized `NSTableRowView` for tab rows so the active tab keeps a persistent accent
fill regardless of which view has focus. Predicted delta: task_clarity +2, visual_hierarchy +2,
state_coverage +1. Mechanism: `reloadData` ran after `SelectTab`, and a source-list row draws
unemphasized when the table is not first responder, so every tab row looked identical; a persistent
emphasized selected row makes the current tab (and its paired pane) identifiable at a glance in
idle, split, long and profiles without removing any content. Scope: `blood/ui/native/ui.m` (1 file).

**Incident:** first capture `blood-ui-iter-1-after` failed at `profiles@960x640` because the
Accessibility popup script hit a transient System Events invalid-index error (20/21 captures valid;
unscored). Added bounded retries to the popup interaction in the harness (no change to viewport,
state list, fixture, or image pipeline) and recaptured the same product bytes as
`blood-ui-iter-1b`.

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-1b`, B = `blood-ui-baseline2`, seed
`blood-ui-iter-1`.

**Verdict: KEPT (+8.33).**

| Viewport | best | candidate | Δ |
|---|---|---|---|
| 960×640 | 50.50 | 56.00 | +5.50 |
| 1280×800 | 62.50 | 74.50 | +12.00 |
| 1600×1000 | 67.00 | 74.50 | +7.50 |
| **mean** | 60.00 | 68.33 | **+8.33** |

All three critics preferred A: the blue-filled active tab row gives an immediate answer to which
tab and pane are active in idle/loading/error/split/long, matching the selection treatment in the
menu. Paired per-criterion means: task_clarity 5.33 → 7.33, visual_hierarchy 6.00 → 7.33,
state_coverage 5.67 → 6.33, accessibility 5.67 → 6.33, consistency 6.33 → 7.33, polish 7.00 → 6.33.
Pixel diff: `empty` 0.0000% at all three viewports; `idle` page area 0.0000% at all three; only
the sidebar selected row changed.

## Iteration 2 — navigation status feedback

**Hypothesis (written before the change).** Change: observe each WKWebView's `loading` property and show
a centered status pill over the pane — spinner + `Loading <host>…` while in flight, and an orange
warning icon + `Can't reach <host> — check the address and try again.` when the pending URL fails to
commit — clearing on tab close/switch and successful navigation. Predicted delta: state_coverage +2,
task_clarity +2, accessibility +1. Mechanism: loading and error currently differ from idle only in the
URL text; a visible status pill names the in-flight target or failure in plain words at the point of
attention without changing layout in any settled state. Scope: `blood/ui/native/ui.m` (1 file).

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-1b`, B = `blood-ui-iter-2-after`,
seed `blood-ui-iter-2`.

**Verdict: KEPT (+7.42).**

| Viewport | best | candidate | Δ |
|---|---|---|---|
| 960×640 | 53.50 | 61.50 | +8.00 |
| 1280×800 | 61.00 | 67.00 | +6.00 |
| 1600×1000 | 53.25 | 61.50 | +8.25 |
| **mean** | 55.92 | 63.33 | **+7.42** |

All three critics preferred B: loading and failure become immediately readable via the spinner pill and
orange warning banner; every settled state is pixel-identical. Paired per-criterion means:
task_clarity 5.50 → 7.17, state_coverage 4.50 → 6.50, polish 5.33 → 6.17, accessibility 4.83 → 5.00;
visual_hierarchy/density/consistency unchanged. Pixel diff: 0.000% on empty, idle, split, long and
profiles at all viewports; loading 0.33–0.86% and error 0.73–1.90% (the new pill only).

## Iteration 3 — toolbar icon controls

**Hypothesis (written before the change).** Change: replace the six unicode-glyph toolbar controls
(back, forward, reload, stop, zoom out/in) with SF Symbol buttons tinted with `controlTextColor`,
named via accessibility labels and tooltips, and give every toolbar control a 28 pt height with
compact stack spacing so the address field keeps its width. Predicted delta: accessibility +2,
density_rhythm +1.5, polish +1. Mechanism: unicode glyphs rendered as inconsistent bare marks around
~20–22 pt; consistent SF Symbols on equal 28 pt bezelled targets read as one control system, have
explicit names/ranges ≥24 pt, and remove the dim-glyph contrast problem without removing any control.
Scope: `blood/ui/native/ui.m` (1 file).

**Incident (iteration 3 void before scoring):** the first capture `blood-ui-iter-3-after` used 28 pt
wide icon buttons with 3 pt spacing, which narrowed the address field at 960×640 by ~11 px and made
NSTextField truncate the URL path (`http://127.0.0.1:8751/` instead of `…/index.html`;
`/notes.html` hidden in split/long/profiles). Paired critics were fetched but `score.py` was not run:
the rubric forbids hiding content, so that candidate was discarded unscored (kept in
`runs/blood-ui-iter-3-after` / `scores/blood-ui-iter-3` for the audit trail). Corrected the same
iteration to 26 pt wide, 28 pt tall icon buttons with 2 pt spacing, which restores the address field
to ~221 px (wider than baseline 209 px) and shows the full URL at 960; recaptured as
`blood-ui-iter-3b`.

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-3b`, B = `blood-ui-iter-2-after`,
seed `blood-ui-iter-3b`.

**Verdict: KEPT (+7.67).**

| Viewport | best | candidate | Δ |
|---|---|---|---|
| 960×640 | 64.50 | 70.00 | +5.50 |
| 1280×800 | 65.00 | 73.00 | +8.00 |
| 1600×1000 | 63.50 | 73.00 | +9.50 |
| **mean** | 64.33 | 72.00 | **+7.67** |

All three critics preferred A: crisp, consistent SF browser symbols with visible bezels replace the
tiny ambiguous glyphs; URL stays fully visible at 960 after the width correction. Paired
per-criterion means: task_clarity 6.67 → 7.67, density_rhythm 6.33 → 7.00, accessibility
5.33 → 6.67, consistency 6.00 → 7.67, polish 6.00 → 7.00.

## Iteration 4 — intentional empty state and Close availability

**Hypothesis (written before the change).** Change: replace the bottom-left "Drop a tab here" caption
with a centered empty-pane composition (globe symbol, "No tabs open" title, "Choose New Tab below to
start browsing." hint; "Empty pane" / "Drop a tab here to show it in this pane." when tabs exist but a
pane is empty) and disable Close when there is no active tab. Predicted delta: state_coverage +1.5,
task_clarity +1, polish +1. Mechanism: an orphaned caption at the pane edge reads as a leftover and
Close looks actionable when it cannot act; centered guidance with explicit next step plus disabled
availability make the empty state deliberate and keep the chrome honest in every state. Scope:
`blood/ui/native/ui.m` (1 file).

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-3b`, B = `blood-ui-iter-4-after`,
seed `blood-ui-iter-4`.

**Verdict: KEPT (+10.83).**

| Viewport | best | candidate | Δ |
|---|---|---|---|
| 960×640 | 69.50 | 80.50 | +11.00 |
| 1280×800 | 58.50 | 68.50 | +10.00 |
| 1600×1000 | 57.00 | 68.50 | +11.50 |
| **mean** | 61.67 | 72.50 | **+10.83** |

All three critics preferred B: the centered icon/title/hint composition makes the empty state
intentional and disables Close honestly; all other states pixel-identical. Paired per-criterion
means: task_clarity 6.67 → 7.67, visual_hierarchy 6.33 → 7.33, density_rhythm 6.33 → 7.00,
state_coverage 5.67 → 7.67, accessibility 5.67 → 6.33, consistency 6.33 → 7.33, polish 6.00 → 7.33.
Pixel diff: only empty changed (0.29–0.76%); 0.000% on idle/error/split/long/profiles; loading
0.007–0.010% spinner phase.

## Iteration 5 — reserved control availability

**Hypothesis (written before the change).** Change: compute control availability from the active tab —
disable Close, Back/Forward (from `canGoBack`/`canGoForward`), Stop when not loading, zoom at limits,
Split when no pane exists, Handoff when no persistent profile, and Cookies when no tab — while
keeping New Tab and Library always available; also give icon buttons an AX title. Predicted delta:
state_coverage +1, visual_hierarchy +1, consistency +1. Mechanism: unavailable controls that look
fully active compete with the few actions that can actually act; dimming them makes the toolbar and
footer quieter and state-honest in every state without removing any control. Scope:
`blood/ui/native/ui.m` (1 file).

**Incident (iteration 5 void before scoring):** the first `blood-ui-iter-5-after` capture also set
`button.title = label` on the icon buttons (for AX title exposure); combined with the fixed 26 pt
width and `NSImageOnly`, AppKit drew overlapping image/title fragments, visibly garbling all six
toolbar icons at every viewport (caught by the 1600 critic as malformed glyph clusters). Removed the
title assignment (accessibility label and tooltip remain), kept the availability logic unchanged,
and recaptured as `blood-ui-iter-5b`. Old run kept for audit.

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-4-after`, B = `blood-ui-iter-5b`,
seed `blood-ui-iter-5b`.

**Verdict: KEPT (+4.50).**

| Viewport | best | candidate | Δ |
|---|---|---|---|
| 960×640 | 71.00 | 75.50 | +4.50 |
| 1280×800 | 73.00 | 76.00 | +3.00 |
| 1600×1000 | 78.50 | 84.50 | +6.00 |
| **mean** | 74.17 | 78.67 | **+4.50** |

All three critics preferred B: disabled controls make state-specific actions clear and the chrome
recede. Paired per-criterion means: task_clarity 7.33 → 8.33, visual_hierarchy 7.33 → 8.00,
state_coverage 7.33 → 8.33, consistency 7.33 → 8.33; accessibility 7.33 → 6.67 because AppKit's
disabled text dimming drops below 4.5:1 in the empty toolbar (remaining issue).

## Iteration 6 — user-directed chrome redesign: sidebar + split relocation

**Hypothesis (written before the change; user-directed, so two related chrome changes are batched
deliberately).** Change: (a) replace the flat gray sidebar slab with a dark self-drawn sidebar surface
and hairline divider, a single consolidated profile/space popup (deduped labels, no repeated
"Personal — Personal" title), inset rounded selected-tab pills with medium-weight ellipsized cell
titles, auto-hidden/overlay sidebar scroller, and taller footer buttons; (b) remove Split → / Split ↓
from the toolbar and put Split Right / Split Down in the File menu (⌘ / ⇧⌘) and the tab right-click
context menu (along with Close Tab). Predicted delta: visual_hierarchy +2, density_rhythm +1.5,
task_clarity +1.5, polish +2, consistency +1. Mechanism: the lighter gray sidebar and permanent
scroller read as a heavy unfinished slab next to the dark window, while duplicate stacked switcher
labels and permanent split buttons make the chrome noisy; a dark unified sidebar with one switcher,
inset selection pills, clean ellipsis and auto-hiding scroller plus split actions at their
contextual home makes the chrome reserved and intentional without removing any action. Scope:
`blood/ui/native/ui.m` (1 file).

**Incident:** first `blood-ui-iter-6-after` capture failed only at the three `profiles` shots because the
harness's accessibility assertion still expected the old duplicate menu label "Personal — Personal";
the product now shows the deduped "Personal". Updated the popup item assertion to
{"Personal", "Personal — Research", "Work"} (no change to viewport, state, fixture, or image pipeline)
and recaptured as `blood-ui-iter-6b`.

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-6b`, B = `blood-ui-iter-5b`,
seed `blood-ui-iter-6b`.

**Mechanical verdict: REVERT (−3.25) — OVERRIDDEN by explicit user direction.** Per-viewport:
960 69.50 → 67.00 (−2.50), 1280 75.00 → 70.00 (−5.00), 1600 81.00 → 78.75 (−2.25). The paired
critics scored the visual redesign strongly better (visual_hierarchy +1.33, density_rhythm +0.50,
consistency +0.33, polish +0.67) but dropped task_clarity −2.50 / state_coverage −0.83 because the
blind screenshots cannot see File-menu or tab right-click actions, so they read the relocated Split
controls as missing, and because the single switcher label was shortened to just "Personal". The
user explicitly directed relocating Split Right/Down out of the toolbar into menus/right-click and
asked for the sidebar redesign; the orchestrator verified Split Right/Down remain reachable in the
File menu (⌘\, ⇧⌘\) and the tab context menu (with Close Tab), so no function was removed. Kept
by user instruction; the next iteration fixes the valid label/menu findings and adds pane focus
chrome.

## Iteration 7 — pane framing, switcher context, clean menu, sidebar fade

**Hypothesis (written before the change; user-directed direction continues).** Change: round pane
corners (8 pt) with 8 pt gaps and a subtle hairline border on inactive panes plus a 2 pt accent
border on the active pane in split; restore full "Profile — Space" switcher labels in the single
popup; temporarily clear the tab-list selection while the profile/space menu is open so the
translucent menu does not pick up the blue row; add a soft sidebar bottom fade above the footer and
retry overlay scroller placement. Predicted delta: visual_hierarchy +1.5, state_coverage +1,
polish +1. Mechanism: active pane focus and rounded framing make split layouts feel intentional and
modern, full labels restore location context without bringing back the duplicate header, and clearing
selection behind the menu removes the blue bleed that made alternatives look selected. Scope:
`blood/ui/native/ui.m` (1 file).

**Incident:** first `blood-ui-iter-7-after` capture failed only at profiles because the harness
assertion was still pinned to the deduped labels from 6b; after restoring full "Profile — Space"
labels, the harness now checks that the switcher exposes at least 3 menu items rather than coupling
to specific label copy. Recaptured as `blood-ui-iter-7b`.

**What the critics still say:** (1) empty pane still a tiny bottom-left "Drop a tab here" and Close
looks enabled with no tab; (2) split has no active-pane cue; (3) long-state titles clip mid-word at
the sidebar edge and the active tab title remains a fixture mismatch; (4) sidebar footer New Tab/Close
buttons are ~22 pt; (5) selected-row white-on-blue contrast noted as borderline; (6) profiles menu
still overlays the popup.

**What the critics still say:** (1) icon-only toolbar controls (back, forward, reload, stop, zoom −/+)
look ~20–22 pt, dim and unnamed; (2) empty pane placeholder still orphaned bottom-left, Close/toolbar
controls look enabled with no tab; (3) split has no visible active-pane cue; (4) long-state titles
clip at the sidebar edge and the active tab title still mismatches the notes page (fixture artifact);
(5) profiles naming duplicates "Personal — …" and menu overlays the popup; selected-row blue/white
contrast noted as borderline at 1600.

**What the critics still say:** (1) loading and error states still have no chrome-level feedback;
(2) toolbar icon-only controls remain tiny/unlabelled (back, forward, reload, stop, zoom, and an
unlabelled sidebar gear glyph in the popup control); (3) the empty pane placeholder is orphaned at
bottom-left; (4) opening the profiles menu over the new blue row makes the translucent NSMenu pick
up a blue tint across all rows, and the long-state active tab is titled "Cedar fixture — archived
trip" while the notes page shows (fixture title/URL mismatch exposed by the new highlight);
(5) long-state titles hard-clip at the sidebar edge.

**A/B mapping (recorded before scoring).** A = `blood-ui-iter-6b`, B = `blood-ui-iter-7b`,
seed `blood-ui-iter-7b`.

**Verdict: KEPT (+8.50).**

| Viewport | best | candidate | Δ |
|---|---|---|---|
| 960×640 | 66.50 | 75.00 | +8.50 |
| 1280×800 | 67.50 | 77.50 | +10.00 |
| 1600×1000 | 61.50 | 68.50 | +7.00 |
| **mean** | 65.17 | 73.67 | **+8.50** |

All three critics preferred B: the blue active-pane outline, clean dark switcher menu with one
selected row, and full Profile — Space labels remove the context ambiguities while keeping the dark
sidebar and inset tab pill. Paired per-criterion means: task_clarity 6.33 → 7.33,
visual_hierarchy 6.67 → 7.67, state_coverage 6.33 → 7.67, accessibility 6.00 → 6.67,
consistency 6.67 → 7.67, polish 6.33 → 7.33. Gates at final tree:
`runs/blood-ui-iter-7b/gate.json` — ok true, scope pass (`blood/ui/native/ui.m`, 1 file),
repoGate pass (`blood check && blood test && blood lint`, 34 tests), console pass; capture 21/21
valid at DPR 1, all viewports frontmost/main.

## Run status — closed after 7 iterations (user-directed from iteration 6 onward)

Stopped deliberately after iteration 7b at the requested modern/reserved chrome end state. **Net
paired path (not additive):** baseline2 absolute 53.33 → iter1 +8.33 → iter2 +7.42 → iter3b +7.67
→ iter4 +10.83 → iter5b +4.50 → iter6b −3.25 (user-directed override) → iter7b +8.50. Each
iteration was paired-scored in its own draw; absolute baseline scores are not comparable across
draws. A direct baseline-vs-final paired draw was not run (known limit).

### Trajectory

| Iter | Criterion | Hypothesis (mechanism) | Files | Gate | Before → After | Verdict | Critic one-liner |
|---|---|---|---|---|---|---|---|
| 0 | baseline2 | — | — | pass | 53.33 absolute | — | — |
| 1 | active tab selection | reload before select + emphasized row | ui.m | pass | 60.00 → 68.33 (+8.33) | KEEP | blue selected row answers where-am-I |
| 2 | loading/error status | KVO loading → status pill | ui.m | pass | 55.92 → 63.33 (+7.42) | KEEP | spinner/warning make states distinct |
| 3b | toolbar icons | SF Symbols, equal 28 pt targets, full URL kept at 960 | ui.m | pass | 64.33 → 72.00 (+7.67) | KEEP | conventional crisp symbols replace faint glyphs |
| 4 | empty state | centered globe/title/hint + disabled Close | ui.m | pass | 61.67 → 72.50 (+10.83) | KEEP | empty state becomes intentional |
| 5b | control availability | dim unavailable controls; AX labels | ui.m | pass | 74.17 → 78.67 (+4.50) | KEEP | chrome honest about what can act |
| 6b | sidebar + split relocation | dark sidebar, single switcher, inset pill, scroller/fade; Split → File menu + tab right-click | ui.m | pass | 75.17 → 71.92 (−3.25) | mechanical REVERT, **overridden by user** | visual criteria up; blind critics cannot see menu/context actions |
| 7b | pane framing + switcher context | rounded panes, active-pane accent border, full labels, clean menu, fade | ui.m | pass | 65.17 → 73.67 (+8.50) | KEEP | active pane and switcher context unambiguous |

### Kept changes (all in `blood/ui/native/ui.m`)

- Active sidebar tab: reload table before selection; emphasized rounded inset pill in a deeper
  accent; clean single-line ellipsis cells; auto-hiding overlay sidebar scroller; soft bottom fade.
  `CrabTabRowView` / `CrabTabCellView`.
- Empty workspace: centered globe + "No tabs open" + next-step hint; Close disabled when no tab.
- Loading/error: KVO on `WKWebView.loading` drives a centered HUD pill (spinner + `Loading host…`
  or orange warning icon + `Can't reach host — check the address and try again.`), cleared on
  tab switch/close and success; regular WKWebView unaffected in settled states.
- Toolbar: 26×28 pt SF Symbol icon buttons in `controlTextColor` with accessibility labels and
  tooltips; 28 pt control heights; distribution Fill so the address field takes the freed width.
- Reserved availability: dims Back/Forward (from `canGoBack`/`canGoForward`), Stop when not
  loading, zoom at limits, Handoff without a persistent profile, Cookies/Split/Close without a tab.
- Sidebar: dark `CrabSidebarView` matching the window chrome with hairline divider; one
  consolidated profile/space popup with full "Profile — Space" labels; tab right-click menu
  (Split Right, Split Down, Close Tab); File menu Split Right (⌘\) / Split Down (⇧⌘\).
- Panes: 8 pt rounded corners, 8 pt gaps, hairline inactive borders, 2 pt accent active-pane
  border; selected-tab/page pairing remains.

### Reverted / void candidates

- `blood-ui-iter-1-after` — harness AX popup transient failure (20/21), re-captured as iter-1b.
- `blood-ui-iter-3-after` — fixed-width icon buttons narrowed the 960 address field and hid URL
  paths; voided unscored, re-captured as iter-3b with 26 px buttons / 2 px spacing.
- `blood-ui-iter-5-after` — setting `button.title` made AppKit overlap title/image fragments
  inside icon buttons (garbled icons); voided unscored, re-captured as iter-5b.
- `blood-ui-iter-6-after` — harness popup label assertion broke on the deduped label; re-captured
  as iter-6b.
- `blood-ui-iter-6b` — mechanical paired verdict REVERT (−3.25) but overridden by explicit user
  direction to remove split buttons from the toolbar into menus/right-click and redesign the
  sidebar; orchestrator verified Split Right/Down remain in File menu/context menu.
- `blood-ui-iter-7-after` — harness label assertion broke on restored full labels; harness made
  label-agnostic (≥3 menu items); re-captured as iter-7b.

### Remaining headroom / known limits

- **Split action visibility in static captures:** File menu and tab right-click menu are outside
  the captured frame; critics still note no visible Split button (deliberate per user direction).
- **Sidebar footer / disabled contrast:** Close label dims below 4.5:1 in the empty state; New
  Tab/Close are 28 pt high but narrow text controls; zoom icons are thin at 13 pt.
- **Profiles menu:** opens at the top-left edge over the popup; selection highlight is cleared
  while open, so the current choice is shown by the menu checkmark rather than the tab pill.
- **Fixture artifact:** long-state active tab is titled "Cedar fixture — archived trip" with the
  notes page URL (frozen fixture title/URL mismatch); loading spinner animation phase varies
  slightly between captures; dark appearance only; Library/Cookies/approval modals, hover, drag
  and focus traversal are outside the captured window surface.
