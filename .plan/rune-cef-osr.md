# Rune + CEF OSR — one engine, no CDP

**Date:** 2026-11-29. **Status:** proposed design; supersedes the "windowed first,
off-screen later swap" entry in [browser-decisions-2026-11.md](browser-decisions-2026-11.md)
for the agent path. **Scheduling:** none here. [MASTER-PLAN.md](../MASTER-PLAN.md) §3 is the
only queue; §"Promotion to MASTER-PLAN" below lists the rows it needs.

## 1. Decision

Crab keeps **Rune as the only application shell** and runs **CEF windowless (off-screen
rendering) for every page**, including the person's visible tabs and the agent's
connection-owned tabs. Rune owns the single native window, the layout and the scene. CEF
owns the web engine and paints into a buffer; Rune draws that buffer as a
`NativeSurface` element.

This replaces two things at once:

- the native CEF child view that currently sits over the Rune scene, with its parking and
  overlay limitations; and
- **all CDP in `crab-cef`** — `Input.dispatchMouseEvent`, `Input.dispatchKeyEvent`,
  `Emulation.setFocusEmulationEnabled`, and `Page.captureScreenshot`.

No Electron. No WebDriver/BiDi. No OS-level input automation as the product path.

## 2. Why now

Measured evidence, not preference:

| Observation | Evidence |
|---|---|
| A windowed CEF browser passed Cloudflare and Reddit on a fresh profile. | Live probe, 2026-11-29. |
| Headed Chrome and Xvfb-headed Chromium driven over CDP were challenged. | Same probe, same machine and IP. |
| `crab-cef` already sends CDP for input, focus and screenshot. | `runtime_interaction.rs`: the `send_devtools*` plumbing (nine references, including helpers); `FixedCommand` maps to `Input.*`; screenshot uses `Page.captureScreenshot`; focus uses `Emulation.setFocusEmulationEnabled`. |
| CEF `SendKeyEvent` never reached the **windowed** renderer; `NSEvent` was the workaround. | [browser-decisions-2026-11.md](browser-decisions-2026-11.md) items 2 and 67. |
| Rune can draw host-provided pixels in painter order. | `.plan/rune-framework-research.md`; Rune `NativeSurface` accepts CPU planes and macOS pixel buffers. |
| The research doc already calls OSR "one ingredient", not a complete path. | `.plan/rune-framework-research.md` §NativeSurface. |

The windowed renderer is the reason CDP exists in the CEF host. OSR is the renderer CEF
provides for host-supplied input, so it is the only way to remove CDP without changing the
engine or leaving Rune.

## 3. Goals

1. **No CDP in the product path.** `crab-cef` contains no `send_dev_tools_message` call,
   no DevTools observer, and no `--remote-debugging-*` surface. `crab-headless` remains an
   explicit CI adapter, not the reference implementation.
2. **One engine.** Chromium via CEF on macOS and Linux; Rune is the only UI.
3. **One native window.** CEF never creates an AppKit or X11 window. Linux needs no Xvfb.
4. **The page is a Rune element.** Layout, clipping, overlays, animation and hit testing are
   Rune's job; the current `park()` workaround disappears.
5. **Agent surface unchanged.** The MCP wire, grants, own-tab semantics, audit and tool
   names do not change because the engine mode changed.
6. **CEF is the complete surface.** Every tool executed on the CDP adapter is executable on
   CEF; shell-only reads are the only intentional difference.

## 4. Non-goals

- Completing the 70-descriptor catalogue. This plan closes the **CDP-only** gap, not the
  long tail of unimplemented descriptors.
- A Chromium/CEF fork, stealth patches, CAPTCHA solving, or residential-proxy operations.
- Web Bot Auth implementation. It is the right long-term bot strategy and is tracked
  separately; this plan only stops making the browser the wrong shape for it.
- GPU acceleration in containers. Software OSR is the baseline; accelerated paint is an
  optimisation where a GPU exists.
- Replacing Rune, adopting Electron, or moving the shell to a web UI.

## 5. Current state and gap

### 5.1 CDP inside `crab-cef`

All in `rust/crab-cef/src/runtime_interaction.rs`:

