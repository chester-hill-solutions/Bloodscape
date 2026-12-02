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

### 6.2 Linux packaging decision (OSR-9 research)

**Decision: bundle CEF in the image, flat directory, non-root, sandbox off by default.**
Confidence high on artifacts/packaging, medium on headless-ozone support in this build.

- Runtime: CEF `150.0.9+g81b0088+chromium-150.0.7871.46` (branch 7871, LTS). Minimal
  artifacts: `linux64` 315 MB (sha1 `b5d23577…41c67`), `linuxarm64` 397 MB
  (`05c10224…203be`). Only SHA-1 is published; compute SHA-256 at first fetch for
  `prepare-rust-cef.py`.
- Layout: `/opt/crab/cef` (root:root, 0755), binary symlinked into `/usr/local/bin`;
  `libcef.so`, `icudtl.dat`, `v8_context_snapshot.bin`, one locale, paks, `libEGL.so`,
  `libGLESv2.so`, `libvk_swiftshader.so`, `libvulkan.so.1`, `vk_swiftshader_icd.json`.
  No helper bundle on Linux: children re-exec the main binary with `--type=…`, so
  `cef_execute_process` must run before argument parsing.
- Base `debian:bookworm-slim` plus the X11/ATK/NSS/cups/drm/gbm/font packages; **drop
  `chromium` and `xvfb`**. `libcef.so` still links X11 client libraries, but with
  `--ozone-platform=headless` no X server is needed. Expected image delta roughly parity
  (±100 MB); confirm with `docker history`.
- Runtime: `--ozone-platform=headless`, `--disable-dev-shm-usage`, `--password-store=basic`,
  `settings.no_sandbox` (rootless containers usually cannot use the SUID sandbox). Ship
  amd64 and arm64.
- Code surface: platform-specific API hash, `libcef.so` path instead of `.framework`,
  `helper = current_exe()`, empty bundle paths, Linux-safe main-thread/sandbox
  initialization, keep `external_message_pump=1`.
- First smoke (OSR probe, not the agent service), pass: exit 0, windowless enabled, exactly
  `width*height*4` frame bytes, at least two distinct pixel values, shutdown < 10 s, no
  orphan `--type=renderer`.
- **Open gate OSR-9a:** does this pinned build compile `ozone_platform_headless`? Settle in
  minutes with the *standard* distribution's prebuilt `cefclient`:
  `cefclient --off-screen-rendering-enabled --ozone-platform=headless` with `DISPLAY`
  unset. Paint proves the path; failure means a custom CEF build or accepting Xvfb, which
  OSR-9 forbids. This needs ~2–3 GB free on a Linux host; the current Mac is at 1.8 GB and
  cannot download the 668 MB standard archive safely.

### 6.3 Accessibility bridge (OSR-5b)

CEF side:
- Enable accessibility only when a graft is registered; the windowed app keeps CEF's default
  implementation.
- Capture the full `AXTreeUpdate`, not the probe summaries: apply `node_id_to_clear`, merge
  `updates[].nodes` per `ax_tree_id`, read names from `attributes.name`, bounds from
  `location`, and treat negative node ids as valid text nodes.
- Map Chromium role strings to AccessKit roles explicitly; unknown roles become generic
  containers and are logged once.

Rune side:
- `a11y_graft(page_element_key, TreeId)` against the page node in the pane; derive the
  TreeId from `ax_tree_id`.
- `a11y_subtree(update)` for every CEF change; `a11y_action_handler` for non-ROOT actions.
- On pane/tab close, ungraft; on navigation, clear the grafted tree and re-graft.

Actions:
- CEF's accessibility handler is one-way; it does not perform actions. The Rune action
  handler translates AccessKit actions into OSR input: click/focus/scroll at the node's
  reported bounds, text edits through the IME path. Unsupported actions log and no-op.
- Focus and location changes are reconciled with the pane's focus ownership; a screen
  reader must not steal keyboard focus from the page.

Tests:
- Fixture `AXTreeUpdate` → graft → Rune headless accessibility dump contains the expected
  roles, names and tree id.
- An action on a grafted button maps to a click at its bounds.
- Live VoiceOver traversal is the M2 gate, after the graft pin.

