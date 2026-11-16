# Ledger — Harbour browser surface (run 1)

| Field | Value |
|---|---|
| **Surface** | Harbour window chrome: `rust/crab-app/src/main.rs` (`view`), `harbour.rs`, `library.rs`, `profiles.rs` |
| **Repo / path** | `/Users/ladmin/WebProjects/crab-browser`, branch `feat/harbour-har1` |
| **Run command** | `hillclimb/harbour-capture.sh <label>` (builds a disposable dev bundle, captures, validates) |
| **Viewports** | `960x640`, `1280x768`, `1600x968` (window content area, points), DPR 1; title bar cropped |
| **States** | `empty`, `idle`, `loading`, `error`, `library`, `profiles`, `agent` |
| **Data state** | disposable support dir + frozen fixture at `http://127.0.0.1:8741/` + six seeded history rows with fixed timestamps |
| **Rubric** | `hillclimb/harbour-rubric.md` (frozen before baseline) |
| **Critic** | `hillclimb/harbour-critic.md` (frozen) |
| **Budget** | 8 iterations / 90 minutes, ≤3 files per iteration |
| **Decision** | keep iff gates pass, Δ ≥ +2.0, and no viewport regresses |

Scope trees: `rust/crab-app/src` (`CRAB_HILLCLIMB_TREES`). Snapshot:
`/private/tmp/harbour-hillclimb-baseline`. Gate command is the Rust workspace test + `cargo check`
(`CRAB_HILLCLIMB_GATE`).

## Setup findings

Recorded so they are not re-discovered later. All of these happened **before** the baseline was
scored; the baseline run was discarded and recaptured after each fix.

1. **The app's minimum height clamps a 650 pt frame.** `AppSpec::min_size = (960, 640)` is a
   *content* minimum; with the title bar the smallest frame is 672. The first attempt at 960x650 was
   silently clamped to 960x672. Viewports were re-frozen, and finally expressed as content areas
   (`960x640` / `1280x768` / `1600x968`) with the title bar cropped — see incident 4.
2. **DPR is 1 on this machine.** The display is 3840x1600 at a 1:1 backing scale. The Swift runs'
   DPR 2 assertion would fail every capture, so the Rust harness asserts DPR 1 exactly.
3. **`--url` is ignored when a workspace is restored.** A relaunch restores the previous tab and
   wins over the launch argument. States after the first launch are therefore driven by rewriting
   the restored tab's URL in `workspace-v7.json` while the app is stopped — no keystrokes, no IME,
   no focus dependence.
4. **AX typing contaminated a state.** An earlier attempt navigated by setting the Address field's
   value and sending Return. The Library query then contained unrelated French text, which invalidated
   the `library` state. The app is never typed into by the harness now.
5. **The console gate matched benign CEF chatter.** `ERROR:cef/...browser_info_manager.cc:858
   Timeout of new browser info response` (from rapid relaunch) and
   `ERROR:base/process/process_mac.cc ... task_policy_set` (macOS helper startup) are not product
   failures. `console-gate.sh` now accepts `CRAB_CONSOLE_EXCLUDE` and the Harbour gate excludes those
   two exact classes only; `ERROR:` otherwise still fails.
6. **The worktree is clean apart from `.board/`.** The snapshot still restores bytes rather than
   using `git checkout`, as the runbook requires.

## Baseline — iteration 0

`iteration 0 | baseline | 49.33/100 | 47.5 · 52.5 · 48.0 | runs/harbour-baseline/ | GATES PASSED`

| Viewport | Clarity | Hierarchy | Density | States | A11y | Consistency | Polish | Score |
|---|---|---|---|---|---|---|---|---|
| 960×672 | 5 | 6 | 5 | 4 | 4 | 5 | 4 | 47.5 |
| 1280×800 | 6 | 7 | 6 | 4 | 4 | 6 | 3 | 52.5 |
| 1600×1000 | 5 | 6 | 5 | 4 | 5 | 5 | 3 | 48.0 |
| **Run** | 5.33 | 6.33 | 5.33 | 4.00 | 4.33 | 5.33 | 3.33 | **49.33** |

**Weighted headroom** — `weight × (10 − score)`, the iteration agenda:

| Criterion | Score | Weight | Headroom |
|---|---|---|---|
| Task clarity | 5.33 | 20 | **93.3 ← target** |
| State coverage | 4.00 | 15 | 90.0 |
| Accessibility | 4.33 | 15 | 85.0 |
| Density and rhythm | 5.33 | 15 | 70.0 |
| Polish | 3.33 | 10 | 66.7 |
| Visual hierarchy | 6.33 | 15 | 55.0 |
| Consistency | 5.33 | 10 | 46.7 |

