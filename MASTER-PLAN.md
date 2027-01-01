# CrabScape — the plan

**Current direction:** [One WebKit engine on Linux and macOS](docs/wpe-headless.md#stabilization-gate)
supersedes the Rune/CEF product target below. The desktop uses Apple WebKit.
The [WPE build](docs/wpe-headless.md) is under test for Linux. Keep the existing
Linux release until the replacement passes the migration criteria.

**Historical scope:** This plan records Rust milestones and their acceptance criteria.
For the current Blood desktop implementation, see the [platform overview](README.md#platforms-and-builds)
and [reconciliation against these criteria](blood/RECONCILIATION.md).

**Updated:** 2026-12-02. **Rust targets:** one Cargo workspace under [`rust/`](rust/README.md)
(9 crates), one desktop application (`crabscape`), one headless Linux service
(`crab-headless`), one stdio MCP client (`crab-mcp`), no Swift in the tree.

The remaining sections describe the Rust browser, open issues, design specs,
known defects and workspace state as of the dates shown. See §11 for the
document map.

**Finished** in this plan means the Rust product builds, runs, persists, serves agents,
packages and releases through Rust/Rune, with accepted behavior and no active app-owned
Swift path. A working preview is not that.

---

## 1. Where the product is

Verified directly against `main` @ `8da4bd15`:

| Area | Implemented today | Explicitly open / not wired |
|---|---|---|
| **Desktop shell** (`rust/crab-app` → `crabscape`) | 4-column Harbour Rune UI over CEF 150 (`crab-cef` + `crab-cef-core`); `WindowUI` + shared `Rc<RefCell<AppState>>` split (W1–W3: `Cmd-N` / `shell-control` `new_window`, startup multi-window restore, non-last window close vs app-wide quit, per-window approvals and chrome, native menu accelerators that route to the focused window, dock reopen); spaces (create/select/rename); tabs (in-place rename, hover pin, close, drag reorder, context menu); nested split panes (split right/down, rotate, live divider drag, equalize, move beside, drag tab onto pane header, focus-follows-page); adaptive context sidebar; omnibox with profile-scoped suggestions; Find bar (`⌘F`); Library panel (`⌘Y` History/Bookmarks/Downloads) + toolbar bookmark star (`⌘D`); Settings (profile links, data clear, `--components` kit lab); AccessibilityBridge (AppKit AX + AccessKit); unfocused control socket (`--agent-ui` → `shell-control.sock`, 17 ops incl. `new_window`). | Cross-window tab drag (`W4`); chat `Send` (hardcoded disabled); `Snip` (hardcoded disabled); light mode; visible focus rings; narrow-width drawer/Little Window layouts; remaining shortcuts (Back/Forward, Zoom, tab cycling, split, Print). |
| **State & stores** (`rust/crab-state`) | Schema v7 `WorkspaceDocument` + `WorkspaceFileStore` (cross-process `.lock`, atomic writes, symlink refusal, corrupt quarantine, private/unretained-agent projection, `open_window`/`close_window` & `restore_last_closed_tab` archive-undo reducers); durable profiles (`Personal` first-run, create/switch/rename/two-step delete + orphan cache purge, one session-only private space, native macOS `Profile` menu); per-profile `history.json`, `bookmarks.json`, `downloads.json`, and typed `SettingsFileStore` (`settings.json`). | Wire `SettingsFileStore` & `restore_last_closed_tab` into `crab-app` UI; site-permission persistence; space-delete reducers; `work_items` / durable drafts models; v1–v6 migrations (v7 only). |
| **Native CEF host** (`rust/crab-cef`) | Dynamic CEF 150.0.9 / Chromium 150.0.7871.46 (`STABLE_API_VERSION = 14800`, macOS arm64); multi-window `HostWindowId`/`HostWindowAttachment` (`attach_parent_for`/`detach_parent_for`/`create_browser_in_window`) + multi-window `macos_application` host set; per-profile `CefRequestContext` (persistent & in-memory); per-browser bounded 200-entry `ConsoleBuffer` (`console_messages`, sentinel-filtered, cleared on nav/close); Find handler; Download handler + `DownloadStore`; JS dialogs (`Alert`/`Confirm`/`Prompt`/`BeforeUnload`); HTTP Basic auth; site/media permissions (Geolocation/Camera/Mic); fixed internal CDP commands for screenshot/input/focus. | Popups (`on_before_popup`); Print/PDF; native file chooser; context menus; zoom setting & stop-loading; audio/mute controls; iframe/OOPIF addressing; bare-`NSView` popup-widget clicks; intermittent `cef_shutdown` hang; terminal/PTY replacement (no SwiftTerm). |
| **Desktop agent surface** (`rust/crab-agent`, `rust/crab-protocol`, `crab-app`) | 69 catalog descriptors; **20 executable tools** (`--agent-read` 7, `--agent-journey` 12, `--agent-interaction` 20) over `0600` Unix socket (`read.sock`, max 4 clients); immutable per-session grants bound to dedicated Agent profile; 120 s approval parking (Allow once / Allow session / Deny) + 23-host sensitive-site gate; Pause/Resume/End; 20-row content-free activity feed; fail-closed digest-only `rust-agent-audit.jsonl`. | Wire `crab-cef`'s `console_messages` into desktop `get_console` (`R5-1B`), desktop frames (`list_frames`/`frame_id`), remaining 49 catalog tools; authenticated loopback HTTP transport (tier-1 stdio is served by `crab-mcp`); `crab-agentd` daemon & `crab` CLI; Rust security review & updated threat model. |
| **Headless service** (`rust/crab-headless`) | Headless Chromium (`--headless=new`, `--remote-debugging-pipe`), **28 executable tools** (including `list_frames`, frame-scoped handles/outline/click/fill, `get_console`, non-blocking waits, `close_tab`, `list_downloads`, `upload_file`, `click_at`), auto-dismissed JS dialogs, caps (12 tabs, 32 KiB fill & page-text chunks, 8 MiB PNG, 4 MCP / 8 TCP clients), `--idle-tab-secs` reclamation (default 1800 s), `--once`/`--check`/`--probe`, loopback `--tcp` + opt-in `0600` `O_NOFOLLOW` `--tcp-token-file` constant-time `AUTH` handshake & `--tcp-allow-remote`, opt-in `--headed` on the image's Xvfb with launch-time locale/timezone/user-agent/proxy, `VM.md` isolation docs + `crab-headless.service.example`, hardened read-only non-root Docker image + `install.sh` + `docker-compose.yml`, verified on arm64 & x86_64 Ubuntu host; CI smokes both modes. | Per-tab memory caps (RSS probe); public package (blocked by organization policy); signing off `VM.md` qualification checklist on live VM. |
| **Shared core** (`rust/crab-browser-core`, `rust/crab-cef-core`) | Agent-free `BrowserCore` trait (7 methods); `HeadlessBrowser` and `CefBrowser` (`new_in_window`) pass the same `crab_browser_core::journey::run` script; shell browses through `with_browser_core` (S3a) and `page_surface` owns the native slot (S3b). | S3 rest (profile-aware tab creation & window-chrome verbs); S4 (shell-owned approvals, downloads, history/bookmarks, settings, recovery on core data); S5 (authenticated remote shell channel + `Frames` surface). |
| **Verification & CI** | `cargo +1.99.1 test --manifest-path rust/Cargo.toml --workspace --all-features --locked` → **409 distinct Rust tests** passing (parallel-safe); `scripts/test_*.py` → **13 Python SDK/packaging tests** passing; `fmt` and `-D warnings` clean; one CI workflow ([`rust.yml`](.github/workflows/rust.yml)). | 75-case product gate ledger (`0 Pass / 44 Partial / 31 Not run` — historical spike receipts only); Rust-native eval/soak harness (Swift `evals/` was retired); automated Rust threat-model ratchet. |
| **Retired / archived** | Swift application (`d790af88`), Rune/CEF spike (`897c114e`), Swift `evals/` harness (0 tracked files in git), `PLAN-HISTORY.md`, `HANDOVER.md`, superseded schedules; historical receipts in [`evidence/`](evidence/README.md). | Orphaned `scripts/jev-smoke.sh`, stale local branches/worktree, and stale `.board/` claims need explicit cleanup (§4). |

R1, R2 and R7 are complete. **R3, R4, R5, R6, R8 and R9** are the live milestones; the
ordering below is the commitment.

---

## 2. Classification of work

Four tiers, and only the first is a schedule:

1. **Milestones** (§3) — the product is not finished without them. Ordered; each has an
   observable exit.
2. **Follow-ups, known defects & hygiene** (§4) — known gaps inside landed work and repo
   cleanup, fixed when their milestone is next touched or when they block a person.
3. **Open GitHub issues** (§5) — all 22 open issues (filed Nov 5–9 against the retired Swift
   app) explicitly mapped to their Rust milestone, measured-need bucket, or HITL decision.
4. **Follow measured need** (§6) — eval/benchmark/extension work that waits for a measured
   gap. It never displaces a milestone.

---

## 3. Milestones

| ID | State | Deliverable | Observable exit |
|---|---|---|---|
| **R3 — Harbour browser journeys** | in progress | Complete the shell: **windows** (W2–W4 below; W1 done), remaining space organization (delete/reorder/theme if needed), Harbour hill-climb gaps (visible focus rings, light mode, narrow-width clipping, disabled Back/Forward distinction, 900–999 pt drawer / Little Window), HAR-6 primitive rollout to remaining views, and real chat/decision delivery + rendered-pixel Snip (HAR-3/4/5, **only** once model and capture backends exist). | Launch → browse → organize/split/multi-window → connect/review → recover → relaunch works at supported sizes with keyboard and accessibility checks. Snip is capture → review → attach → explicit Send. No simulated Send, implicit grant or page-content logging. |
| **R4 — retained state and native families** | in progress | `history.json`, `bookmarks.json`, `downloads.json` + Library are **done**. Complete remaining retained stores (**settings/preferences**, **archive restore / undo stack**, **site-permission persistence**, recovery) and remaining native CEF families (**popups** `on_before_popup`, **Print/PDF**, **native file chooser**, **context menus**, **zoom/stop-loading**, **audio/mute**, bare-`NSView` popup-widget click fix), plus the **terminal/PTY** replacement inside the Rust owner. | Required stores persist/recover safely under one writer, preserve supported IDs and fields, and refuse corrupt or unsupported data. Native journeys prove success, refusal, cancellation and process cleanup. Terminal works without SwiftTerm. |
| **R5 — agent service and CLI** | in progress | Bring desktop CEF up to headless parity on perception/actions (**desktop frame-scoped reads** `list_frames`/`frame_id`, `get_console`, `wait_for_selector`, `wait_for_content_quiet`, `close_tab`, `list_downloads`, `upload_file`, plus `check`, `set_field`/commit, navigation verbs, `ask_user`/hand-off); add approval/lease/document-identity backends, `crab-agentd`/CLI, stdio & authenticated loopback HTTP transports, discovery & supervision; resolve operational issues (`#69`–`#73`); run a Rust boundary security review (`SECURITY-REVIEW.md` + `RELEASE-THREAT-MODEL.md`). | Retained agent behavior executes through Rust backends with compatible wire/error/refusal semantics, exact session/profile authority and digest-only audit. Service failure or disconnect leaves browsing and user work intact. Unsupported states are explicit. Desktop page interaction executes through the R10 OSR adapter; `crab-cef` makes no CDP call. |
| **R6 — integrated product qualification** | open | Run the 75-case acceptance ledger on the **packaged Rust app** (no Swift baseline prerequisite): browser, store, accessibility, lifecycle (including `cef_shutdown` hang resolution), security and performance cases; write Rust signing/notarization/update contracts and restore an automated threat-model ratchet; qualify signed helpers/framework, real-profile/keychain behavior, clean-Mac install/update/recovery, and human security review of the Rust boundary. | Current Pass evidence for the same Rust candidate satisfies every required gate case except `AUTH-05` (which keeps its exact exception), including 20 clean lifecycle runs with zero owned-process/PTY leaks, boundary checks and tested recovery. |
| **R8 — headless Linux VM service** | in progress | Frame reads, `--probe`, 8 MiB screenshot cap, 12-tab cap, client limits (4 MCP / 8 TCP), loopback SSH bridge, and arm64/x86_64 container verification are **done**. Remaining: authenticated non-SSH TCP/loopback transport, idle-tab reclamation & per-tab memory caps, systemd unit (if needed beyond Docker) + container-vs-VM isolation note, making GHCR package public (blocked by organization policy), and signing off [`VM.md`](rust/crab-headless/VM.md)'s qualification checklist. R10 M5 replaces this as the product Linux path; this service remains the CI adapter. | Hardened container pulls publicly without credentials, enforces idle/memory bounds, exposes only authenticated remote transport when enabled, and passes every item in `VM.md`. |
| **R9 — shell on the browser core** | in progress | S1a, S1b, S2, S3a and S3b are **done**. Remaining: **S3 rest** — profile-aware tab creation and window-chrome verbs (resize, focus, find, dialogs, downloads) moved behind `BrowserCore` or explicitly modelled as shell-only; **S4** — shell-owned surfaces (approvals, downloads, history/bookmarks, settings, recovery) reading core state so a person approves a headless action and sees the same state the agent does; **S5** — authenticated remote channel + `Frames` surface so a desktop shell drives a VM core with no agent-wire access. R10 moves the pane surface from a native CEF child view to the OSR `NativeSurface`. | Desktop shell and headless backend share core behavior cleanly; S4 proves person approval + download/recovery over core state; S5 drives a remote VM core from the desktop shell. |
| **R10 — Rune + CEF OSR** | open | Make CEF windowless the product engine: OSR browser lifecycle, paint into Rune `NativeSurface`, native mouse/key/IME, CEF→AccessKit accessibility, popups/drag-drop/upload, hidden OSR agent tabs, deletion of all DevTools/CDP from `crab-cef`, and a Linux host with no Xvfb. Design: [.plan/rune-cef-osr.md](.plan/rune-cef-osr.md) (OSR-1…10, M0–M6). | M4: agent tabs and all interaction tools run on OSR with no `send_dev_tools_message` in `crab-cef`; M5: the same flow in the Linux container with no X server; M6: the windowed page path is deleted. |

### R3 windows (W1–W4)

Rune supports real multiple windows, giving each window its own state value
(`WindowSpec::new`, `open_window`), so the app half must be shareable while the window half
stays per window. Design and field audit:
[`.plan/pane-workspace.md`](.plan/pane-workspace.md#windows-w0-design-2026-11-18).

- **W1 — state split. Done 2026-11-19 (`6b6482fc`).** All 40 window-level fields live in
  `WindowUI` (`rust/crab-app/src/main.rs`); call sites read `state.ui.*`. Reusable codemod
  saved in board blob `@blob:window-ui-codemod`.
- **W2 — open a second window. Done 2026-11-23 (`8202a30e`, `90d943d0`, `00e115a1`); live packaged native smoke green.** Shared `Rc<RefCell<AppState>>`, per-window `WindowUI` + `HostWindowAttachment`, `open_window`/`close_window` reducers, `Cmd-N` & `shell-control` `new_window`, startup multi-window restore, and non-last window close vs app-wide quit are landed and reviewed (`W2-V` Haiku findings fixed with regressions). Verified live on the packaged disposable `CrabScape.app`: second window opens (socket + ⌘N), closing one of two windows keeps the app running, quit exits with 0 leaked CEF helpers, and relaunch restores both windows.
- **W3 — per-window chrome.** Address, omnibox, pane geometry and approval panels follow the
  window; dock "reopen" restores the last closed window.
- **W4 — tabs between windows.** Reuse the placement reducer on tear-out.

---

## 4. Follow-ups, known defects, and workspace hygiene

Known gaps inside landed work and repository cleanup items. Fix defects when their milestone
is next touched, or immediately if a person hits them.

| Area | Gap / Defect | Source |
|---|---|---|
| **Shell control & panes** | Divider drag and tab-row → pane-header drop are unit/socket-tested but still want one human confirmation each; pane actions panel needs click-away dismissal; divider drag lacks per-gesture undo. | `.plan/pane-workspace.md` |
| **Tab rows** | Rename is a double-click (Finder's slow double-click is not distinguishable through the row API); menu is capped to chrome width because the native CEF page paints above Rune content. | `crab-app` |
| **Harbour UI polish & a11y** | Hill-climb run 1 (49.17 → 52.67) recorded open headroom: **no visible focus rings** on focused fields, missing **light mode**, `"Rename current profile"` / `"Close"` / address clipping at narrow widths, disabled Back/Forward visually identical to enabled, `"No agent connected"` beside disabled Send, `"Personal"` repeated across 3 adjacent headers. | `hillclimb/harbour-ledger.md` |
| **CEF shutdown hang** | Intermittent 9.5–13.8 s hang inside `cef_shutdown` (Mach receive) on natural quit; must be verified/resolved for Rust `REL-05` before R6 sign-off. | `.plan/cef-shutdown-latency.md` |
| **Popup widget clicks** | Chromium popup widgets (`<select>` dropdowns, autofill popups) hosted in bare `NSView` paint but can fail to receive clicks; verify/fix in `crab-cef` under R4. | `.plan/popup-widget-input.md` |
| **Parallel test temp dirs** | `crab-state` bookmarks/downloads tests can collide on shared temp paths under parallel `cargo test` (`harbour-ledger.md`); isolate per-test temp dirs. | `hillclimb/harbour-ledger.md` |
| **Desktop vs headless parity** | Headless already implements 28 tools (including `list_frames`, frame handles/outline/actions, `get_console`, waits, uploads/downloads); desktop CEF implements 20 (top-document only, no console/waits/uploads). Tracked in R5. | `crab-app`, `crab-headless` |
| **Profiles & folders** | Importing a Swift-era workspace is out of scope deliberately; private identity is recreated on restart; `history.json` has no cross-process lock (protected indirectly by `workspace.json`'s lock); `crab-state` still models folders, but chrome no longer creates them (`New tab` footer only). | `.plan/profile-parity.md`, `crab-state` |
| **Repo & workspace hygiene** | Ready for explicit cleanup (not auto-deleted): **(a)** 15 merged local git branches + stale worktree `../crab-browser-secrets` (`feat/fill-secret`, merged Nov 7); **(b)** `wip/rust-agent-interaction-parked` (its Rust code is already on `main` via `578b82b2`, leaving only an unmerged `services/mcp-events-relay/` prototype); **(c)** 2 old Dependabot/maintenance remote branches; **(d)** 14 stale `.board/` claims & 5 unread flags from Nov 16–17; **(e)** orphaned `scripts/jev-smoke.sh` (Swift Jev driver retired); **(f)** untracked leftover `evals/` `.pyc` / Chromium support dirs on disk. | `git`, `.board/`, `scripts/` |

---

## 5. Open GitHub issues reconciled (22 issues)

All 22 open GitHub issues were filed **2026-11-05 to 2026-11-09** against the retired Swift
application (`Sources/*`, `crab` CLI, Swift `evals/`). None is automatically dropped, and
none overrides §3. Each maps here:

| Issue | Summary | Type | Rust disposition |
|---|---|---|---|
| **#74** | Narrow pane (158 px) silently disables page controls; click reports success | AFK | **R3 / R5** — enforce/warn on narrow pane width and include viewport dimensions in `click`/`set_field` results. |
| **#73** | Driving two tabs at once starves single writer and breaks both | AFK | **R5** — state explicit writer concurrency contract (queue vs `busy` refusal) in `crab-agent` / `AGENT-SURFACE.md`. |
| **#72** | Full disk (`ENOSPC`) surfaces as wedged tab timeout instead of write failure | AFK | **R4 / R5** — check support-dir writability at startup, classify `ENOSPC` distinctly, surface last error in status. |
| **#71** | Four writer clients saturate surface; reclaim refuses without `--all`/`--pid` | **HITL** | **R5 (decision needed)** — decide `--idle` reclaim vs auto-eviction of oldest idle writer when building `crab` CLI / daemon. |
| **#70** | App bundle and CLI disagree on tool count; warning only | AFK | **R5** — when Rust `crab` CLI ships, refuse attach or negotiate explicit intersection on capability/tool mismatch. |
| **#69** | Wedged renderer still reports healthy; only restart recovers | AFK | **R5 / R6** — make health check round-trip a page probe (like `crab-headless --probe`), distinguish wedged renderer from slow load. |
| **#6** | Read-only `get_console`, `get_network`, `get_performance` verbs | AFK | **R5** — `get_console` is already built in `crab-headless` (200-entry ring); port `get_console` to `crab-cef` first, then decide bounded `get_network` / `get_performance` behind the seam. |
| **#7** | Ship agent doctrine as versioned `SKILL.md` gated against catalogue drift | AFK | **R5** — add `skills/crab/SKILL.md` and bidirectional Rust catalogue drift test when `crab` CLI / daemon ships. |
| **#9** | Tab-scoped hand-off wait that pauses deadline and cancels with reason | **HITL** | **R5 (decision needed)** — decide separate `handoff` tool vs tab-scoped `ask_user` extension before implementing blocking asks in Rust. |
| **#10** | `ask_user` / `request_permission` return structured `accept`/`decline`/`cancel` | AFK | **R5** — build the three-action structured result directly into Rust's `ask_user` / `request_permission` backend. |
| **#11** | Person hand-off control: show origin + terms, single-meaning priority | AFK | **R3 / R5** (after `#9`, `#10`) — extend `crab-app/src/approvals.rs` when hand-off lands. |
| **#12** | Opt-in per-session origin allowlist (commanded + observed nav) | **HITL** | **§9 Decision (overlaps `D-KIT-1`)** — decide user setting vs signed deployable policy file before building in `crab-agent` + `crab-cef`. |
| **#17** | Capacity soak stability criteria: fault injection & bounded growth | AFK | **§6 / R6** — build into the Rust-native soak/eval harness (`evals/` was retired with Swift). |
| **#22** | Reaffirm or amend interface preference order (WebMCP / site MCP / DOM) | **HITL** | **§9 Decision** — currently reaffirmed as **no WebMCP / page is never a principal**; either document caller guidance in `AGENT-SURFACE.md` and close, or formally amend. |
| **#23** | Prompt-injection security evaluation tier (paired utility + security score) | AFK | **§6** — build on the Rust-native eval harness once triggered. |
| **#24** | Adapter to run a published frozen live-web benchmark suite | AFK | **§6** (after Rust eval harness / `ARD-01..02`). |
| **#25** | State plainly in `AGENT-SURFACE.md` that provenance is marked, not enforced | AFK | **Done (`H-2`, 2026-11-23)** — documented in `AGENT-SURFACE.md` §12 (marked, not enforced; names exceptions & enforcement requirements; ready to close issue). |
| **#26** | Decide long-running task model (background session vs checkpoint vs MCP tasks) | **HITL** | **§9 Decision** — decide and record before adding durable task execution to Rust `crab-agent`. |
| **#27** | Per-session step/time budgets and reportable task cost | AFK | **R5 / §6** — add session budget enforcement and usage reporting to `crab-agent` sessions. |
| **#28** | Decide whether agents may remember anything between sessions | **HITL** | **§9 Decision** — aligns with `.plan/agent-first-browser-gaps.md` gap #3; record "no memory" or scoped person-visible site notes. |
| **#29** | State pixel-vs-DOM addressing order and report unaddressable regions | AFK | **R5 / §6** — document order in `AGENT-SURFACE.md` and return explicit unaddressable-region signal from reads. |
| **#4** | Demonstration capture: record person workflow & replay via existing act tools | Post-v1 | **§6** — deferred beyond v1 milestones; if adopted later, must use handles/frames, redact passwords at capture, and never expose `list_demonstrations`. |

---

## 6. Follow measured need

Extend only when an observed gap justifies it; none of this displaces §3.

**Important reconciliation (`evals/` retired):** The Swift-era `evals/` Python source tree
(`run.py`, `crab_eval/*`, `cases/*`) is no longer tracked in git (`git ls-files evals/` is
empty). The only tracked eval script is [`rust/crab-headless/eval.py`](rust/crab-headless/eval.py).
When any eval or benchmark item below is triggered, build it as a **Rust-era harness**
against `crabscape` / `crab-headless` rather than patching deleted Swift-era paths.

| IDs | Obligation |
|---|---|
| `ARD-01a` → `ARD-01b` | Before relying on eval scores: independently failing verdict controls, immutable batch metrics, UTF-8 bytes, elapsed/tool time and complete local call/model records on a Rust-era harness. |
| `ARD-02` → `ARD-04` / `S37` stage 1 / `#17`, `#23`, `#24` | After trustworthy records: pinned local tasks, reset/deadline/teardown, independent scripted checks, fault-injection soak (`#17`), prompt-injection utility/security tier (`#23`), published suite adapter (`#24`). Acceptance per ID: [ARD register](.plan/ardia-benchmark-research.md#adoption-register-ard-ids-2026-11-11). |
| `S28/S30`; `S31–S36`; `ARD-05/06/07`; `ARD-03b`; `FIELD-NOTES-16` open asks | Extend only observed shortcut/read/diff/provenance/destination/owned-file gaps (including `FIELD-NOTES-16` unresolved asks: `blur`/`commit` on `set_field`, `Space` key spelling, `crab tools --json` schemas, blocked-request counts). Inspect existing Rust code before porting. No automatic paid matrix, no new generic JS surface. |
| Interaction remainder | Apply unmet [interaction requirements](INTERACTION-SURFACE.md) to R3/R5. Landed cooperation/provenance work supplies behavior references, not automatic acceptance. |
| `#4` (Demonstration capture) | Post-v1; only after R5/R6 if user workflows justify native recording. |

---

## 7. Execution & orchestration plan (Waves 1–3)

### 7.1 Mission & key results

Execute the next three product slices (**R3 multi-window W2–W3**, **R8 headless hardening**,
**R9 S4 core-backed surfaces**, and **R5 desktop perception parity**) while minimizing
total token spend through **graph-shaped parallelism**, **persistent per-crate small-model
owners**, **zero-cost pre-flight scouts**, and **compiler-guided mechanical codemods**.

**Key results (observable outcomes for Waves 1–3):**
1. **KR1 (Multi-window desktop — R3 W2–W3):** Opening a second CrabScape window (`Cmd-N`)
   creates a second live Rune + CEF window backed by one shared workspace writer, routes
   address/omnibox/pane/approval chrome per window, closes a window on its last tab, quits
   cleanly on its last window with zero helper leaks, and passes all workspace + packaged
   `shell-control.py` checks.
2. **KR2 (Zero parallel-test flakiness & clean docs):** `cargo +1.99.1 test --workspace
   --all-features --locked` passes reliably under default parallel threads with zero temp-dir
   collisions, and `#25` (provenance marked-not-enforced) is explicitly documented in
   `AGENT-SURFACE.md`.
3. **KR3 (Hardened remote-ready headless — R8):** `crab-headless` supports authenticated
   TCP/loopback transport (`--tcp-token`, refusing unauthenticated non-SSH remote binds),
   enforces idle-tab reclamation and per-tab memory bounds, and documents the container-vs-VM
   boundary.
4. **KR4 (Core-backed approvals/stores & desktop parity — R9 S4 + R5):** `crab-cef` /
   `crabscape` gains `get_console` and frame-scoped reads (`list_frames`, `frame_id`) matching
   `crab-headless`'s envelope semantics, and shell surfaces (approvals, downloads, recovery)
   read shared core state.

### 7.2 Assumptions & locked interface contracts

- **Runtime constraints:** macOS arm64, Rust `1.99.1`, pinned Rune (`cfd4340f`) and CEF
  `150.0.9`. Subagents run via `subagent(explore)` (read-only) and `subagent(general)`
  (read/write) with fresh contexts unless resumed via `sessionID`.
- **Parent role (fixed):** `opencode/gemini-4-neon` owns scope, contract locking, DAG join
  integration, final verification judgment and git commits; never used for mechanical edits
  or boilerplate test runs.
- **Live model catalog (verified via `tools.opencode.models` on provider `opencode`):**
  - **Free scout tier ($0/$0):** `opencode/deepseek-v4.1-flash-free` (`low`/`high`/`max`) and
    `opencode/tidepool-alpha-free` (`minimal`..`max`).
  - **Default Luna workhorse ($0.10/$0.50 per M, $0.01 cache read):** `opencode/gpt-6-luna`
    (`none`/`low`/`medium`/`high`/`xhigh`/`max`).
  - **Cross-family small reviewer ($0.10/$0.50 per M, $0.01 cache read):**
    `opencode/claude-haiku-5-5` (`none`/`low`/`medium`/`high`/`xhigh`/`max`).
  - **Escalation tier ($2/$10 per M):** `opencode/gpt-6.2-sol` (`low`..`max`) — used **only**
    for unresolved lifetime/AppKit/security failures after bounded decomposition fails.
  - **Emergency reserve ($8/$40 per M):** `opencode/gpt-6.2-astra` — zero scheduled nodes.

**Locked contracts (settled before Wave 1 fan-out so small models never guess):**

1. **`W2-A` (`crab-state/src/document.rs`):** Add `open_window(&mut self, window_id: WindowID, space_id: SpaceID, profile_id: EngineProfileID, pane_id: PaneID, item_id: SidebarItemID, title: &str, url: Option<String>) -> Result<(), StateError>` and `close_window(&mut self, window_id: &WindowID) -> Result<CloseWindowOutcome, StateError>` (`Closed` vs `LastWindow`). Schema stays `v7` (model already holds `windows: Vec<Window>`).
2. **`W2-B` (`crab-cef/src/runtime.rs` + `macos_application.rs`):** Replace single `core.parent_view`, `core.accessibility_bridge`, `core.native_window_close_guard` (`runtime.rs:3886, 4730–4756`) and global `host_window_number` with `HashMap<HostWindowId, HostWindowAttachment>` (owning `{ parent_view, accessibility_bridge, native_window_close_guard, host_window_number }`) and a host-window number set in `macos_application.rs`. Add `attach_parent_for(HostWindowId, NonNull<c_void>)`, `detach_parent_for(HostWindowId)`, and `create_browser_in_window(HostWindowId, &ProfileSpec, Rect, &str)`; keep existing `attach_parent` / `create_browser_in_profile` delegating to `HostWindowId::PRIMARY` for backward compatibility.
3. **`W2-C` (`crab-app/src/main.rs` + `profiles.rs` + `page_surface.rs`):** Move app-level fields (`main.rs:211–236`, excluding `ui`) into `AppState` shared via `Rc<RefCell<AppState>>`, keeping `WindowState { app: Rc<RefCell<AppState>>, ui: WindowUI }` per Rune window. Relax `workspace.windows.len() != 1` in `profiles::validate_product_document` (`profiles.rs:150, 185`) to `workspace.windows.is_empty()` while requiring every persisted window to be `WindowMode::Normal`. Never hold a `RefCell::borrow_mut()` across a Rune or AppKit re-entrant callback (`on_layout`, `open_window`, `cef_runtime.pump`).
4. **`R8-1` (`crab-headless/src/tcp.rs`):** Keep loopback-only default; add opt-in `--tcp-token-file <path>` (mode `0600`, or generated `0600` token under `<support>/tcp.token`) requiring an initial bearer handshake line before proxying to `read.sock`; non-loopback binds remain refused unless `--tcp-token-file` is active and explicitly opted in.
5. **`R5-1` (`crab-cef` + `crab-agent` + `crab-app`):** `get_console` uses the exact 200-entry per-tab ring and `pageContent` provenance already shipped in `crab-headless`, cleared on navigation and tab close; `list_frames` / `frame_id` mirrors `crab-headless/src/provider.rs`'s wire shape.

### 7.3 Orchestration pattern & cost-minimization architecture

Instead of assigning full features to one frontier model, work flows through a **3-wave
crate-disjoint DAG** using four cost-reduction patterns:

1. **Zero-cost pre-flight scouts (`deepseek-v4.1-flash-free#low`):** Before a paid worker
   touches a multi-file crate, a `$0` read-only `explore` subagent maps exact line ranges,
   call sites and borrow patterns into a <250-word brief (amortizing read tokens off paid
   workers).
2. **Compiler-as-oracle codemod (`gpt-6-luna#low` + `rustc` JSON spans):** For wide
   mechanical refactors like `W2-C` (`state.*` → `app.*`), reuse the `@blob:window-ui-codemod`
   pattern: run `cargo check --message-format=json`, apply deterministic span edits via
   Python, iterate to zero mechanical errors, then use `gpt-6-luna#medium` ONLY on the small
   set of real `RefCell` borrow-scope edges.
3. **Persistent per-crate Luna owners (`gpt-6-luna#medium`):** Reuse ONE `sessionID` per
   crate across sequential nodes (`state-worker`, `cef-worker`, `app-worker`,
   `headless-worker`) to preserve prompt-cache hits ($0.01/M read) and eliminate re-briefing.
4. **Cross-family cheap review gate (`claude-haiku-5-5#medium`):** An independent read-only
   reviewer from a *different* model family checks invariants, tests and safety boundaries at
   $0.10/$0.50 per M; `gpt-6.2-sol#high` ($2/$10) is invoked ONLY if Haiku flags an
   unresolved concurrency, lifetime, AppKit, or security defect.

```mermaid
flowchart LR
  subgraph W1["Wave 1 — Parallel Foundations (Disjoint Crates)"]
    H1["H-1: crab-state temp dirs\n(state-worker / luna#low)"]
    W2A["W2-A: crab-state multi-window\n(state-worker / luna#med)"]
    W2B["W2-B: crab-cef multi-host\n(cef-worker / luna#med)"]
    R81["R8-1: crab-headless auth TCP\n(headless-worker / luna#med)"]
    H2["H-2: AGENT-SURFACE #25 doc\n(scout / deepseek-free -> parent)"]
    H1 --> W2A
  end

  subgraph W2["Wave 2 — Join & Multi-Window Shell + Headless Bounds"]
    SC1["SC-1: crab-app borrow map\n(scout / deepseek-free#low)"]
    W2C["W2-C: Rc<RefCell<AppState>> + Window2\n(app-worker / luna#low codemod -> #med)"]
    W2V["W2-V: Cross-family review + live smoke\n(reviewer / haiku#med + parent)"]
    R82["R8-2: idle tabs + mem caps + VM.md\n(headless-worker / luna#med)"]
    W2A --> W2C
    W2B --> W2C
    SC1 --> W2C
    W2C --> W2V
    R81 --> R82
  end

  subgraph W3["Wave 3 — Parallel Product Slices (After W2-V Green)"]
    W3A["W3-A: per-window chrome & reopen\n(app-worker / luna#med)"]
    R94["R9-4A: core-backed approvals/downloads\n(state-worker + app-worker / luna#med)"]
    R51["R5-1: crab-cef get_console + frames\n(cef-worker / luna#med -> haiku#med)"]
    R41["R4-1: settings store + archive restore\n(state-worker / luna#med)"]
    W2V --> W3A
    W2V --> R94
    W2V --> R51
    W2V --> R41
  end
```

### 7.4 Team & model assignments

| Role (reusable session) | Dispatch type | Model tier | Exact model / variant | Owned write scope | Objective & stopping rule |
|---|---|---|---|---|---|
| `scout` | `subagent(explore)` | Tier 0 (Free) | `opencode/deepseek-v4.1-flash-free#low` | Read-only (none) | Trace call sites, `RefCell` borrow hazards, test failure logs; stop once brief is <250 words with file:line citations. |
| `state-worker` | `subagent(general)` | Tier 1 (Luna) | `opencode/gpt-6-luna#low` → `#medium` | `rust/crab-state/**` | Own `H-1`, `W2-A`, `R4-1`; keep single persistent session across sequential nodes. |
| `cef-worker` | `subagent(general)` | Tier 1 (Luna) | `opencode/gpt-6-luna#medium` (`#high` if unsafe AppKit tricky) | `rust/crab-cef/**`, `rust/crab-cef-core/**` | Own `W2-B`, `R5-1` (CEF half); enforce main-thread & ObjC retain invariants. |
| `app-worker` | `subagent(general)` | Tier 1 (Luna) | `opencode/gpt-6-luna#low` (codemod) → `#medium` | `rust/crab-app/**` | Own `W2-C`, `W3-A`, `R9-4A` (UI half); run `rustc` span codemod first before hand edits. |
| `headless-worker` | `subagent(general)` | Tier 1 (Luna) | `opencode/gpt-6-luna#medium` | `rust/crab-headless/**`, `rust/crab-browser-core/**` | Own `R8-1`, `R8-2` in parallel with desktop work; zero contention with macOS crates. |
| `reviewer` | `subagent(explore)` | Tier 1B (Small) | `opencode/claude-haiku-5-5#medium` | Read-only (none) | Independent cross-family invariant, borrow, safety and regression review at join gates (`W2-V`, `R5-1`). |
| `escalator` (on demand) | `subagent(general)` | Tier 2 (Sol) | `opencode/gpt-6.2-sol#high` | Narrowed blocker file only | **Unscheduled.** Invoked only after 2 failed bounded Luna attempts or a concrete Haiku invariant finding (e.g., AppKit retain cycle or `RefCell` re-entrancy deadlock); return routine follow-up to Luna once settled. |
| `parent` | Fixed session | Orchestrator | `opencode/gemini-4-neon` | Contracts, `MASTER-PLAN.md`, trivial doc edits, integration | Lock contracts, launch DAG waves, run live packaged verification (`build-rust-app.py` / `shell-control.py`), commit verified slices, hold HITL decisions. |

### 7.5 Enumerated backlog (Waves 1–3)

| ID | Work | Owner / dispatch | Tier | Model / variant | Depends on | Done when |
|---|---|---|---|---|---|---|
| **H-1** | Fix parallel-test temp-dir collisions in `crab-state` (`store.rs:1029`, `bookmarks.rs`, `downloads.rs`, `history.rs`) using atomic counter + pid dirs | `state-worker` / `subagent(general)` | Tier 1 | `opencode/gpt-6-luna#medium` | — | **Done (`8202a30e`).** 5 consecutive parallel runs green. |
| **H-2** | Close `#25`: document in `AGENT-SURFACE.md` that provenance is marked, not enforced, naming the two exceptions and what enforcement requires | `parent` (trivial direct edit) | Parent | `opencode/gemini-4-neon` | — | **Done (`693fac5f`).** `AGENT-SURFACE.md` §12 updated cleanly. |
| **W2-A** | Add `open_window` & `close_window` reducers + contract tests in `crab-state/src/document.rs` and `tests/state_contract.rs` | `state-worker` (same session as `H-1`) | Tier 1 | `opencode/gpt-6-luna#medium` | `H-1` | **Done (`8202a30e`).** `open_window`, `close_window` (`CloseWindowOutcome`), v7 round-trip tests pass. |
| **W2-B** | Refactor `crab-cef` `RuntimeCore` & `macos_application.rs` to per-window `HostWindowAttachment` (`attach_parent_for`, `detach_parent_for`, `create_browser_in_window`) | `cef-worker` / `subagent(general)` | Tier 1 | `opencode/gpt-6-luna#medium` | — | **Done (`90d943d0`).** 82 `crab-cef` tests pass; single-window wrappers preserved. |
| **SC-1** | Pre-flight borrow audit of `rust/crab-app/src/*.rs` for `State` → `Rc<RefCell<AppState>>` + `WindowUI` (flag callbacks that re-enter `State`) | `scout` / `subagent(explore)` | Tier 0 | `opencode/deepseek-v4.1-flash-free#low` | — | **Done ($0).** Mapped `attached`, borrow hazards, quit drain, and Rune `open_window` API. |
| **R8-1** | Add opt-in bearer token auth (`--tcp-token-file`, `0600` token) to `crab-headless/src/tcp.rs` + unit/smoke tests | `headless-worker` / `subagent(general)` | Tier 1 | `opencode/gpt-6-luna#medium` | — | **Done (`706bff4b`).** `O_NOFOLLOW` `0600` token + constant-time `AUTH` handshake + 5 tests pass. |
| **W2-C** | Split `State` into `Rc<RefCell<AppState>>` + `WindowState { app, ui }`, relax `profiles.rs:150,185`, wire `Cmd-N` / `open_window` and per-window `sync_browsers` + `page_surface` | `app-worker` / `subagent(general)` | Tier 1 | `opencode/gpt-6-luna#medium` | `W2-A`, `W2-B`, `SC-1` | **Done (`00e115a1`).** 86 `crab-app` tests pass; all `W2-V` review findings fixed with regressions. |
| **W2-V** | Independent review of `W2-A/B/C` (AppKit retain/drop, `RefCell` borrow safety, one-writer lock) + packaged disposable multi-window smoke | `reviewer` + `parent` | Tier 1B + Parent | `opencode/claude-haiku-5-5#medium` + parent | `W2-C` | **Done 2026-11-23.** Review caught 7 bugs (fixed in `00e115a1`); live packaged disposable smoke passed: `new_window` (socket + ⌘N), secondary ⌘W leaves app alive, quit → app exits with 0 leaked `CrabScape Helper` processes, and relaunch restored both windows. |
| **R8-2** | Add idle-tab reclamation & per-tab memory check in `crab-browser-core` / `crab-headless`; add isolation note & optional systemd template to `VM.md` | `headless-worker` (same session as `R8-1`) | Tier 1 | `opencode/gpt-6-luna#medium` | `R8-1` | **Done (`706bff4b`).** `--idle-tab-secs`, 32 KiB text bound, `VM.md` isolation, `crab-headless.service.example` (15 tests pass). |
| **W3-A** | Per-window chrome polish (address, omnibox, approvals, pane geometry follow window) + dock reopen restores last closed window | `app-worker` (same session as `W2-C`) | Tier 1 | `opencode/gpt-6-luna#medium` | `W2-V` | **Done (`be1b75c2`).** Approvals and permission badges moved into `WindowUI`; two-window tests cover independent address, suggestions, overlays, sidebar, pane selection, split widths and approval resolution; `App::on_reopen` restores the closed window's tabs. |
| **W3-B** | Live-smoke follow-up: route app/menu commands to the focused window, add native accelerators so shortcuts beat the CEF first responder, make `⌘W` close a tab (not the window) and disambiguate `⌘⇧T` from `⌘T` | `app-worker` | Tier 1 | `opencode/gpt-6-luna#medium` | `W3-A` | **Done (`8da4bd15`).** `HostWindowId` carried through the application-command queue and drained per window; `⌘T`/`⌘⇧T`/`⌘W`/`⌘⇧W`/`⌘N` verified live in the packaged app, tab closed/restored in the focused window only. |
| **R9-4A** | Wire shell-owned approvals, downloads and recovery surfaces to read shared core data (R9 S4) | `state-worker` + `app-worker` | Tier 1 | `opencode/gpt-6-luna#medium` | `W2-V` | Shared test proves person approval & download state visible consistently to shell and agent. |
| **R5-1A** | Add bounded 200-entry per-browser `ConsoleBuffer` to `crab-cef` (sentinel-filtered, cleared on nav/close) | `cef-worker` (same session) | Tier 1 | `opencode/gpt-6-luna#medium` | `W2-B` | **Done (`d8eaff36`).** `ConsoleEntry`/`ConsoleSnapshot`/`CefRuntime::console_messages`, 90 `crab-cef` tests pass. |
| **R5-1B** | Wire desktop `get_console` (via `crab-cef::console_messages`) + `list_frames` / `frame_id` into `crab-agent` & `crab-app` | `cef-worker` + `app-worker` + `reviewer` | Tier 1 + 1B | `opencode/gpt-6-luna#medium` + `haiku#medium` | `R5-1A`, `W2-C` | Desktop agent tests pass `get_console` (`pageContent` provenance) and `list_frames`; catalog/capabilities remain honest. |
| **R4-1** | Add typed `Settings` store (`settings.json`, atomic + corrupt quarantine) & `archive` restore / undo reducer in `crab-state` | `state-worker` (same session) | Tier 1 | `opencode/gpt-6-luna#medium` | `W2-A` | **Done (`463f3db3`).** `SettingsFileStore` + `restore_last_closed_tab`, 127 `crab-state` tests pass. |
| **R4-1B** | Wire `SettingsFileStore` & `restore_last_closed_tab` (`Cmd-Shift-T`) into `crab-app` UI & persistence | `app-worker` (same session) | Tier 1 | `opencode/gpt-6-luna#medium` | `R4-1`, `W2-C` | `settings.json` persists & loads search template/zoom; `Cmd-Shift-T` restores closed tab in `crab-app` tests. |

### 7.6 Wave 1 dispatch-ready briefs

All four Wave 1 briefs have **strictly disjoint file ownership** and can launch concurrently
the moment execution is authorized:

- **Brief `state-worker` (`H-1` → `W2-A`, `opencode/gpt-6-luna#low` then `#medium`):**
  - *Owned files:* `rust/crab-state/src/{store.rs,bookmarks.rs,downloads.rs,history.rs,document.rs}`, `rust/crab-state/tests/state_contract.rs`.
  - *Task:* (1) Replace pid-only temp paths in `store.rs:1029,1049,1061` (and verify `bookmarks`/`downloads`/`history`) with an `AtomicU64` + pid unique dir helper so parallel tests never collide. (2) Implement locked `W2-A` reducers `open_window` and `close_window` (`Closed` / `LastWindow`) with v7 round-trip & transactional stale-ID tests.
  - *Check & handoff:* Run `cargo +1.99.1 test -p crab-state --all-features --locked` (5 parallel runs); return changed files, test counts, and exact signatures added.
- **Brief `cef-worker` (`W2-B`, `opencode/gpt-6-luna#medium`):**
  - *Owned files:* `rust/crab-cef/src/{runtime.rs,macos_application.rs,lib.rs}`, `rust/crab-cef-core/src/lib.rs`.
  - *Task:* Implement locked `W2-B` multi-window host map (`HostWindowId`, `HostWindowAttachment { parent_view, accessibility_bridge, native_window_close_guard, host_window_number }`, `attach_parent_for`, `detach_parent_for`, `create_browser_in_window`), preserving existing single-window methods via `HostWindowId::PRIMARY`. Update `macos_application.rs` from single `Option<isize>` to a set of host window numbers.
  - *Check & handoff:* Run `cargo +1.99.1 check --workspace --all-features --all-targets --locked` and `cargo +1.99.1 test -p crab-cef -p crab-cef-core --all-features --locked`; report exact API signatures and any AppKit drop-order nuances.
- **Brief `headless-worker` (`R8-1`, `opencode/gpt-6-luna#medium`):**
  - *Owned files:* `rust/crab-headless/src/{tcp.rs,main.rs}`, `rust/crab-headless/tcp_smoke.py`.
  - *Task:* Implement locked `R8-1` opt-in `--tcp-token-file` authentication on `tcp.rs` (constant-time compare, `0600` file enforcement, refuse unauthenticated connections before opening `read.sock`, keep loopback-only default). Add unit tests in `tcp.rs` and cover auth pass/fail in `tcp_smoke.py`.
  - *Check & handoff:* Run `cargo +1.99.1 test -p crab-headless --all-features --locked` and `cargo +1.99.1 check -p crab-headless --all-targets --locked`; return changed files, CLI flags, and test output summary.
- **Brief `scout` (`SC-1`, `opencode/deepseek-v4.1-flash-free#low`, read-only):**
  - *Inputs:* `rust/crab-app/src/*.rs` (specifically `main.rs`, `page_surface.rs`, `profiles.rs`, `lifecycle.rs`, `control.rs`, `agent_journey.rs`).
  - *Task:* Produce a <250-word borrow-safety map for `W2-C`: (1) list every callback that can re-enter `State` (`on_layout`, `on_click`, `poll`, `open_window`), (2) list all `State` fields staying in `AppState` vs `WindowUI`, (3) note every single-window assumption (`windows[0]`, `windows.len() != 1`) by `file:line`.
  - *Handoff:* Structured bullet list with `file:line` citations only; no edits.

### 7.7 Scope boundaries, risks & backout

- **In scope (Waves 1–3):** `H-1`, `H-2`, `W2-A/B/C/V`, `R8-1/2`, `W3-A`, `R9-4A`, `R5-1`, `R4-1`.
- **Explicitly deferred (out of Waves 1–3):** `W4` cross-window tab tear-out, R3 chat/Snip (blocked on real backends), R4 terminal/PTY & Print/PDF, R5 `crab-agentd`/CLI/HTTP transport, R6 75-case qualification & signing, and the **6 open HITL decisions** (`#9`, `#12`, `#22`, `#26`, `#28`, `#71` — workers never guess on these).
- **Consequential risks & backout:**
  - *`RefCell` runtime borrow panics in `W2-C`:* Mitigated by `SC-1` borrow map + rule that borrows are dropped before any `engine.borrow_mut()`, `open_window()`, or Rune callback; caught by Haiku review (`W2-V`) and packaged multi-window smoke.
  - *AppKit `NSView` / `NativeWindowCloseGuard` dangling pointer on window close:* Mitigated by explicit `detach_parent_for(HostWindowId)` draining child browsers before dropping the `Retained<NSView>` and removing the window number from `macos_application`; verified by 0-helper-leak exit audit.
  - *Workspace persistence corruption:* Schema stays `v7`; `WorkspaceFileStore` atomic write + `.lock` + corrupt quarantine remain untouched; every wave runs in disposable support dirs only (never touching real personal support dirs). Backout is a clean `git revert` per slice commit (no irreversible data migration).

### 7.8 Escalation, review stopping & verification

- **Escalation rule:** When a Luna worker hits a blocker, the parent first checks whether a
  missing fact, file reference, or unlocked contract caused it. Supply the fact or split the
  node. Escalate **only the isolated question** to `opencode/gpt-6.2-sol#high` after **two**
  failed bounded attempts (or immediately if a genuine architecture/lifetime deadlock appears).
  Never repeat an unchanged prompt on a larger model; return routine edits to Luna once
  resolved.
- **Review stopping condition:** One cross-family `claude-haiku-5-5#medium` read-only review
  at each wave join gate (`W2-V`, `R5-1`), plus a single focused recheck after any fix. Do
  not run large-model reviews on trivial doc/temp-dir fixes or re-run checks already green on
  the exact integrated commit.
- **Exact verification commands (run affected crate tests during work; integrated gate at wave join):**
  - *Automated local workspace gate:*
    ```sh
    cargo +1.99.1 fmt --manifest-path rust/Cargo.toml --all -- --check
    cargo +1.99.1 check --manifest-path rust/Cargo.toml --workspace --all-features --all-targets --locked
    cargo +1.99.1 test --manifest-path rust/Cargo.toml --workspace --all-features --locked
    python3 -m unittest discover -s scripts -p 'test_*.py'
    ```
  - *Live native packaged verification (at `W2-V` join, parent-run, disposable support dir):*
    ```sh
    python3 scripts/build-rust-app.py --profile dev --receipt .cache/crab-rust/build.json
    python3 scripts/package-rust-app.py --build-receipt .cache/crab-rust/build.json --output dist/CrabScape-Disposable.app --disposable
    # Launch with --agent-ui and drive via scripts/shell-control.py; verify 2nd window lifecycle + 0 leaked helper processes on quit
    ```
  - *Live headless verification (at `R8-1`/`R8-2`, local Chrome/Chromium):*
    ```sh
    python3 rust/crab-headless/tcp_smoke.py ...
    python3 rust/crab-headless/eval.py --binary rust/target/debug/crab-headless --chrome '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
    ```

### 7.9 Execution gate

- **Completed so far (2026-11-23):** Wave 1 (`H-1`, `H-2`, `W2-A`, `W2-B`, `SC-1`, `R8-1`),
  Wave 2 (`W2-C`, `W2-V` cross-family review + fixes, `R8-2`), Wave 3 foundations
  (`R4-1`, `R5-1A`) and the Wave 3 product slices (`R4-1B`, `R5-1B`, `R9-4A`, `W3-A`, `W3-B`)
  are committed on `main` (`8da4bd15`) with **409 distinct Rust tests** +
  **13 Python packaging tests** passing.
- **Wave 3 complete (2026-11-23):** `R4-1B`, `R5-1B`, `R9-4A`, `W3-A` and `W3-B` are committed
  (`1cd9f148..8da4bd15`) with **409 distinct Rust tests** + **13 Python packaging tests** green.
  Live packaged smoke verified: `⌘N` on first press, `⌘T`/`⌘W`/`⌘⇧T`/`⌘⇧W` acting on the focused
  window only, tab close/restore, last-window close quitting with 0 leaked CEF helpers, and
  multi-window restore on relaunch.
- **Next executable steps:** Wave 4 cross-window tab drag, the Wave 2/3 leftovers in §7.5
  (`R8-3` per-tab memory, `R6` native CEF gaps), or the opt-in repo hygiene/HITL items below.

---

## 8. Validation policy

**Rust work is gated by Rust checks and actual Rust behavior.** Workspace formatting,
all-feature/all-target checks, the core/application test suites (`409` distinct Rust tests +
`13` Python SDK/packaging tests) and the affected native journeys. Run only existing, relevant
commands; a planned helper is not evidence that a check ran. Source-export validation uses a
separate Cargo target directory, because reused test binaries can embed the previous
checkout's `CARGO_MANIFEST_DIR`.

The agent contract is **69 descriptors** (**20 executable** in desktop `crabscape`, **28
executable** in `crab-headless`). Preserve catalogue, capability/refusal and data-format
semantics; any intentional change updates [`AGENT-SURFACE.md`](AGENT-SURFACE.md), fixtures,
policy and tests together. Do not turn a declared-but-unimplemented tool into a passing result.

### Acceptance carried into the milestones

The [75-case ledger](evidence/gate-ledger.json) remains **0 Pass / 44 Partial / 31 Not run /
0 Fail / 0 Blocked** (its existing receipts are historical Swift/spike runs). Development
acceptance does not change a case status, and Rust qualification does **not** require
rebuilding or comparing against the retired Swift baseline.

| IDs | Rust acceptance to complete |
|---|---|
| `VG-00/01`, `SET-01..05` | Identify the packaged Rust build/source inputs and verify startup, preferences and restart. |
| `VG-02..06r/06`, `VG-15/16`; `AUTH-03/04/05` | Extend accepted disposable isolation/auth/private journeys to remaining retention, real-provider/keychain, crash, renderer/refcount and teardown coverage. `AUTH-05` stays Not run under its exact exception. |
| `VG-07/08/09/10` | Qualify navigation, redirects/popups/TLS, clipboard/drag/forms, web/media and pane/focus/geometry through the Rust owner. |
| `VG-11/12/13`; `REL-01..05` / `AX-01..04` | Renderer/crash/occlusion/sleep resilience, keyboard/IME/VoiceOver/text scale, sustained use, `cef_shutdown` hang resolution, and twenty clean lifecycle runs without helper/PTY leaks. |
| `VG-14`; `STORE-01..06` / `TAB-02` / `MAC-02..05` | Complete codecs/stores, one-writer recovery, private/agent boundaries and real-store behavior against the retained contracts. |
| `ARD-03a` / `REL-04`; `KIT-01` | Measure Rust launch, input, layout, CPU, wakeups and full-process memory against pinned scenarios on a Rust harness (no Swift baseline dependency). |

Public cutover or release requires current Pass evidence for every required case except
[AUTH-05](evidence/auth05-gate-exception.json), plus the packaged acceptance in R6.

---

## 9. Decisions, security boundary, and retained scope

| ID / stream | State |
|---|---|
| `DEC-1` / `F1`; `WS-A` / `A1–A6`; `B2` | Qualify the Rust distribution channel, sandbox/entitlements, Developer ID/notarization, clean-Mac install, owned feed/archive, update and rollback. Swift signing docs/workflows are retired and do not establish a Rust pass. [`RELEASE-THREAT-MODEL.md`](RELEASE-THREAT-MODEL.md) still governs what must be proven, but must be updated for Rust surfaces (`shell-control.sock`, `crab-headless`, `rust-agent-*`) and backed by a Rust ratchet script (the old shell script was retired). |
| Rust security review | [`SECURITY-REVIEW.md`](SECURITY-REVIEW.md) covers only the retired Swift boundary (`2026-10-23`). Before R6 release, complete an independent review of `crab-agent`, `crab-cef`, `crab-headless` and `shell-control.sock` (including the `data:text/html,<script>` finding from `.plan/kitesurf.md`), plus the still-owed human security review. |
| `DEC-2` / `C1`; `WS-C` / `C2–C5` | Commercial model undecided; do not invent prices or entitlement limits. Core browsing and the safety boundary stay outside a paywall. |
| `DEC-3`; `WS-D` / `D1–D5` | Remote collection stays a product/privacy decision. Local diagnostics only; no telemetry service, page-content analytics or session replay. |
| `DEC-4` | Keep verified download, signature verification, atomic install and relaunch in the Rust update path. |
| `DEC-5` | Shared workspace, one controller per window, one persistence owner. |
| `WS-F` / `F1–F4`; `D-KIT-1/2`; `KIT-02`; `#12` | Before release: settle capability vs per-origin policy (`#12`/`D-KIT-1`) and post-settle enforcement (`D-KIT-2`), implement the destination guard (`KIT-02`), and validate signed-artifact boundaries. `navigate:private-network` stays a proposal. |
| Open HITL decisions | `#9` (hand-off verb vs `ask_user` extension), `#12` (origin allowlist: setting vs signed policy), `#22` (reaffirm/amend no-WebMCP principal rule), `#26` (long-running task model), `#28` (scoped cross-session agent memory vs none), `#71` (writer idle-reclaim policy). |
| `MCE-01..MCE-06` | Preserve the [integration contract](.plan/mcp-events-integration.md). Note: `services/mcp-events-relay/` is **not on `main`** (only preserved in `wip/rust-agent-interaction-parked`); hosted deployment and real binding/delivery remain separate from product milestones. |
| Jev task driver | The Swift Jev bounded task driver (`.plan/browser-task-driver.md`) was retired with Swift and is not ported to Rust; `scripts/jev-smoke.sh` is an unreferenced standalone script pending a keep-or-delete choice. |
| Deferred / rejected | No engine fork or second desktop engine, no WebMCP, no generic eval/JS, no remote page principal, no bundled model, no new sync service, no simultaneous Windows/Linux/App Store desktop release. The R8 headless service is a separate Chromium/CDP backend with no desktop-parity claim. Reopen the desktop engine only for a documented blocker and explicit decision. |

---

## 10. Rules

- Inspect current source, receipts and data paths before dispatch. Reuse `crab-state`,
  `crab-cef`, `crab-agent`, `crab-protocol`, `crab-browser-core` and the accepted Rune
  modules; retired code supplies contracts only.
- Preserve one workspace/store owner, exact native request identity and thread/lifetime
  boundaries, immutable agent grants, digest-only audit and explicit approval. The agent
  service stays removable without losing browsing.
- Ship one reviewable journey at a time, with source/binary identity, the relevant automated
  checks and real native evidence. Keep failures, limits and unsupported states explicit.
- Keep one current development preview after acceptance. Preserve user data and useful
  evidence; delete obsolete generated bundles rather than maintaining parallel versions.
- Update this document as milestones land. Nothing in §11 may reintroduce a competing queue.

---

## 11. Document map

Only §3 schedules work. Everything else defers to this plan by role:

| Kind | Documents | Notes |
|---|---|---|
| **Contracts** | [AGENT-SURFACE.md](AGENT-SURFACE.md) (grants, 69 descriptors, refusal, audit), [INTERACTION-SURFACE.md](INTERACTION-SURFACE.md) (person↔agent behavior & predicates), [ARCHITECTURE.md](ARCHITECTURE.md) (engine rationale, domain model & §8 Rust invariants) | Target contracts; historical Swift "as built" sections remain in prose until Rust parity updates them. |
| **Security & release records** | [RELEASE-THREAT-MODEL.md](RELEASE-THREAT-MODEL.md), [SECURITY-REVIEW.md](SECURITY-REVIEW.md) | Predate the Rust port; update for Rust surfaces before R6 release (§9). |
| **Designs for live milestones** | [.plan/shell-on-core.md](.plan/shell-on-core.md) (R9 S1–S5), [.plan/pane-workspace.md](.plan/pane-workspace.md) (panes, windows W0–W4), [.plan/headless-linux.md](.plan/headless-linux.md) + [rust/crab-headless/VM.md](rust/crab-headless/VM.md) (R8), [.plan/harbour-design-target.md](.plan/harbour-design-target.md) + [.plan/harbour-feel.md](.plan/harbour-feel.md) (R3 look & feel), [.plan/profile-parity.md](.plan/profile-parity.md) (R2.1), [.plan/agent-mode-ux.md](.plan/agent-mode-ux.md) (R5 UX), [.plan/mcp-events-integration.md](.plan/mcp-events-integration.md) (MCE), [.plan/basic-browser-validation.md](.plan/basic-browser-validation.md) (the 75 cases), [.plan/rune-cef-osr.md](.plan/rune-cef-osr.md) (R10) | Design references only; never override §3. |
| **Research & dated decisions** | [.plan/agent-landscape.md](.plan/agent-landscape.md), [.plan/agent-landscape-2.md](.plan/agent-landscape-2.md), [.plan/agent-surface-gaps.md](.plan/agent-surface-gaps.md), [.plan/agent-first-browser-gaps.md](.plan/agent-first-browser-gaps.md), [.plan/agent-benchmark.md](.plan/agent-benchmark.md), [.plan/ardia-benchmark-research.md](.plan/ardia-benchmark-research.md), [.plan/kitesurf.md](.plan/kitesurf.md), [.plan/browser-decisions-2026-11.md](.plan/browser-decisions-2026-11.md) | No schedule. |
| **Defect & evidence records** | `FIELD-NOTES*.md`, `.plan/cef-shutdown-latency.md`, `.plan/popup-widget-input.md`, `hillclimb/harbour-ledger.md`, `.plan/*` historical records, [`evidence/`](evidence/README.md) | Dated evidence; [`evidence/README.md`](evidence/README.md) indexes historical receipts. |
| **Retired** | Swift application (`d790af88`), Rune/CEF spike (`897c114e`), Swift `evals/` harness, `PLAN-HISTORY.md`, `HANDOVER.md`, `.plan/{next-steps-orchestrator,orchestration-pipeline,engineering-breakdown,w0-w1-execution-spec}.md` | Git history only. |