Risks: update volume (AX trees are event-heavy), role-map gaps, action coverage, and
page-origin offsets in bounds.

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
| R10 promoted; CDP boundary ratchet | **done; merged #86** | `MASTER-PLAN.md` R10; ratchet baseline. Squashed as `26349e5c`; both CI jobs green |
| OSR-1 — windowless path, render handler, live probe | **done; merged #86** | `crab-cef`: 108 tests; live `osr_probe` frame 1280×800 / 24,724 B, deterministic; AX tree 9 nodes (`heading`, `button`); default-off keeps `windowless_rendering_enabled=0`. OSR `DoClose` returns 0; page background opaque; bundle + `%23` constraints recorded |
| OSR-2 — Rune `NativeSurface` pane | **done; merged #87** | Squashed as `65b2a121`. Live draw: `RUST_BROWSER_OSR_DRAWN submitted=1 completed=1`, 1544×1584 frame, page visible in the pane. Review fixes: origin pinned Start/Start, scale clamped/logged |
| OSR-3 — Rune pointer/key/focus + resize | **done; merged #89** | Squashed as `56458242`. 132 `crab-app` + 114 `crab-cef` tests, five runs. Live: clicked the page input, typed `hello`, resized 1280×892 → 1100×800 with reflow and origin pinned. Draw receipt from #87 |
| OSR-4 — IME and Unicode | **done; merged #90** | Squashed as `0b50c463`. CEF IME set/commit/finish/cancel + range; Rune app-wide `on_ime` + caret; UTF-16/astral. Live probe commits `你好`, `café`, `😀🚀` (24.5/24.3/26.1 KB PNGs); 138 + 124 tests. No per-element Rune IME handler; system-IME shell run unproven. Null replacement range needs the `UINT32_MAX` sentinel |
| OSR-7a — agent tabs on OSR | **commit `cd0e90f9`; PR pending** | 143 `crab-app` + 124 `crab-cef` tests. Live: windowless agent tab id=2 at 772×792@2, navigate + `get_page_text` through CEF, clean `DoClose`; no windowed background creation for the agent tab. Flag-off unchanged. Actions/waits/upload/screenshot remain 7b. First `open_tab` may need one retry (pre-existing lazy agent-profile init) |
| OSR-8a — delete CDP from the product path | **done; merged #97** | Squashed as `bf775168`. 2,409 deleted lines: `send_devtools`, `FixedCommand`, the DevTools observer, windowed agent tabs and the windowed page-action/screenshot implementations. Agent tabs are always windowless; `scripts/cdp-boundary-baseline.json` is `{}` and the guard fails on a new `send_dev_tools_message`. Person windowed browsing and native input are untouched |
| OSR-8b — one tool list, retire the demo | **done in this change** | `crab-agent::catalog` now owns `JOURNEY_TOOLS`, `INTERACTION_TOOLS`, `OSR_ONLY_TOOLS`, `SHELL_STORE_TOOLS` and the three builders; `crab-app` and `crab-headless` read them instead of keeping private copies. Tests pin `headless_tools ⊆ cef_tools` (differing only by the shell stores), that every advertised name exists in the checked catalogue, and that the five former CDP-only tools are on both paths, so the CDP-only list is empty by construction. `--core-journey` is retired: the windowed adapter lost its scripted page-action transport with CDP, and desktop interaction is covered by the OSR agent provider. `crab-cef-core` stays — the shell still uses it for history and close_tab |
| OSR-9a — ozone headless | **partial** | The pinned build accepts `--ozone-platform=headless` and CEF selects Alloy/OSR; no invalid-platform/X error. `cefclient` then SIGTRAPs before a frame with no fatal text (sample/GTK/GPU), so the paint proof is still open. The decisive test is our own OSR probe once ported in OSR-9 |
| OSR-2 live draw gate | **closed** | Merged #87 after the unlocked session showed the page drawn, typed into and resized |
| OSR-5 — accessibility model | **research done; blocked on OSR-5a** | Full mirror of CEF's incremental AXTreeUpdate as a grafted AccessKit subtree. CEF 150 exposes the handler and payload; Rune's adapter refuses external nodes. CEF AX payload delivery probe in flight |
| OSR-5a — Rune graft API | **done; merged #95** | Temporary fork `wra-sol/rune` `2311ea42`; focused a11y tests 28; consumer check clean, 158 tests. Temporary until upstream |
| OSR-5a2 — Rune `Tx` bridge | **done; pinned `e58055e0`** | The graft API lived only on `Runtime`, which a handler never sees. `Tx::a11y_graft`, `a11y_ungraft`, `a11y_subtree`, `a11y_action_handler` now queue on the transaction and the runtime applies them after the poll; commands keep order, the action handler is latest-wins. Fork a11y suite 30 passed (2 new `Tx` tests) and the fork's full `cargo test -p rune --lib` 1984 passed (12 ignored); the repo's standard multi-crate command (`cargo test -p rune -p rune-mermaid -p rune-kit --features rune-kit/markdown,rune-kit/mermaid`) now passes too: every reported target ok, no failures, run on `f70d070e` with `CARGO_PROFILE_TEST_DEBUG=0 CARGO_INCREMENTAL=0` after the default profile filled the volume at link time (43 GB of target). Consumer check clean, 162 tests. The pin bump exposed an unrelated break: `HostWindowId` lived in the `native-host`-gated runtime while the always-built macOS application glue used it, so `crab-cef` did not compile without the feature; it now lives in `host_window` and `crab-cef` builds at both feature sets |
| OSR-5b1 — CEF tree capture | **built; live gate pending** | The bounded summaries are gone: CEF's `AXTreeUpdate` payload is parsed whole (roles, states, actions, bounds, child ids, mapped attributes) with node/string/queue caps, per `osr_accessibility_util.cc`. Attribution needed a client per browser: `OnAccessibilityTreeChange` reaches the shared render handler with no browser argument, so every payload was anonymous. Capture is now per browser (`enable_accessibility`/`disable_accessibility`), and closed browsers forget their target. 139 `crab-cef` tests |
| OSR-5b2 — graft into Rune | **built; live gate pending** | `crab-app/src/osr_a11y.rs`: role map (unmapped roles log once and stay reachable as a container), CEF update → AccessKit `TreeUpdate`, one graft per windowless pane keyed by `rust-page-*`, navigation (new `ax_tree_id`) ungraffs and re-grafts, `TreeInfo` only on a tree's first update. Actions map back to OSR input: click/focus at the node's bounds, scroll as wheel; `SetValue`/text selection are refused rather than guessed (typing reaches a focused field through the IME path). 167 `crab-app` tests. Bounds with an `offset_container_id` are summed up the ancestor chain, and location-only payloads (`AXLocationAndScrollUpdates`, a rectangle per node) are applied against a per-tree node mirror so a scroll re-sends whole nodes instead of wiping roles. **Debt:** a child frame is its own `ax_tree_id`, so offsets across frames are not resolved; live VoiceOver traversal is the M2 gate. **Live receipt (2026-11-30):** `osr_probe --ax` parsed one update of 16 nodes (roles `rootWebArea`, `heading`, `button`, `staticText`, `inlineTextBox`, negative text-node id) with `heading`/`button` names and a 33,997-byte PNG; the packaged app with `CRAB_CEF_OSR=1 CRAB_OSR_A11Y_LOG=1` grafted under `rust-page-…` (`ax_tree_id=3105D231…`, `tree=c0abb000-…`) and handed over 12 nodes, 5 labelled, `seeded=true`, while CEF painted 1544×1584. A System Events AX query activated Rune's macOS adapter (`rune: a11y "CrabScape": activated`, `update: 59 nodes`, then an incremental `1 nodes`), so the adapter leg runs; what is not yet proven is a client descending into the grafted child tree — System Events' walk stops at the window's top-level groups. ~~A raw AX client sees chrome only~~ **fixed in OSR-5b8; the page is traversable and pressable:** The OSR root tree carries 59 nodes against 57 windowed, which is consistent with the graft node being present but proves nothing on its own. The trace found the exact break: `a11y_subtree` dropped the page's only full tree while no client listened, so activation had nothing to send and later deltas were refused. Rune now keeps a host tree for the client that has not arrived (`f70d070e`); static text carries its content in `value`; pressable roles get Click without CEF's `actions`; action points are divided by the device scale. Live: `Heading|Accessibility probe`, `AXButton|Sign in`, and an AX press changed the button to `42`. **Narrowed (fork branch `crab-a11y-pane-shape`):** a unit test on the exact pane shape (keyed, focusable, no role, `NativeSurface`) grafts and delivers the page tree through `service`, so the Rune runtime side is ruled out; the remaining suspects are the app's parent-key match at graft time and the macOS adapter's exposure, where graft nodes are deliberately filtered as transparent containers and the consumer only flattens them when the graft node carries its `tree_id`. Receipt: `evidence/osr-a11y-live-validation.json` |
| OSR-9 — Linux host | **research done; OSR-9a partial** | Bundle minimal CEF 150.0.9 in `/opt/crab/cef`, drop chromium/xvfb, keep X11 client libs, `--ozone-platform=headless`, sandbox off; amd64+arm64. OSR-9a: headless ozone is accepted (Alloy/OSR selected, no invalid-platform error); `cefclient` SIGTRAPs before a frame, so the decisive paint proof is our own OSR probe in OSR-9 |
| OSR-4, OSR-6…OSR-8, OSR-10 | **not started** | IME, chrome behaviour, agent tabs/CDP deletion, qualification; sequence after M1/M4 |
| Build environment | **ok** | ~10 GB free; `crab-app`/`crab-cef` target built. `.cache/crab-rust` is absent, so a packaged/live rebuild re-fetches CEF; the Docker VM disk (~3.4 GB) is reclaimable if the Rune pin needs room |

Model note: delegation ran without an explicit model override because the subagent tool
forbids unrequested selection; the slices are scoped for the runtime default. Rejected
substitutions are not claimed.