**Blind critic evidence (unedited):**

- 960: "The switcher is squeezed into a ~130 px column so its explanation wraps to seven lines,
  'Rename current profile' is cut mid-word, and the panel bottom swallows three sidebar buttons."
- 1280: "Library's footer collides ('Clear history', 'Ready' and the panel's 'Close' overlap) and a
  History row is sliced mid-height by the panel edge."
- 1600: "loading, failed and agent-connected are carried only by an 11 px grey status word, and
  'Personal' is repeated in the toolbar pill, the switcher card and the sidebar section so the same
  fact is hunted in three places."

All three critics also record **no visible focus ring** in any capture (checked in the iteration-1
orchestrator pass, since a still can only show focus when something is focused).

## Trajectory

| Iter | Criterion | Hypothesis (mechanism) | Files | Gate | Before → After | Verdict | Critic one-liner |
|---|---|---|---|---|---|---|---|
| 0 | baseline | — | — | pass | 49.33 absolute (run 1) | — | |
| 1 | state coverage + polish | Size the Library panel to its children, not a 304 pt box that is 28 pt short | `library.rs` | pass | 49.17 → 52.67 (+3.50) | **KEPT** | "B is better only because of the Library state… it lets the panel grow so the Clear history footer and the Ready status line stop overlapping." |

## Iteration 1

**Hypothesis (written before the change).** Change: let the Library panel size to its children instead of
the fixed `LIST_HEIGHT + 96` (304 pt) it currently claims. Predicted delta: state coverage +1, polish
+2, density +0.5. Mechanism: the panel's real content is 332 pt (16 padding + 28 header + 32 search +
208 list + 30 footer + 18 gaps), so its 304 pt box overflows by 28 pt — the footer is painted over the
26 pt status row and the last History row is sliced. Sizing to content removes both collisions at every
viewport without moving, hiding or deleting a control. Scope: `rust/crab-app/src/library.rs`.

Why not task clarity, the top headroom: it is 93.3 vs state coverage's 90.0, inside one critic draw's
noise. Its two named mechanisms both need a product decision first — a notice-severity model (so a
confirmation is not painted as an error) or an address-field redesign against the mockup — so the
highest-headroom *executable* step is this one. Recorded rather than silently substituted.

**A/B mapping (recorded before scoring).** A = `harbour-baseline3`, B = `harbour-iter1c`, seed
`1194480093`. Recorded before any image in either set was opened for scoring. (The two earlier pairs
were discarded before a verdict — see incidents 1–4.)

**Verdict: KEPT (+3.50).**

| Viewport | best (baseline3) | candidate (iter1c) | Δ |
|---|---|---|---|
| 960×640 | 48.50 | 53.00 | +4.50 |
| 1280×768 | 50.00 | 51.00 | +1.00 |
| 1600×968 | 49.00 | 54.00 | +5.00 |
| **mean** | **49.17** | **52.67** | **+3.50** |

Per criterion: clarity 5.00 → 5.33, hierarchy 5.33 → 5.33, density 4.33 → 5.00,
states 5.00 → 5.33, accessibility 5.00 → 5.00, consistency 5.67 → 5.67, polish 4.00 → 5.33.

The mechanism held: all three critics name the Library footer collision as the change, and the
per-criterion gain is concentrated in polish (+1.33) and density (+0.67), with no viewport regressing.
The 1280 viewport gains only +1.00 because its baseline footer was already less overlapped; it is an
improvement, not a regression. The remaining defects named by all three — the clipped rail "Close",
the clipped "Rename current profile", the sliced last history row, the inert status word — are the
next run's agenda, not this iteration's scope.

## Run incidents

1. **First iteration-1 capture was contaminated and discarded.** The Library panel auto-focuses its
   search field on open. While the window was key, unrelated keystrokes reached it ("at" at 1280,
   "f" at 960), filtering the six seeded rows to none. A control run with no input for 10 s stayed
   empty, so the field was not self-populating; the harness was leaving the only focused text field
   exposed to whatever typed on the machine. Consequence: `harbour-iter1-after` and its paired scores
   were deleted and never used. The harness now clears a panel's guard field immediately before each
   shot and reads it back, retrying up to six times; a still-dirty field fails the run.
   Both trees were recaptured under the same guarded harness (`harbour-baseline2`, `harbour-iter1b`).
