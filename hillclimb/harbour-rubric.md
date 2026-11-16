# Hill-climb rubric — Harbour browser surface

**FROZEN 2026-11-16, before the baseline.** Written before any screenshot exists and never edited
during the run. Editing the ruler is not improving the UI. If a criterion turns out to be
mis-specified, **stop the run** and start a new one with a new rubric and a new ledger.

## Surface

The Rust/Rune Harbour window chrome, judged as one surface:

- `rust/crab-app/src/main.rs` — `view()`: rail, context column, page toolbar, Library panel slot,
  status line, agent chat column. This is the surface under judgement.
- `rust/crab-app/src/harbour.rs` — palette tokens (`rail`, `sidebar`, `page`, `control`, `selected`,
  `hover`, `pressed`, `line`, `focus`, `blue`, `error`).
- `rust/crab-app/src/library.rs` — History / Bookmarks / Downloads panel presentation.
- `rust/crab-app/src/profiles.rs` — profile bar and switcher overlay presentation.

Out of scope:

- Website pixels rendered by CEF inside the page viewport (`rust-native-page`). The fixture page is
  the same in every capture, so its styling measures nothing about Harbour.
- CEF's own error page content in the `error` state.
- The native macOS menu bar and window traffic lights.
- The Swift application, `AgentSessionBar`, and any view not on the `view()` path.
- Agent interaction behaviour (`agent_journey.rs`) — live WIP on another branch.

**Mounted-check (done):** traced `main()` →
`AppSpec::new("CrabScape", (1280.0, 860.0), initial_state, view)` (`main.rs:1521`) → `view()`
(`main.rs:1060`), which builds `rust-rail`, `rust-context`, `rust-page` and `rust-chat`. The surface
is the product's root view. Nothing in this rubric is unmounted code.

## Scoring

Each criterion is scored **0–10 per viewport** by a blind critic that sees images only.

```
viewportScore = Σ (weight × criterionScore)        // max 100
runScore      = mean(viewportScore over all fixed viewports)
```

A 5 means "competent but visibly unconsidered". A 10 is described concretely below.

| Criterion | Weight | What 10 looks like on *this* surface |
|---|---|---|
| Task clarity | 20 | In under 3 seconds a newcomer can say where they are (which profile, which space, which page), whether the page is loading/settled/failed, and whether an agent is connected — without hunting in two places for the same fact. |
| Visual hierarchy | 15 | The page is the dominant element; chrome recedes. Rail, context list, toolbar and chat each read as one quiet layer, and blue marks only selection and the primary action. No element competes with the page for attention. |
| Density and rhythm | 15 | One spacing system: 42 px header rows, 29–34 px controls and rows, 4–12 px gaps, 4–6 px radii. Every column's padding agrees with its neighbours; nothing is looser than the approved 44 / 154 / flexible / 296 composition at 1280. |
| State coverage | 15 | Empty, idle, loading, failed, Library-open, profiles-open and agent-ready each look deliberate at every viewport. No state leaves an unnamed blank region; no two states are visually indistinguishable. |
| Accessibility | 15 | Contrast holds for text, secondary text and disabled controls; focus is visible and stronger than hover; every control is ≥ 24 pt hit area and icon-only controls are named; the surface is operable without a pointer and at 960 pt width. |
| Consistency | 10 | Reuses the Harbour tokens and the one shared control primitive. No new visual language per panel; Library and profiles use the same row, border, radius and type scale as the rest of the chrome. |
| Polish | 10 | No clipped, truncated-into-nothing or orphaned text; no misaligned edges; no stray dividers; no jump in column widths or type size between viewports. |

### Why these weights

The skill's default shape is kept, deliberately, so the run uses the proven arithmetic and an
untouched `score.py`. Task clarity stays at 20 because a browser's chrome exists to answer "where am
I and what is happening?"; density carries 15 because "tighter" is half the brief; state coverage and
accessibility carry 15 each because the surfaces that deviate most from the mockup (Library,
profiles) are stateful and must remain usable at the 960 pt minimum.

