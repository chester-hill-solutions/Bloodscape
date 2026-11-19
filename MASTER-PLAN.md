# CrabScape — the plan

**Updated:** 2026-11-19. **Build:** `main` @ `d790af88` — one Cargo workspace under
[`rust/`](rust/README.md), one product application (`crabscape`), no Swift in the tree.

This is the **only plan**. It owns priority, order, completion criteria and what gets
dispatched next. Everything else in the repository is a contract, a design record or
dated evidence, and none of them schedules work — where an older document says what to
do next, this file has replaced it. The document map at the end says which is which.

**Finished** means the retained CrabScape product builds, runs, persists, serves agents,
packages and releases through Rust/Rune, with accepted behavior and no active app-owned
Swift path. A working preview is not that.

## 1. Where the product is

| | Today |
|---|---|
| Product | `rust/crab-app` → `crabscape`: Rune/Harbour shell over the CEF host, one workspace document, one file-store writer |
| Agent surface | 69 descriptors, 20 executable tools, immutable per-session grants bound to a dedicated Agent profile, approval parking, digest-only audit, pause/resume/end |
| Headless | `rust/crab-headless`: headless Chromium, 28 tools, verified inside a hardened container on the user's x86_64 Ubuntu host |
| Shared core | `crab-browser-core` with a `BrowserCore` trait; CEF (`crab-cef-core`) and headless both pass the same journey |
| Verification | `cargo +1.99.1 test --workspace --all-features --locked` → **344 tests**; fmt and `-D warnings` clean; one CI workflow ([`rust.yml`](.github/workflows/rust.yml)) |
| Retired | The Swift application and the Rune/CEF spike (history at `d4b29067` and `897c114e`); receipts in [`evidence/`](evidence/README.md) |

R1, R2 and R7 are complete. R3, R4, R5, R6, R8 and R9 are the live milestones; the
ordering below is the commitment.

## 2. Classification of work

Three tiers, and only the first is a schedule:

1. **Milestones** (§3) — the product is not finished without them. Ordered; each has an
   observable exit.
2. **Follow-ups** (§4) — known gaps inside a landed slice, fixed when their milestone is
   next touched or when they block a person.
3. **Follow measured need** (§5) — agent/eval/product work that waits for a measured gap.
   It never displaces a milestone.

## 3. Milestones

| ID | State | Deliverable | Observable exit |
|---|---|---|---|
| **R3 — Harbour browser journeys** | in progress | Complete the shell: space organization end to end, **windows** (W1–W4 below), real chat/decision delivery, rendered-pixel Snip, and the HAR-6 rollout of the approved primitives to the remaining views. Tab rows, panes, the material pass and the adaptive sidebar are landed. | Launch → browse → organize/split → connect/review → recover → relaunch works at supported sizes with keyboard and accessibility checks. Snip is capture → review → attach → explicit Send. No simulated Send, implicit grant or page-content logging. |
| **R4 — retained state and native families** | open | Complete codecs and stores for the retained product (settings, history, bookmarks/archive, undo/import, recovery) and the remaining native families (navigation/popup/file/print/PDF/media), plus the terminal/PTY replacement inside the Rust CEF owner. | Required stores migrate safely, preserve supported IDs and fields, refuse unsupported or corrupt data, and restore the supported topology under one writer. Native journeys prove success, refusal, cancellation and process cleanup. Terminal works without SwiftTerm. |
| **R5 — agent service and CLI** | in progress | Finish the remaining tool families (frame-scoped reads, the declared wait/console verbs), approval/lease/document-identity backends, typed provider IPC, `crab-agentd`, CLI/MCP clients, stdio/loopback transports, discovery and supervision. | Retained agent behavior executes through Rust backends with compatible wire/error/refusal semantics, exact session/profile authority and digest-only audit. Service failure or disconnect leaves browsing and user work intact. Unsupported states are explicit. |
| **R6 — integrated product qualification** | open | Run the product acceptance on the packaged Rust app: browser, store, accessibility, lifecycle, security and performance cases; qualify signed helpers/framework, real-profile/keychain migration, clean-Mac install/update/recovery and release operations. The signing and update contracts have to be written for the Rust artifact (the Swift-era signing document is retired with the tree). | Current evidence for the same Rust candidate satisfies the required gate cases, including repeated clean lifecycle, no lost work or owned-process leaks, boundary checks and tested recovery. AUTH-05 keeps its exact exception. |
| **R8 — headless Linux VM service** | in progress | Maintain `crab-headless` as its own backend: image, VM operations, authenticated transport and resource bounds. | Remaining: authenticated TCP/loopback transport for clients that cannot mount the Unix socket (never unauthenticated), per-tab/idle and screenshot bounds plus a maximum client count, a systemd unit and health probe, the container-versus-VM isolation note, and making the GHCR package pullable without credentials (it is private today). |
| **R9 — shell on the browser core** | in progress | S1–S3a/S3b are done: the core is agent-free, CEF and headless implement `BrowserCore`, the shell browses through it (`with_browser_core`), and `page_surface` owns the native slot, resize and parking. | Remaining: **S3 rest** — tab creation and the window-chrome verbs (resize, focus, find, dialogs, downloads) move behind the trait or are explicitly modelled as shell-only; **S4** — shell-owned surfaces on core data: a person approves a headless action, inspects a download, and recovers a session, with the agent reading the same state; **S5** — an authenticated remote channel so a desktop shell can drive a VM core with the same UI behavior and no agent-wire access. |