2. **Console gate matched CEF teardown chatter.** `interface_endpoint_client.cc ... Message N rejected
   by interface blink.mojom.Widget` / `WidgetHost` appeared during the recaptures (it was absent from
   the first baseline log). Excluding that exact class, plus the two earlier CEF classes, both trees
   were re-gated under the same final gate. No product failure is excluded.
3. **The paired decision uses the recaptured pair.** The absolute baseline score stays on
   `harbour-baseline` (same UI bytes; only the harness guard differs). Pixel diff between the
   recaptured pair: `idle`/`profiles`/`error` differ only in traffic-light antialiasing inside the
   title bar (bbox x 7–155, y 7–27), `empty` 0.02 %, `loading` 0.12 %, `agent` 0.00 %; `library`
   5.07 % — the change is confined to the Library state.
4. **Activation state confounded two capture attempts, so the title bar is now cropped.** The
   window's native traffic lights dim whenever the app is not active, and `frontmost` proved
   unstable: `open -b <bundle>` followed by a 0.35 s wait still produced dimmed frames intermittently
   (`AXMain` stayed true throughout). Two clean-pair captures showed dimmed `error`/`library` frames
   in the baseline set only, and all three critics named it, so the pair was discarded before a
   verdict. Captures now set a frame 32 pt taller than the viewport and crop the title bar; the
   verdict surface is the content area, which the rubric already scopes. This removes the variable
   instead of retrying until the lights are coloured. Both trees were recaptured again
   (`harbour-baseline3`, `harbour-iter1c`) and re-gated.

5. **The suite's temp-dir helpers collide under parallel tests.** `crab-state`'s bookmarks/downloads
   stores and `crab-cef`'s profiles tests name temp directories with pid + nanoseconds and call
   `create_dir` (not `create_dir_all`), so parallel tests intermittently panic with `AlreadyExists`
   on this machine. Two consecutive gate runs failed for that reason with no source change between
   them. The gate now runs `cargo test ... -- --test-threads=1`, which is deterministic and passes
   both trees. The upstream test-helper bug is real and is recorded for a separate fix; it is outside
   this surface and was not changed mid-run.

### Iteration 1 — final

**Kept.** `rust/crab-app/src/library.rs`: the panel's `.h(LIST_HEIGHT + 96.0)` (304 pt) was replaced by
content sizing; its children need 332 pt. Footer no longer paints over the status row and no longer
cuts the last list row. No control, label or data was removed.

**What the critics still say (all three, both variants):** the rail's bottom "Close" is clipped by the
44 pt rail; "Rename current profile" is clipped at the 154 pt column edge; the History list ends on a
sliced row with only a thin scrollbar as a cue; empty and loading are separated by one grey word; the
address reads as a label rather than a field; no focus ring is visible in any still. These are the
iteration-2 candidates, in headroom order.

## Run status — closed after 1 scored iteration

Stopped deliberately, not converged. Harness binding consumed the budget: three capture designs were
built before the evidence was admissible (state driving, stray-input guard, content-area crop), and two
paired draws were discarded because a capture defect, not a UI change, drove their scores. The ruler is
now verified, and the next run starts from the ranked headroom below rather than from guesswork.

**Result: +3.50 over the paired baseline (49.17 → 52.67), no viewport regressed.**

## Final report

### 1. Score trajectory

| Iter | Change | 960×640 | 1280×768 | 1600×968 | Run | Verdict |
|---|---|---|---|---|---|---|
| 0 | baseline (paired draw) | 48.50 | 50.00 | 49.00 | 49.17 | reference |
| 1 | Library panel sizes to content | 53.00 | 51.00 | 54.00 | 52.67 | **KEPT +3.50** |

The absolute baseline first scored 49.33 in its own draw; the paired baseline re-scored at 49.17 in the
iteration draw. Per the skill, only the within-pair delta is comparable.

### 2. Net delta per criterion (paired, one draw)

| Criterion | Baseline | Final | Δ | Weight |
|---|---|---|---|---|
| Task clarity | 5.00 | 5.33 | +0.33 | 20 |
| Visual hierarchy | 5.33 | 5.33 | 0.00 | 15 |
| Density and rhythm | 4.33 | 5.00 | +0.67 | 15 |
| State coverage | 5.00 | 5.33 | +0.33 | 15 |
| Accessibility | 5.00 | 5.00 | 0.00 | 15 |
| Consistency | 5.67 | 5.67 | 0.00 | 10 |
| Polish | 4.00 | 5.33 | +1.33 | 10 |