| Concern | Current transport | Replacement |
|---|---|---|
| Mouse move/down/up, wheel | `Input.dispatchMouseEvent` | `SendMouseMoveEvent`, `SendMouseClickEvent`, `SendMouseWheelEvent` |
| Key down/up, select-all, backspace, insert text | `Input.dispatchKeyEvent`, `Input.insertText` | `SendKeyEvent`; `ImeCommitText` for astral/composition |
| Focus | `Emulation.setFocusEmulationEnabled` | `CefBrowserHost::SetFocus` + OSR focus |
| Screenshot | `Page.captureScreenshot` | `CefRenderHandler::OnPaint` buffer |
| DevTools plumbing | `_cef_dev_tools_message_observer_t`, `send_devtools*` | delete |

### 5.2 Tool parity

`--agent-interaction` implements 24 tools; `crab-headless` implements 27. Five exist only
on CDP:

`click_at`, `wait_for_selector`, `wait_for_content_quiet`, `upload_file`, `close_tab`.

CEF-only and legitimate: `search_history`, `list_bookmarks` (shell stores, not browser
transport). `crab-cef-core`'s `BrowserCore` implementation covers only the journey subset
(open, navigate, page text, handles, click, screenshot, close) plus history; the real
surface lives in `crab-app/src/agent_journey.rs` and the macOS host. The surface must be
consolidated as part of this work, not left split.

### 5.3 Rune integration constraints

- `crab-app/src/page_surface.rs` currently reports a pane rectangle for a **native child
  view** and parks it off-screen when Rune covers it.
- Rune's `NativeSurface` is the drawing primitive; it is not a browser host. Input, focus,
  IME, popups, drag/drop and accessibility remain our responsibility.
- Rune's AccessKit adapter is wired to its own tree. The page's accessibility tree has no
  automatic path into it once the native CEF view is gone.
- Rune's IME supports preedit/commit and cursor geometry; those must be forwarded to CEF.

## 6. Target architecture

```
Rune window (winit, one native window)
├─ chrome, sidebar, panes, overlays          (Rune elements)
├─ page slot = NativeSurface                 (BGRA frame from CEF)
│    ▲ OnPaint / WasResized
│    └─ CEF OSR browser  (visible tab)
├─ agent slot = no Rune node                 (connection-owned tab)
│    └─ CEF OSR browser  (hidden)
└─ input router
     ├─ Rune pointer/key/IME/focus → CEF Send* / Ime*
     └─ CEF OnPaint / accessibility → Rune NativeSurface / AccessKit
```

- **One CEF runtime**, many windowless browsers; the existing request-context/profile model
  is reused.
- **Visible tabs** are `NativeSurface`s. Only the active/visible pane paints; hidden tabs
  can be throttled (`SetWindowlessFrameRate`, stop painting) without destroying state.
- **Agent tabs** are windowless browsers with no Rune node. They are driven exactly as today
  through the agent provider, using CEF input and JavaScript.
- **Linux** runs the same tree; there is no AppKit host and no Xvfb. A container has no
  display, and none is needed.
- **The windowed CEF path** stays available behind a flag for the person's tabs until M6;
  agent tabs move to OSR at M4.

### 6.1 Rune surface facts (pinned `cfd4340`)

Checked against the Rune checkout, so OSR-2 does not re-research it:

- Create one `rune::NativeSurface` per visible pane and draw it with
  `el().native_surface(&surface, SurfaceFit::Fill)`; use
  `.surface_anchor(Align::Start, Align::Start)` and `.surface_unscaled(true)` for
  one texel per device pixel.
- `setup(state, wake: rune::Waker)` is where the surface gets its waker:
  `surface.set_waker(wake.clone())`. CEF `OnPaint` can then push from its UI thread and
  wake Rune.
- Push BGRA with `surface.push_bytes(ByteFrame { width, height, format: Format::Bgra,
  color: ColorInfo::default(), planes: [bgra, vec![]] }, frame_id)`. The surface is
  latest-wins; a slow consumer drops stale frames rather than queueing them.
- On macOS, `surface.push(PixelBuffer::from_bytes(&frame), id)` imports an
  IOSurface-backed buffer without a copy. That is the path for accelerated OSR later.
- Reference producer/view pattern: `examples/video-tiles/src/main.rs` in the Rune
  checkout (surface creation, waker, push, element).