## Hard gates (pass/fail; a fail vetoes the iteration regardless of score)

| Gate | How it is checked |
|---|---|
| Build | `hillclimb/harbour-capture.sh` builds and packages the app |
| Typecheck / compile | `cargo check -p crab-app --all-targets` |
| Tests | `cargo test --workspace --all-features --locked --offline` |
| Console | `hillclimb/console-gate.sh` finds no error/fatal/crash line in the capture log |
| Captures | Exactly 21 PNGs (7 states × 3 viewports), each ≥ 20 kB, DPR 1 ± 0.01, title bar cropped |
| Scope | ≤ 3 files changed in `rust/crab-app/src`; no empty-diff iteration |
| **No regression** | **No viewport scores below the current best.** A gain at one width never pays for a loss at another. |
| Removal | No content, control, or function removed to raise a score (orchestrator checks the diff; the critic cannot see an absence) |

## Fixed conditions

- Viewports (window **content area**, points, smallest first): **`960x640`, `1280x768`, `1600x968`**,
  DPR **1**. The native title bar is cropped: it is the only part of the window whose pixels depend
  on whether the app is active, it is already out of scope, and leaving it in let activation state
  confound two capture attempts. The harness sets a frame 32 pt taller than each viewport and crops
  exactly that band, so the judged pixels are Harbour's chrome. 960x640 is the app's declared minimum
  content size, so no frame is silently clamped.
  DPR is 1 because the capture display is 3840 x 1600 at a 1:1 backing scale (verified with
  `system_profiler` and the PNG dimensions). The harness asserts DPR 1 exactly and fails otherwise;
  the Swift runs' DPR 2 assumption does not hold on this machine.
- States, in fixed order: **`empty`, `idle`, `loading`, `error`, `library`, `profiles`, `agent`** —
  defined in `hillclimb/harbour-capture.sh` and recorded in every `manifest.json`.
  - `empty` — `about:blank`, first run, no page.
  - `idle` — frozen fixture page settled; the main active state.
  - `loading` — the same fixture served with a 30 s delay; captured while the page is still loading.
  - `error` — navigation to a closed loopback port; CEF failure page.
  - `library` — Library panel open on History with six seeded entries (long content).
  - `profiles` — profile switcher open (the person is mid-decision: "waiting on the person").
  - `agent` — `--agent-read` with no client (`Read endpoint ready · no clients`).
- Data: disposable support directory, frozen fixture on a loopback port, seeded history with fixed
  timestamps and no network. No real profile, no clock-dependent strings in the fixture.
- Harness: `hillclimb/harbour-capture.sh` + `hillclimb/harbour_capture.py`. Its SHA-256 is recorded
  in each `run.json`.

Why no `long` state: this surface has no message list or transcript, so a "long content" state would
render the same chrome as `idle` and measure nothing. Long *content* is exercised where it exists —
six History rows inside the Library state — and the missing transcript is recorded in the ledger's
known limits, not hidden.

## Decision rule

```
keep  ⇔  runScore(candidate) − runScore(best) ≥ 2.0
         AND every hard gate passes
         AND no viewport regresses
```

A delta below 2.0 is noise. A gate failure is a revert regardless of score. On revert the ledger entry
stays: a rejected change is a successful iteration, and the record of what did *not* work is the
loop's second product.

## Anti-gaming rules

1. Never edit this rubric, the harness, the viewport list, the state list or the fixture mid-run.
2. Never delete content, hide elements, collapse information or remove functionality to raise Density
   or Clarity. That is a regressed product with a better score.
3. Never cherry-pick a flattering viewport or state.
4. Never batch ideas. One iteration, one variable, one diff.
5. The agent that wrote the change never scores it. The critic sees images and this file only.
6. A change that cannot be explained in one sentence of mechanism is not a hill-climb step.
7. If a criterion is stuck at the same score for three iterations, escalate it as a content or
   information-architecture problem instead of restyling it a fourth time.