Every critic attributed the gain to the same mechanism: the Library footer stopped colliding with the
last row and the status line. The clarity and state gains are collateral (the panel now reads as a
finished surface); accessibility and consistency were untouched by design.

### 3. Kept changes

- `rust/crab-app/src/library.rs` — one line removed: the fixed `.h(LIST_HEIGHT + 96.0)`.
  Critic sentence: *"it lets the panel grow so the Clear history footer and the Ready status line stop
  overlapping — the one genuine layout bug on the surface."*
- Harness (not product): content-area capture, guarded panel fields, workspace-driven navigation,
  parameterized snapshot/gate trees, exact benign-CCEF console exclusions.

### 4. Reverted changes worth revisiting

- The tactile button attempt from the earlier session (nested column inside the shared button) broke
  label centring. Rune's real `.hover/.press/.press_scale` replaced it and is kept; the *gradient and
  raised-edge* half of the mockup's button treatment is still unimplemented.
- The first two iteration-1 capture designs were reverted, not scored. The narrower version of the
  same lesson: never leave a text field focused in a capture, and never let native activation state
  into the pixels.

### 5. Remaining headroom (final score, weighted)

| Criterion | Final | Headroom | What blocks a 10 |
|---|---|---|---|
| Task clarity | 5.33 | **93.4** | "Personal" is stated in the profile chip, the space heading and the tab; the page status is one grey word; at 960 the address clips to `http://127.0.0.`; "No agent connected" sits beside an enabled-looking Send. |
| Accessibility | 5.00 | 75.0 | No visible focus ring anywhere (the focused Library search shows only a caret); the rail "Close" is clipped by its 44 pt column; disabled Back/Forward look identical to enabled; "Remove"/"Close" read as bare ~24 pt text targets. |
| Density and rhythm | 5.00 | 75.0 | The 154 pt column mixes 28/34/42 pt controls; Library rows are 46 pt against the 29–34 spec; the chat composer leaves a large void. |
| State coverage | 5.33 | 70.0 | Empty and loading differ only by the status word; empty has no in-chrome starting point; agent-ready differs from idle only in the header suffix. |
| Visual hierarchy | 5.33 | 70.0 | Four equal-weight sidebar buttons; the chat column is a mostly empty slab with one Send; the address is styled like the buttons around it. |
| Polish | 5.33 | 46.7 | Clipped rail "Close"; clipped "Rename current profile"; History list ends on a sliced row with only a thin scrollbar; top-aligned labels touch control borders. |
| Consistency | 5.67 | 43.3 | The profile switcher invents its own paragraph/field language; selection is white-on-fill in the sidebar and blue-on-fill in Library. |

Information-architecture headroom, not styling: the status/agent/identity facts are split across
surfaces (clarity), and the profile switcher is still a stacked form inside the 154 pt column
(consistency/polish). Those two should be next run's structural targets; restyling them again would be
the fourth restyle the skill warns against.

### 6. Final diff and gates

`git diff 9e47b41a..HEAD -- rust/crab-app/src` is the one-line removal above; the rest of the commit is
the harness. `hillclimb/runs/harbour-iter1c/gate.json`:

```json
{"check":"pass","console":"pass","failures":[],"label":"harbour-iter1c","mode":"iteration","ok":true}
```

Scope was one file in `rust/crab-app/src`; both trees were re-gated under the same final gate.

### 7. Known limits

- **Dark mode only.** `harbour.rs` exposes one fixed palette; no appearance toggle is reachable, so
  light mode is not captured. HAR-1 acceptance still requires it.
- **Focus and keyboard operation are not provable from stills.** The Library search is focused and
  shows a caret but no ring; that is an observed gap, not a full keyboard audit.
- **Critic anchoring.** Baseline scored 49.33 in one draw and 49.17 in another on identical bytes;
  absolute numbers are not comparable across draws.
- **Page pixels are out of scope.** A 0.17 % repaint inside the fixture form appeared between the
  paired idle captures; it is CEF content, not chrome, and was not judged.
- **Gate workaround.** The suite's temp-dir helpers collide under parallel tests, so gates run with
  `--test-threads=1`. The helper bug is recorded but untouched.
- **The harness is now the artifact.** `hillclimb/harbour-capture.sh` is the command for the next run;
  regenerate `baseline`/`iter-N` labels rather than reusing these.