- Input comes from Rune's own element handlers (pointer move/press on the surface node and
  `on_key`), not from a native view. `PointerEvent` carries local coordinates, which are
  what CEF OSR expects; focus must be routed explicitly because the page is no longer a
  first responder.

## 7. Workstreams

Sizes are relative (S ≤ a week, M ≤ three, L > three) and deliberately not dates.

| ID | Work | Depends on | Size | Acceptance |
|---|---|---|---|---|
| OSR-1 | Windowless browser lifecycle in `crab-cef`: `SetAsWindowless`, `GetViewRect`, `WasResized`, `CloseBrowser`, frame rate, device scale | — | M | A windowless browser loads a page and delivers a stable BGRA buffer |
| OSR-2 | Paint delivery: `OnPaint` into a reusable buffer; damage handling; backpressure; no copy per frame where possible | OSR-1 | M | Rune draws the page in a pane at target latency; idle pages stop producing frames |
| OSR-3 | Mouse input: move/down/up/wheel, click count, pane-relative coordinates, device scale | OSR-1, OSR-2 | M | Clicking links/buttons works in a Rune window; `click` and `click_at` pass |
| OSR-4 | Keyboard and IME: key down/up, characters, modifiers, select-all, backspace, `ImeSetComposition`/`ImeCommitText`, astral text, dead keys | OSR-3 | M | `fill`, `press_key`, `select_option`, Unicode and composition pass the interaction verifier |
| OSR-5 | Accessibility: `CefAccessibilityHandler` tree → AccessKit subtree under the Rune page node; focus/hit testing | OSR-1 | L | VoiceOver traverses page content in a Rune window; agent and person focus agree |
| OSR-6 | Chrome behaviour: select popups, context menus, file dialogs (`upload_file`), drag/drop, new-window handling | OSR-3 | M | Popups render and hit-test inside the Rune scene; upload passes |
| OSR-7 | Agent tab mode: hidden windowless browsers, ownership, waits (`wait_for_selector`, `wait_for_content_quiet`), `close_tab` | OSR-4 | M | All 24 interaction tools run on OSR; the five CDP-only tools land |
| OSR-8 | Consolidate the surface and delete CDP: move the full interaction implementation behind the CEF provider; delete `send_devtools`, `FixedCommand`, the observer; add ratchets | OSR-7 | M | `crab-cef` has no DevTools call; `headless_tools ⊆ cef_tools`; the CDP-only list is empty |
| OSR-9 | Linux host: same windowless runtime in the container, no Xvfb, packaging, profiles, identity flags | OSR-8 | M | Container smoke, `--probe`, interaction verifier and three-URL probe pass on Linux |
| OSR-10 | Qualification: performance, memory, bot probe, a11y, regression, evidence | OSR-9 | M | Receipts listed in §11 exist and pass |

## 8. Milestones

| Milestone | Includes | Exit |
|---|---|---|
| **M0 — spike** | OSR-1..3, one pane, one visible tab | A packaged app renders a page inside Rune and accepts a click, with no DevTools messages for that path |
| **M1 — typing** | OSR-4 | The existing interaction verifier passes: fill, Unicode, press, select, backspace, select-all |
| **M2 — accessible** | OSR-5 | VoiceOver reads and focuses page content; agent focus and person focus do not fight |
| **M3 — chrome-correct** | OSR-6 | Selects, context menus, uploads, drag/drop and popups behave in the Rune scene |
| **M4 — agent parity** | OSR-7, OSR-8 | Agent tabs run on OSR; all interaction tools on CEF; CDP deleted from `crab-cef`; ratchets green. The person's windowed tabs may remain until M6 because their input is already native. |
| **M5 — Linux** | OSR-9 | The same flow in the container without Xvfb or CDP |
| **M6 — retire windowed** | Windowed CEF path removed | One path, one engine, one window |

M0 is a spike, not a product claim. M4 is the point where "fully controllable without CDP"
becomes true in code, not just in the plan.

## 9. Testing and evidence