### R3 windows (W1–W4)

Rune supports real multiple windows, and gives each window its **own state value**
(`WindowSpec::new`, `open_window`), so the app half has to be shareable while the window half
stays per window. Design and field audit:
[`.plan/pane-workspace.md`](.plan/pane-workspace.md#windows-w0-design-2026-11-18).

- **W1 — state split. Done 2026-11-19.** The 40 window-level fields live in `WindowUI`
  (`rust/crab-app/src/main.rs`); every call site reads `state.ui.*`, so the two layers are
  visible in the field path and Rust keeps field-level borrows. 344 tests, fmt, `-D warnings`
  and a driven packaged run are green. Wide but type-driven: rustc's own spans did the edit.
- **W2 — open a second window.** Share the app half and give each Rune window its own
  `WindowUI`: a `WindowID` in the document, `sync_browsers` and the native slot per window,
  and closing a window when its last tab goes.
- **W3 — per-window chrome.** Address, omnibox, pane geometry and approval panels follow the
  window; dock "reopen" restores the last closed window.
- **W4 — tabs between windows.** Reuse the placement reducer on tear-out.

## 4. Follow-ups

Known gaps inside landed work. Fix when their milestone is next touched, or immediately if
a person hits them.

| Area | Gap |
|---|---|
| Shell control | The pane gestures are driven and unit-tested, but divider drag and tab-row → pane-header drop still want one human confirmation each. |
| Tab rows | Rename is a double-click (Finder's slow double-click is not distinguishable through the row API); the menu is capped to the chrome width because the native page paints above Rune content. |
| Headless | Frame-scoped reads and the remaining desktop-only verbs; container health beyond `--check`. |
| Profiles | Importing a Swift-era workspace is out of scope deliberately; private identity is recreated on restart. |
| Pane menu | `Split right` / `Split down` live in the pane's `⋯` panel; the footer is `New tab` only. `crab-state` still models folders, but the chrome no longer creates them. |

## 5. Follow measured need

Extend only when an observed gap justifies it; none of this displaces §3.

| IDs | Obligation |
|---|---|
| ARD-01a → ARD-01b | Before relying on eval scores: independently failing verdict controls, immutable batch metrics, UTF-8 bytes, elapsed/tool time and complete local call/model records. |
| ARD-02 → ARD-04 / S37 stage 1 | After trustworthy records: pinned local tasks, reset/deadline/teardown, independent scripted checks. Acceptance per ID: [ARD register](.plan/ardia-benchmark-research.md#adoption-register-ard-ids-2026-11-11). |
| S28/S30; S31–S36; ARD-05/06/07; ARD-03b | Extend only observed shortcut/read/diff/provenance/destination/owned-file gaps; inspect existing code before porting. No automatic paid matrix, no new generic JS surface. |
| Interaction remainder | Apply unmet [interaction requirements](INTERACTION-SURFACE.md) to R3/R5. Landed cooperation/provenance work supplies behavior references, not automatic acceptance. |

## 6. Next dispatch

1. **R3 windows W2** — share the app half, give each Rune window its own `WindowUI`, and
   open a second window from the document.
2. **R3 chat/Snip** only when the model and capture backends exist; never a composer that
   cannot send.
3. **R9 S4** — approvals, downloads, history/bookmarks and recovery reading core state, so
   a person can approve a headless action and see the same state the agent does.
4. **R5** — frame-scoped reads and the declared wait/console verbs, then the daemon and
   transports.
5. **R8** — the authenticated transport and resource bounds, then a public pull.
6. **R6** — one family at a time, on the packaged candidate.

Use the smallest useful swarm with explicit file ownership. Model availability and staffing
are rediscovered at dispatch; old named assignments and PIDs are not instructions.

## 7. Validation policy

**Rust work is gated by Rust checks and actual Rust behavior.** Workspace formatting,
all-feature/all-target checks, the core/application test suites and the affected native
journeys. Run only existing, relevant commands; a planned helper is not evidence that a
check ran. Source-export validation uses a separate Cargo target directory, because reused
test binaries can embed the previous checkout's `CARGO_MANIFEST_DIR`.

The agent contract is **69 descriptors with 20 executable tools**. Preserve catalogue,
capability/refusal and data-format semantics; any intentional change updates
[AGENT-SURFACE.md](AGENT-SURFACE.md), fixtures, policy and tests together. Do not turn a
declared-but-unimplemented tool into a passing result.

### Acceptance carried into the milestones

The [75-case ledger](evidence/gate-ledger.json) remains **0 Pass / 44 Partial / 31 Not run /
0 Fail / 0 Blocked**. Development acceptance does not change a case status.

| IDs | Rust acceptance to complete |
|---|---|
| VG-00/01, SET-01..05 | Identify the packaged Rust build/source inputs and verify startup, preferences and restart. |
| VG-02..06r/06, VG-15/16; AUTH-03/04/05 | Extend the accepted disposable isolation/auth/private journeys to remaining retention, real-provider/keychain, crash, renderer/refcount and teardown coverage. AUTH-05 stays Not run under its exact exception. |
| VG-07/08/09/10 | Qualify navigation, redirects/popups/TLS, clipboard/drag/forms, web/media and pane/focus/geometry through the Rust owner. |
| VG-11/12/13; REL-01..05 / AX-01..04 | Renderer/crash/occlusion/sleep resilience, keyboard/IME/VoiceOver/text scale, sustained use, and twenty clean lifecycle runs without helper/PTY leaks. |
| VG-14; STORE-01..06 / TAB-02 / MAC-02..05 | Complete codecs/migrations, one-writer recovery, private/agent boundaries and real-store behavior against the retained contracts. |
| ARD-03a / REL-04; KIT-01 | Measure Rust launch, input, layout, CPU, wakeups and full-process memory against pinned scenarios; qualify any comparison by engine/build differences. |

Public cutover or release requires current Pass evidence for every required case except
[AUTH-05](evidence/auth05-gate-exception.json), plus the packaged acceptance in R6.

## 8. Decisions and retained scope

| ID / stream | State |
|---|---|
| DEC-1 / F1; WS-A / A1–A6; B2 | Qualify the Rust distribution channel, sandbox/entitlements, Developer ID/notarization, clean-Mac install, owned feed/archive, update and rollback. The Swift signing implementation and its configured workflows do not establish a Rust release pass. [Threat model](RELEASE-THREAT-MODEL.md) still governs what must be proven. |
| DEC-2 / C1; WS-C / C2–C5 | Commercial model undecided; do not invent prices or entitlement limits. Core browsing and the safety boundary stay outside a paywall. |
| DEC-3; WS-D / D1–D5 | Remote collection stays a product/privacy decision. Local diagnostics only; no telemetry service, page-content analytics or session replay. |
| DEC-4 | Keep verified download, signature verification, atomic install and relaunch in the Rust update path. |
| DEC-5 | Shared workspace, one controller per window, one persistence owner. |
| WS-F / F1–F4; D-KIT-1/2; KIT-02 | Before release: settle capability versus per-origin policy and post-settle enforcement, port the destination guard, validate signed-artifact boundaries. `navigate:private-network` stays a proposal. |
| MCE-01..MCE-06 | Preserve the [integration contract](.plan/mcp-events-integration.md); hosted deployment and real binding/delivery are separate from the product milestones. |
| Deferred / rejected | No engine fork or second desktop engine, no WebMCP, generic eval/JS, remote page principal, bundled model, new sync service, or simultaneous Windows/Linux/App Store release. The R8 headless service is a separate Chromium/CDP backend with no desktop-parity claim. Reopen the desktop engine only for a documented blocker and explicit decision. |

## 9. Rules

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
- Update this document as milestones land. Nothing in §10 may reintroduce a competing queue.

## 10. Document map

Only §3 schedules work. These are the documents everything else defers to, by role:

| Kind | Documents |
|---|---|
| Contracts | [AGENT-SURFACE.md](AGENT-SURFACE.md) (grants, descriptors, refusal, audit), [INTERACTION-SURFACE.md](INTERACTION-SURFACE.md) (person↔agent behavior and predicates), [ARCHITECTURE.md](ARCHITECTURE.md) (engine rationale, state and domain model) |
| Designs for live milestones | [.plan/shell-on-core.md](.plan/shell-on-core.md) (R9 S1–S5), [.plan/pane-workspace.md](.plan/pane-workspace.md) (panes, windows W0–W4), [.plan/headless-linux.md](.plan/headless-linux.md) (R8), [.plan/harbour-design-target.md](.plan/harbour-design-target.md) + [.plan/harbour-feel.md](.plan/harbour-feel.md) (R3 look and feel), [.plan/profile-parity.md](.plan/profile-parity.md) (R2.1), [.plan/agent-mode-ux.md](.plan/agent-mode-ux.md) (R5 surface), [.plan/mcp-events-integration.md](.plan/mcp-events-integration.md) (MCE), [.plan/basic-browser-validation.md](.plan/basic-browser-validation.md) (the 75 cases) |
| Research and dated decisions | [.plan/agent-landscape.md](.plan/agent-landscape.md), [.plan/agent-landscape-2.md](.plan/agent-landscape-2.md), [.plan/agent-surface-gaps.md](.plan/agent-surface-gaps.md), [.plan/agent-first-browser-gaps.md](.plan/agent-first-browser-gaps.md), [.plan/agent-benchmark.md](.plan/agent-benchmark.md), [.plan/browser-decisions-2026-11.md](.plan/browser-decisions-2026-11.md); no schedule |
| Records | `FIELD-NOTES-*.md`, the dated `.plan/*` reconciliations, and every receipt in [`evidence/`](evidence/README.md) |
| Retired | The Swift application, the Rune/CEF spike and their documentation (history at `897c114e`); the superseded schedules `.plan/next-steps-orchestrator.md`, `.plan/orchestration-pipeline.md`, `.plan/engineering-breakdown.md` and `.plan/w0-w1-execution-spec.md` (git history); the gate-first queue they encoded |