| Layer | What it proves |
|---|---|
| Unit | Key mapping, coordinate conversion, damage math, command shapes |
| Rune headless runtime | Element trees, pane layout, focus routes, overlay ordering without a GPU session |
| Packaged app, live | Typing, IME, scrolling, popups, drag/drop, VoiceOver, window resize, quit |
| Interaction verifier | The full action sequence through the real agent endpoint |
| Three-URL probe | Cloudflare practice page, Reddit, JS-only page; one probe per site, fresh profile/IP |
| Performance trace | Input→paint latency, CPU, memory, frame cadence, resize |
| Linux container smoke | `--check`, `--probe`, PNG, action journey, no X server |
| Authority tests | Grants, approvals, audit, sensitive origins unchanged across the engine swap |

Receipts to add under `evidence/`: OSR pane frame, interaction verifier JSON, a11y dumps,
performance trace, Linux smoke output, three-URL results.

## 10. Performance budgets

Measured, then held as regressions:

- 1280×800 BGRA is ~4.1 MB per full frame; at 30 fps that is ~123 MB/s of copy/upload.
- Target input→paint p95 under 50 ms on Apple silicon at 1280×800.
- Idle pages must stop producing frames; hidden agent tabs must be throttled.
- Resize must not queue unbounded frames; coalesce to the newest size.
- Memory is compared against the windowed app on the same page set; OSR must not regress a
  budget by more than an agreed margin.

## 11. Security and authority

- No `--remote-debugging-pipe`, `--remote-debugging-port`, DevTools observer or CDP socket
  exists in the product path. A ratchet fails the build if `send_dev_tools_message` returns.
- The agent wire, per-session grants, own-tab ownership, approval parking, sensitive-origin
  gate and digest-only audit are unchanged. The engine swap is behind `BrowserCore`.
- Page content remains untrusted: bounded page text/fill/screenshot sizes, `upload_file`
  only through the grant, file dialogs never auto-accepted.
- Profiles remain per conversation; private profiles are never written to disk.
- Accessibility trees are derived from page content and must be treated as page-authored
  for names/values, like the existing page-text provenance.

## 12. Risks

| Risk | Severity | Mitigation |
|---|---|---|
| OSR input/fidelity worse than windowed CEF | High | M0/M1 gate; try `SendKeyEvent` first, then a minimal hidden native window only for input if CEF requires one |
| IME/astral text regressions | High | `ImeCommitText` path; DOM `beforeinput`/`value` assertions, not just final value |
| Accessibility gap | High | OSR-5 is a first-class workstream; VoiceOver acceptance, not unit tests alone |
| Software rendering fingerprint | Medium | Qualify the three URLs; accelerated paint where a GPU exists; identity and Web Bot Auth are the durable layer |
| Popup/drag-drop/file-dialog behaviour | Medium | OSR-6 explicitly scoped; no silent degradation |
| Frame copy/upload cost | Medium | Budgets, damage regions, frame pacing, no paint when hidden |
| CEF upgrade churn | Medium | Pinned CEF; OSR API is stable; upgrade spike per milestone |
| Linux packaging size | Low | CEF distribution is the dependency; no X server packages needed |
| Agent behaviour changes because tabs are windowless | Medium | Same ownership and waits; run the interaction verifier on both engines during migration |

## 13. Rollout and rollback

- Land OSR behind `CRAB_CEF_OSR=1` (per launch or per tab) while the windowed path is the
  default. The agent provider selects the backend at browser creation.
- M4 flips the agent's tabs to OSR and deletes CDP from `crab-cef`. The person's windowed
  tabs may remain until M6 because their input is already native `NSEvent`; they do not
  depend on the DevTools plumbing.
- M6 deletes the windowed path and its parking/overlay code.
- Rollback is the flag; no workspace or profile migration is involved.
- `crab-headless` stays on CDP until M5, then remains the CI adapter only.

## 14. Promotion to MASTER-PLAN

This document schedules nothing. To make it executable, MASTER-PLAN §3 needs:

1. A row **R10 — Rune + CEF OSR** with the M0–M6 exits and the OSR-1..10 workstreams.
2. R5 acceptance amended to "desktop interaction runs on the OSR adapter; the five
   CDP-only tools are implemented; `crab-cef` has no DevTools call".
3. R8/R9 acceptance amended to "the Linux service runs the same OSR host; Xvfb is not a
   dependency of the product path".
4. A line in the design table pointing here, and a note that
   [browser-decisions-2026-11.md](browser-decisions-2026-11.md) item 2 is superseded for
   the agent path.

## 15. Open decisions

- **Visible tabs all OSR, or person windowed + agent OSR during migration?** The target is
  all OSR. A temporary split is allowed only if M0 proves input needs a native window.
- **Accelerated paint or software baseline?** Software is the baseline; accelerated OSR
  (IOSurface on macOS) is an optimisation after budgets are measured.
- **Accessibility model:** full mirror of the CEF AX tree as an AccessKit subtree grafted under the
  Rune page node. CEF 150 windowless delivers an incremental `AXTreeUpdate` payload
  (`ax_tree_id`, `updates`, nodes with id/role/state/actions/child_ids/location) and has no
  subtree-fetch API, so a virtual page node is not honest. Rune's adapter currently refuses
  external nodes (`a11y/tree.rs`, `a11y/actions.rs`): add `a11y_graft(parent_key, TreeId)`,
  `a11y_subtree(TreeUpdate)` and non-ROOT action routing (~150–200 lines). For now this is a
  temporary fork: `wra-sol/rune`, branch `crab-a11y-graft` at `cfd4340f`, to be upstreamed
  rather than carried permanently. M2 cannot close before it.
- **Popup strategy:** OSR-rendered popups inside the Rune scene versus a native popup
  window. Decide in OSR-6; no silent fallback.
- **Windowed retirement:** M6, after one release with OSR default.

## 16. Out of scope

Electron, WebDriver/BiDi, OS accessibility automation as the control path, stealth forks,
CAPTCHA solving, catalogue completion beyond CDP parity, and Web Bot Auth implementation.
The bot strategy remains: coherent identity, honest egress, and signed-agent identity where
a site owner chooses to allow agents.

## 17. Execution record

Parent-owned ledger; update as slices close.

| Item | State | Evidence / gate |
|---|---|---|
| R10 promoted; CDP boundary ratchet | **done** | `MASTER-PLAN.md` R10; `scripts/check-cdp-boundary.py` pins `Input.dispatch` 10, `send_devtools` 9, `send_dev_tools_message` 2, `Page.captureScreenshot` 1, `Emulation.set` 1 |
| OSR-1 — windowless path, render handler, live probe | **done (OSR-1a + OSR-1c)** | `crab-cef`: 108 tests; live `osr_probe` frame 1280×800 / 22,469 B in 610 ms, clean shutdown. `CRAB_CEF_OSR=1` enables `windowless_rendering_enabled`; unset keeps the windowed default. OSR `DoClose` returns 0; page background is opaque. Live runs must be from an app bundle (CEF helper sandbox) and `data:` URLs must encode `#` as `%23` |
| OSR-2 — Rune `NativeSurface` pane | **implemented; live draw gate open** | `crab-app`: 117 tests, workspace check, CDP ratchet clean; windowless creation at 772×786@2 logged a 1544×1572 / 9,708,672-byte frame. `RUST_BROWSER_OSR_DRAWN` is absent because the macOS session is locked (display link fails), so the pane's completed draw is unobserved. Rerun command is in the handoff; OSR-3 waits until the OSR-2 owner is idle |
| OSR-3 — Rune pointer/key routing to CEF | **blocked on OSR-2** | Needs the pane surface for local coordinates and focus ownership |
| OSR-5 — accessibility model | **research done; blocked on OSR-5a** | Full mirror of CEF's incremental AXTreeUpdate as a grafted AccessKit subtree. CEF 150 exposes the handler and payload; Rune's adapter refuses external nodes. CEF AX payload delivery probe in flight |
| OSR-5a — Rune graft API | **in flight (fork)** | Temporary fork `wra-sol/rune`, branch `crab-a11y-graft` at `cfd4340f`. Contract: `a11y_graft`, `a11y_subtree`, non-ROOT action host callback, graft + action tests. On return: pin `rust/crab-app/Cargo.toml` rune/rune-kit to the pushed SHA, update the lockfile, rebuild; upstream later |
| OSR-4…OSR-10 | **not started** | Sequence after M0/M1 gates |

Model note: delegation ran without an explicit model override because the subagent tool
forbids unrequested selection; the slices are scoped for the runtime default. Rejected
substitutions are not claimed.
