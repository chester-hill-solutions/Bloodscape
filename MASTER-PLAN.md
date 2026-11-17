# CrabScape — canonical Rust execution plan

**Updated:** 2026-11-18, America/Toronto. **Decision:** the complete application moves to Rust, with Rune and the Harbour redesign. **Current implementation:** `main` — the Harbour shell, the agent panel and control surface, 20 executable desktop agent tools, the extracted `crab-browser-core`, and a 28-tool headless Chromium VM service (`crab-headless`). R1/R2, bounded R3.1 and the R5.1 interaction slice are accepted below; full product replacement remains open.

This is the **only active execution plan**. It owns priorities, dependencies, completion criteria and the next dispatch. Supporting specifications supply contracts and design detail; their older queues, Swift ownership diagrams and gate-first schedules are superseded here. Earlier execution commentary remains in Git history at `66db8f09` and in the immutable receipts; [PLAN-HISTORY.md](PLAN-HISTORY.md) preserves the earlier program history.

## Plan corpus

Only this file schedules work. The documents below are contracts, research or records; their own "next" sections are historical or supporting, never a competing queue.

| Document | Role |
|---|---|
| [AGENT-SURFACE.md](AGENT-SURFACE.md) | Agent contract: grants, 69 descriptors, refusal and audit semantics. |
| [INTERACTION-SURFACE-PLAN.md](INTERACTION-SURFACE-PLAN.md) | Interaction/action contracts and predicates. |
| [.plan/r5.1-repair.md](.plan/r5.1-repair.md) | R5.1 repair record, root causes and native acceptance. |
| [.plan/agent-mode-ux.md](.plan/agent-mode-ux.md) | Agent-mode control-surface design and implemented slices. |
| [.plan/agent-first-browser-gaps.md](.plan/agent-first-browser-gaps.md) | Product-level gap research against Atlas/Comet/Edge/Dia. |
| [.plan/harbour-design-target.md](.plan/harbour-design-target.md), [.plan/harbour-feel.md](.plan/harbour-feel.md) | Approved Harbour layout and feel rules. |
| [.plan/profile-parity.md](.plan/profile-parity.md) | R2.1 profile slice design. |
| [.plan/agent-landscape.md](.plan/agent-landscape.md), [.plan/agent-landscape-2.md](.plan/agent-landscape-2.md), [.plan/agent-surface-gaps.md](.plan/agent-surface-gaps.md), [.plan/agent-benchmark.md](.plan/agent-benchmark.md) | Research and benchmarks; no schedule. |
| [.plan/browser-decisions-2026-11.md](.plan/browser-decisions-2026-11.md), [.plan/reconciliation.md](.plan/reconciliation.md) | Dated decisions; rationale only. |
| [.plan/next-steps-orchestrator.md](.plan/next-steps-orchestrator.md), [.plan/orchestration-pipeline.md](.plan/orchestration-pipeline.md), [.plan/engineering-breakdown.md](.plan/engineering-breakdown.md), [.plan/w0-w1-execution-spec.md](.plan/w0-w1-execution-spec.md) | Superseded schedules; read for contracts and evidence only. |
| [.plan/rune-ui-migration.md](.plan/rune-ui-migration.md), [.plan/rust-headless-extraction.md](.plan/rust-headless-extraction.md) | Migration references; not active queues. |
| `.plan/basic-browser-validation.md`, `.plan/field-notes-*.md` | Evidence and field records. |

## The Rust decision

The user’s direction — “we want to fully off Swift to rust,” followed by “Who cares about Swift” — selects a **Swift-free product**, including its application, stores, agent service/CLI, CEF host/helpers and platform lifecycle. Rust/Rune is the primary engineering target now. This is a product replacement program, beyond an agent extraction or a UI experiment.

- **Build forward in Rust.** Extend the existing Rust owners and Rune UI. Do not add or maintain a Swift browser bridge, Swift store owner, Swift UI adapter or permanent Swift backend for this program.
- **Swift is historical reference material.** Existing source, sanitized fixtures and recorded behavior can explain contracts. A working Swift executable, refreshed Swift comparison build or passing Swift suite is never a prerequisite for Rust work. Preserve unrelated work and user data; this decision does not authorize erasing them.
- **Keep the engine decision.** Retain pinned Chromium/CEF. Rust may call macOS frameworks and CEF’s C/C++ APIs through the existing native boundary. Removing Swift does not require rewriting Chromium or eliminating AppKit before making progress.
- **Advance Rune and Harbour with the product.** Browser organization, adaptive layouts, agent review and real interaction journeys are active work alongside native and service implementation. Their behavioral acceptance travels with each slice.
- **Preserve contracts, not implementation language.** Keep stable IDs, supported store behavior, agent authority/refusal semantics and the current 69-tool catalogue. Extend or deliberately change contracts with corresponding fixtures, policy and documentation.
- **Retire replaced Swift ownership as work lands.** After a replacement family is accepted and its dependents are migrated, remove the obsolete target/path. Complete removal is an explicit milestone; an unused Swift tree is not the finished destination.

Changing engineering authority does not claim that production defaults, real profiles or distribution have already moved. Those changes require the Rust product acceptance below. There is no requirement to keep a live Swift fallback; a controlled recovery artifact protects data and rollback when migration reaches real stores.

## Current Rust baseline

The current product implementation is branch `feat/harbour-har1` at `c8eeb899` (not yet merged or pushed). It carries the Harbour rail/context/chat/settings shell, the accepted profile slice, and the agent surface: 69 descriptors, 20 executable tools, approval parking for sensitive origins, activity/pause/resume/end control. `cargo +1.99.1 test --workspace --all-features --locked --offline` passes **301 tests**. The packaged interaction acceptance passes **101 requests / 16 checks**; its receipt is local and git-ignored at `.cache/crab-rust/r51-actions-validation.json`. The older V29 receipts and preview bundles below remain historical evidence.

| Area | Existing Rust implementation | Remaining scope |
|---|---|---|
| Application and Rune UI | [crab-app](rust/crab-app): primary `crabscape` Cargo target, Harbour rail/context sidebar/chat column, settings, profiles, Find, native review, drafts, windowed CEF pages, live tab titles, rename/pin/reorder, current-space address picker, agent activity and approval sheet; adaptive context sidebar. Nested pane layout is typed in `crab-state` and rendered (one native view per pane, `Split right`) | Complete pane drag/rotate/divider editing, windows, real chat/Snip and the remaining adaptive modes through R3. |
| Domain and persistence | [crab-state](rust/crab-state): typed v7 topology/transitions, unknown-field preservation, atomic save/recovery/refusal, private projection and one writer | Complete retained application stores, schema migrations and full topology; qualify backed-up real-store migration. Disposable preview acceptance is not real-profile acceptance. |
| Native engine and platform | [crab-cef](rust/crab-cef): pinned loader/bindings, helper/pump, native views/input/accessibility, dialogs/close, Find, permissions, downloads, profile contexts and Basic auth | Extend remaining native families and failure coverage, real authentication/keychain, renderer/crash/sleep resilience, IME and VoiceOver. The native Rust host already exists; do not restart that foundation. |
| Agent authority and provider | [crab-agent](rust/crab-agent), [crab-protocol](rust/crab-protocol): policy/grants/sessions, digest audit, all 69 descriptors, 20 executable tools, approval queue and sensitive-site gate, activity/pause/end, personal + session-only Private + dedicated Agent profile under one document/writer | Complete remaining tool backends (frames, waits, console), daemon/provider IPC, production transports, CLI/discovery/supervision and cooperation delivery. |
| Headless VM service | `rust/crab-headless`: headless Chromium over the DevTools pipe, own-tab provider with handles/click/click_at/fill/press/select/scroll/scroll_into_view, top-document DOM outline, console, waits, close_tab, downloads and bounded uploads, frame discovery with frame-scoped handles/outline/fill/click, task eval, headless discovery/socket, one-shot smoke, Dockerfile and Linux CI job | Container qualification on a VM, frame-scoped reads, downloads/uploads, authenticated TCP transport and VM resource bounds. |
| Build and validation | [Product build/package](rust/README.md) uses pinned Cargo Git Rune/wgpu-hal and independently acquired CEF. The Harbour branch passes fmt/check and **312 Rust tests**; the packaged interaction receipt passes 101 requests / 16 checks; the headless smoke passes through its real MCP socket. [Rust CI](.github/workflows/rust.yml) includes these paths. | Remote CI has not been observed. Release-profile, signing/distribution, clean-Mac and real-store/keychain qualification remain open. |
| Legacy footprint | SwiftPM targets, Swift UI/state/agent/native/terminal code and old release paths still exist | They are retirement work, not architectural authority. Historical Swift test totals do not validate Rust or gate its progress. |

Accepted work carries forward through its source/binary evidence. The [browsing](spike/rune-cef/rust-native-browser-validation.json), [store/dialog](spike/rune-cef/rust-native-flows-validation.json), [agent read](spike/rune-cef/rust-agent-read-validation.json), [owned-tab/Find](spike/rune-cef/rust-agent-journey-validation.json), [permission/download](spike/rune-cef/rust-native-services-validation.json), [keyboard](spike/rune-cef/rust-keyboard-validation.json), [persistent-profile](spike/rune-cef/rust-profile-validation.json) and [auth/private](spike/rune-cef/rust-auth-private-validation.json) receipts describe bounded, capture-time acceptance. V25 supersedes V23’s unqualified private-context and Basic-auth gaps; real providers, keychain and broader privacy remain open.

V29 (`dist/CrabScape-Harbour-V29.app`) is historical preview evidence, not the current candidate; its "left open" statement is retired. The Harbour branch is qualified by the receipts named above and by unpackaged preview bundles under `.cache/crab-rust/previews/`. Profile data, evidence/source archives, legacy release artifacts, pinned dependencies and the active Rust cache remain preserved. New product packaging uses the pinned SDK directly.

## Target ownership

| Responsibility | Rust destination and rule |
|---|---|
| Composition, windows, effects and Rune presentation | Product application target in the Cargo workspace, promoted from the current consumer. UI-local edits remain presentation state; domain transitions and persistence use the shared Rust owner. |
| Workspace and application stores | Extend `crab-state` and the existing store boundary. Exactly one authoritative workspace and one writer; no parallel preview store or Swift projection owner. |
| Browser/native lifecycle | Extend `crab-cef` and Rust platform modules. Keep native handles, CEF callbacks and thread/lifetime management inside this boundary. |
| Agent execution | Extend `crab-agent`/`crab-protocol` and the existing browser provider. The service consumes snapshots and approved commands; it does not own a competing workspace or CEF pointers. |
| Shipping toolchain | Cargo builds/tests, pinned native artifacts, Rust product packaging/signing/CI and Rust CLI/service executables. No active SwiftPM, CefSwift, SwiftTerm or `libCrabRuneCEF` dependency at completion. |

## Ordered delivery milestones

These are the active work IDs. Existing T/U/HAR/WS IDs remain traceability to detailed contracts, not competing schedules. R1 and R2 are accepted as the bounded V26 development milestone; R3.1 (V29) and R5.1 are accepted slices. R3 and R5 continue; native/store work can progress when its owner and shared-file boundaries are ready. Daemon completion is not a prerequisite for usable Rune UI.

| ID / priority | Deliverable | Observable exit |
|---|---|---|
| **R1 — complete: primary Rust development application** (`U5.3–U5.4`, early `U6.1`) | Promote the accepted consumer into a product application target under `rust/`; reuse its state, CEF and UI modules. Establish normal launch/configuration, pinned Rune/CEF acquisition, build/package commands and app tests in Rust CI. Keep spike code as fixture/history support rather than a second implementation. | A clean checkout builds, launches, tests and packages the real Rust/Rune app without Swift commands, cached Swift bundles or a Swift host. Normal development instructions lead to this target. This establishes development authority; distribution qualification remains R6. |
| **R2 — complete: bounded person/agent/profile integration; R2.1 profile parity accepted** (`T1b–T1d`, `U3.1`, `HAR-3`) | Combine the existing agent journey and persistent/private profile UI through the same workspace owner/writer. Resolve immutable grants to the exact dedicated agent profile and extend existing provider paths. R2.1 replaces the disposable A/B preview with the shipped person-profile feature: durable first-run identity, create, switch, rename, one session-only private space, restart projection. | One build supports ordinary browsing, profile switching and a connected agent; foreign/private refusal, private/ephemeral persistence projection, background focus/draft preservation, cancellation and disconnect retention pass. The 69 descriptors and twenty executable tools remain compatible. Profile acceptance: [receipt](spike/rune-cef/profile-slice-validation.json), [design](.plan/profile-parity.md). Per-profile stores and Swift-workspace migration remain open. |
| **R3 — in progress: Harbour browser journeys** (`U1–U4`, `HAR-1–HAR-6`) | The Harbour shell, agent panel, settings/profile surfaces and approval sheet are landed. Complete space/folder organization, panes/windows, real chat/decision delivery, rendered-pixel Snip and adaptive layouts. The shell material pass follows the 2026-11-18 glassy/saccharine direction and its 2026-11-17 correction (less fog, more candy): thin tinted translucency, gumdrop chrome and rubbery press, with page content opaque. The in-app component kit (`--components`) is the iteration surface; its accepted tokens are now in the shell (near-neutral backdrop, light chrome film, 3/6/10/14/18 radii, white hairlines; colour is accent-only). | Launch → browse → organize/split → connect/review → recover → relaunch works in the Rust app at supported sizes with keyboard and accessibility checks. Snip follows capture → review → attach → explicit Send. No simulated Send, implicit grant or page-content logging. |
| **R4 — open: retained state and native families** (`U5.1–U5.2`, `RUST-CEF-1..4` remainder, store/native IDs below) | Extend existing codecs, transitions and stores for the full retained product: settings, history, bookmarks/archive, undo/import and recovery. Complete remaining navigation/popup/file/print/PDF/media/native behaviors and the terminal/PTY replacement. Use the existing Rust CEF owner, not another host. | Required stores migrate safely, preserve supported IDs/fields, refuse unsupported/corrupt data and restore the supported topology under one writer. Native journeys prove success, refusal, cancellation and process cleanup. Terminal is functional without SwiftTerm. No placeholder store or hidden Swift call remains. |
| **R5 — in progress: Rust agent service and CLI** (`T1c–T1d`, interaction/cooperation contracts) | R5.1 interaction and the agent control surface are landed. Finish remaining tool families, approval/lease/document-identity backends, typed provider IPC, `crab-agentd`, CLI/MCP clients, stdio/loopback transports, discovery and supervision. Reuse current catalogue/policy/audit/provider logic. | Retained agent behavior executes through Rust backends with compatible wire/error/refusal semantics, exact session/profile authority and digest-only audit. Service failure/disconnect leaves browsing and user work intact. Unsupported states are explicit; no fabricated success or Swift relay. |
| **R6 — open: integrated Rust product qualification** (`U6.2–U6.4`, `REL/AX/STORE/MAC`, `WS-A/F`) | Run applicable browser, store, accessibility, lifecycle, security and performance acceptance on the packaged Rust app. Qualify signed helpers/framework, real-profile/keychain migration, clean-Mac installation/update/recovery and release operations. | Current evidence for the same Rust candidate satisfies required release cases, including repeated clean lifecycle, no lost work/owned-process leaks, boundary checks and tested data recovery. Preserve the exact AUTH-05 exception. |
| **R8 — in progress: headless Linux VM service** (`H1–H4`, [design](.plan/headless-linux.md)) | Maintain `crab-headless`: headless Chromium, the own-tab agent surface with page actions, an OCI image and VM operations. It is a separate backend from the desktop CEF/Rune product; share the wire/policy/audit contracts, not a UI-parity claim. | Headless v1 is met locally, and on the user's x86_64 Ubuntu host (`nathaniel`, 10.0.0.38): a hardened container runs from a source-built image, `--probe` reports 28 tools, `--check` exits 0, a one-shot capture writes a real PNG, and the shared `--journey` passes inside the container. Install is now `docker pull` + `install.sh` (CI publishes to GHCR); `/data` is `0700` with `0600` socket and discovery. TCP auth remains the loopback SSH bridge. |
| **R9 — in progress: shell on the browser core** (`S1a/S1b–S5`, [design](.plan/shell-on-core.md)) | S1a extracts `crab-browser-core` and moves the headless engine into it; S1b removes the MCP adapter from the core and adds the engine-agnostic trait. Then put CEF and headless Chromium behind the trait and move the Harbour shell onto it with frame attachment, approvals, downloads and remote-shell support. It starts after R8's headless bar; it does not delay the headless service. | S1 and S2 done: the core is agent-free, and `crab-browser-core::journey` passes through both the headless adapter and the new `crab-cef-core` CEF adapter. S3a: the shell's navigate/back/forward/reload/close go through the core. Remaining: the frame surface and the rest of the shell (S3), shell-owned surfaces (S4), remote transport (S5). |
| **R7 — open: finish Swift retirement** (`T1d.6–T1d.7`, `U6`) | Remove replaced Swift targets/source, Swift CEF/NSApplication host, Swift CLI/service code, SwiftTerm/CefSwift dependencies, SwiftPM build/release/check paths and obsolete CI instructions. Delete unused development bundles/caches after accepted replacements; retain evidence and user data. | Default development, test, package, launch, update and release paths use the Rust product. Dependency/linkage audits find no app-owned Swift host/runtime or active SwiftPM/CefSwift/SwiftTerm requirement. No required product capability routes to Swift. Relevant Rust and packaged acceptance remain green. |

R7 cleanup starts per replacement family once its Rust behavior and dependent call sites are accepted; it does not wait as a single giant deletion at the end. Completion still requires the integrated product and data-migration acceptance. Do not delete unported behavior, live profiles or another owner’s unfinished work to manufacture a Swift-free result.

## Next dispatch

**Accepted slice — R3.1 (V29, historical):** native tab rename/pin/reorder, live page titles, blank New Tab address focus and a keyboard-operable current-space open-tab address picker. Retained as evidence; the V29 preview bundle and its "left open" statement are historical.

**Accepted slice — R2.1 person profiles:** durable first-run identity, create/switch/rename/delete, one session-only private space, per-profile history/bookmarks/downloads and restart projection. Evidence: packaged native Library → Profile-menu journey ([receipt](spike/rune-cef/profile-slice-validation.json)). Swift workspace import remains out.

**Accepted slice — R5.1 interaction + action surface:** click, fill, press_key, select_option, scroll, scroll_into_view, element handles, top-document DOM outline and a displayed-tab screenshot seam under the explicit interaction grant. Packaged acceptance: 101 requests / 16 checks ([local receipt](.cache/crab-rust/r51-actions-validation.json)). Background agent tabs refuse screenshot as `not_displayed`; positive capture needs the person watching the agent space. Frame-scoped reads and the remaining declared verbs are not implemented.

**Accepted slice — shell control without focus:** `crabscape --agent-ui` opens a `0600` Unix socket in the app's `0700` support directory and applies JSON-line requests on the UI thread (`state`, `navigate`, `new_tab`, `select_tab`, `close_tab`, `split`, `rotate_panes`, `resize_split`, `toggle_sidebar`, `open_settings`, `quit`), with `scripts/shell-control.py` as the client. It is a person-level channel with no page access or approval ops, and it exists so the shell can be driven and verified with the window unfocused. Verified live: state, split, rotate (`arrangement: column`), resize (`fraction: 0.35`), navigate (title `Example Domain`), sidebar collapse and a clean quit, all with the app in the background.

**Accepted slice — panes render:** the shell lays the active space's panes out at their `PaneGeometry` rectangles with one native CEF view and one `on_layout` resize per pane, and only the panes' pages paint. `Split right` in the sidebar footer splits the active pane through `WorkspaceDocument::split_pane`, and the new tab opens beside it with the address bar focused. Panes carry a header with their title, focus-on-click and a close action, and a closed pane's space is reclaimed by the layout. Group rotation (`Rotate panes`) and divider dragging are in: the split strip carries the resize cursor and writes a clamped, minimum-respecting fraction. Still open: drop placement and equalize.

**Accepted slice — Rust pane layout model:** `crab_state::PaneLayout` decodes the stored split tree (`kind`/`paneID`/`id`/`arrangement`/`fraction`/`first`/`second`) with depth/node bounds and unique ids, migrates a flat space to a balanced tree from pane shares, repairs a tree whose panes closed or opened, and resolves pane/divider rectangles with the 160 pt minimum and 6 pt divider. `crab-agent` now projects its `pane_layout` metadata from the typed tree. Rendering and the edit reducers remain.

**Accepted slice — R3 adaptive context sidebar:** the shell now measures its own content width and collapses the contextual sidebar before the page drops under 600 pt (the rail and agent column stay fixed). A rail toggle collapses or restores it on purpose; a surface that lives in the sidebar (settings, library, profile switcher) always reveals it. At 1,280 pt the sidebar shows (786 pt page); under 1,094 pt it collapses on its own. Unit tests cover the budget boundary, the person's collapse and the forced reveal.

**Accepted slice — R9 S3a shell verbs on the core:** the shell's omnibox navigate, back, forward, reload and tab close now call `BrowserCore` through `with_browser_core` instead of the CEF runtime, and the shared journey proves back/forward on both engines (second page, step back, step forward, body text asserted each time). Creation stays direct because it is profile-aware; window chrome (resize, focus, find, dialogs, downloads) stays direct because the trait does not model it yet.

**Accepted slice — R9 S2 engine journey:** `crab-cef-core` implements `BrowserCore` over the windowed `CefRuntime` (tabs, navigate, page text, element handles, click, screenshot, close), and `crab-browser-core::journey` is the one script both engines run against a self-contained `data:` page whose title changes when the button is pressed. Headless `own` mode and CEF `adopt` mode both return `ok: true` with the same steps; the CEF engine adopts the shell's displayed tab because the shell owns tab creation until S3. Evidence: [design](.plan/shell-on-core.md#evidence-the-shared-journey).

**Accepted slice — agent-mode control surface:** the agent column shows a bounded, content-free activity feed; Pause disconnects and Resume republishes; End revokes the stored support/mode. Sensitive origins (banking, government identity, webmail) park the call for Allow once / Allow for session / Deny in the page area, with Return/Escape shortcuts. Deny, expiry and disconnect answer `denied` / `confirmation_required` / `session_ended`. Design and limits: [.plan/agent-mode-ux.md](.plan/agent-mode-ux.md). The approval sheet is contract-tested but not pixel-verified in this environment.

**Next dispatch:**

1. **R3 (Rune/application owner):** space/folder organization, then panes/windows and adaptive Harbour presentation. Reuse the document reducers and the landed context surfaces; preserve drafts, focus, profile boundaries and the agent approval sheet.
2. **R5 (agent owner):** frame-scoped reads, the remaining declared wait/console verbs, and the daemon/CLI/transport slice. Keep 69 descriptors and the 20 executable tools compatible; update the catalogue, policy, fixtures and [AGENT-SURFACE.md](AGENT-SURFACE.md) together for any contract change.
3. **R3 chat/Snip:** real chat delivery and rendered-pixel Snip only when the model/capture backends exist. Do not ship a composer that cannot send.
4. **R4 (state/native owner):** one retained store/native family per slice with success, refusal, cancellation and cleanup evidence.
5. **R8 (headless owner):** qualify the same image on the user's native x86_64 Ubuntu machine; arm64 Linux is already verified. Nested-frame actions, the loopback SSH bridge, sensitive allowlisting, health checks and transfers are landed. Do not publish an unauthenticated TCP endpoint.
6. **Parent integration:** serialize shared composition/Cargo/lockfile edits, verify the affected Rust and native journey, and update this plan with the receipt. R6/R7 remain open; R9 S3 (shell on the trait) is the next implementation chunk.

Use the smallest useful swarm with explicit file ownership. Model availability and staffing are rediscovered at dispatch; old named model assignments and PIDs are not current instructions.

## Validation policy

**Rust work is gated by Rust checks and actual Rust behavior.** Use workspace formatting, all-feature/all-target checks, core tests and application/consumer tests, plus the affected fixture and native journeys. The application and its tests now run in the same Cargo workspace; a separate spike Cargo invocation is unnecessary for product validation. Run only existing, relevant commands; planned benchmark/lifecycle helpers are not evidence that those checks ran. Source-export validation uses a separate Cargo target directory: reused test binaries can embed the previous checkout’s `CARGO_MANIFEST_DIR` and point fixture reads at a retired path. V29 removed only the affected workspace artifacts after reproducing that cache issue; pinned dependencies were retained.

`./scripts/check.sh` and the old Swift suites describe the legacy implementation. They are not required for a Rust-only slice. A Swift compiler, SwiftUI macro, XCTest or SwiftPM failure cannot block Rust development, Rust productization or Rune work. Use existing sanitized fixtures, contracts and recorded evidence for compatibility; a live Swift comparison is optional investigation only when it changes a concrete decision.

The current agent contract is **69 descriptors**, with **twenty executable tools** in the bounded Rust provider. Preserve catalogue, capability/refusal and data-format semantics as implementation moves. Any intentional API change updates [AGENT-SURFACE.md](AGENT-SURFACE.md), fixtures, policy and tests together. Do not turn a declared-but-unimplemented tool into a passing result.

### Acceptance carried into the migration

The [75-case ledger](spike/rune-cef/gate-ledger.json) remains **0 Pass / 44 Partial / 31 Not run / 0 Fail / 0 Blocked**. V26/V29 development acceptance changes no ledger case status. Carry the case IDs and behavioral requirements into Rust-native entrypoints and harnesses; it does not require executing or refreshing the Swift application.

| IDs | Rust acceptance to complete |
|---|---|
| VG-00/01, SET-01..05 | Identify the packaged Rust build/source inputs and verify startup, preferences and restart. Historical comparison snapshots are optional reference, not a new Swift-baseline task. |
| VG-02..06r/06, VG-15/16; AUTH-03/04/05 | Extend accepted disposable isolation/auth/private journeys to remaining retention, real-provider/keychain, crash, renderer/refcount and teardown coverage. AUTH-05 remains Not run under its exact exception; no partial clear-profile-data action. |
| VG-07/08/09/10 | Qualify navigation, redirects/popups/TLS, clipboard/drag/forms, web/media and pane/focus/geometry through the Rust owner, including the relevant repaint/layout scenario. |
| VG-11/12/13; REL-01..05 / AX-01..04 | Renderer/crash/occlusion/sleep resilience, keyboard/IME/VoiceOver/text scale, sustained use and repeated launch/browse/quit with no helper/PTY leaks. Twenty clean lifecycle runs remain a release obligation. |
| VG-14; STORE-01..06 / TAB-02 / MAC-02..05 | Complete codecs/migrations, one-writer recovery, private/agent boundaries and real-store/native behavior against retained contracts. |
| ARD-03a / REL-04; KIT-01 | Measure Rust launch/input/layout/CPU/wakeups/full-process memory against pinned scenarios; qualify any comparison by engine/build differences. Use recorded or Rust baselines when adequate. A Swift/Rune paired benchmark or tool-result comparator is supporting work, not an implementation prerequisite. |

Public cutover/release requires current Pass evidence for every required case except the [explicit AUTH-05 exception](spike/rune-cef/auth05-gate-exception.json), plus the packaged Rust acceptance in R6/R7. Partial/Not run is never Pass. This governs moving real users/data and distribution; it does not defer Rust’s primary engineering target or require a maintained Swift fallback.

### Supporting agent improvements — follow measured need

These extend the Rust product when a measured gap warrants them; they do not displace R1–R7 or create a second queue.

| IDs | Retained obligation |
|---|---|
| ARD-01a → ARD-01b | Before relying on eval scores: independently failing verdict controls, immutable batch metrics, UTF-8 bytes, elapsed/tool time and complete local call/model records. |
| ARD-02 → ARD-04 / S37 stage 1 | After trustworthy records: pinned local tasks, reset/deadline/teardown and independent scripted checks. Reuse [historical contracts](PLAN-HISTORY.md#ardia-adoption--prioritized-2026-11-11) and existing eval infrastructure. |
| S28/S30; S31–S36; ARD-05/06/07; ARD-03b | Extend only observed shortcut/read/diff/provenance/destination/owned-file gaps; inspect existing code before porting or adding. No automatic paid matrix or new generic JS surface. |
| Interaction remainder | Apply unmet [interaction requirements](INTERACTION-SURFACE-PLAN.md) to R2/R3/R5. Completed legacy cooperation/provenance work supplies behavior references, not automatic Rust acceptance. |

## Decisions and retained scope

| ID / stream | State under the Rust decision |
|---|---|
| DEC-1 / F1; WS-A / A1–A6; B2 | Qualify the Rust distribution channel, sandbox/entitlements, Developer ID/notarization, clean-Mac install, owned feed/archive, update and rollback. Reuse signing/update knowledge; existing Swift implementations or configured workflows do not establish a Rust release pass. See [SIGNING.md](SIGNING.md) and [release threat model](RELEASE-THREAT-MODEL.md). |
| DEC-2 / C1; WS-C / C2–C5 | Commercial model remains undecided; do not invent prices or entitlement limits. Core browsing and the safety boundary stay outside a paywall. |
| DEC-3; WS-D / D1–D5 | Remote collection remains a product/privacy decision. Retain local diagnostics requirements; no new telemetry service, page-content analytics or session replay. |
| DEC-4 | Retain verified download, signature verification, atomic install and relaunch behavior in the Rust update path. Feed publication and notarized update acceptance remain open. |
| DEC-5 | Shared workspace, controller per window; preserve one persistence owner in Rust. |
| WS-F / F1–F4; D-KIT-1/2; KIT-02 | Before release, settle capability versus per-origin policy and post-settle enforcement, port the agreed destination guard and validate signed-artifact boundaries. `navigate:private-network` remains a proposal, not an automatically approved contract. Retain DNS/rebinding/subresource limitations. |
| WS-B/E/G/H/I | Legacy implementations are capability references for Rust parity. Do not rebuild features already accepted in Rust or assume that legacy CI/logging/multi-window/store/agent acceptance transfers automatically. |
| MCE-01..MCE-06 | Preserve the [integration contract](.plan/mcp-events-integration.md); hosted deployment and real binding/delivery remain separate from Rust migration and are not claimed by local work. |
| Deferred/rejected | No engine fork or second engine in the desktop product, no WebMCP, generic eval/JS, remote page principal, bundled model, new sync service or simultaneous desktop Windows/Linux/App Store release. The R8 headless VM service is an explicit separate Chromium/CDP backend with no desktop-parity claim. Reopen the desktop engine only for a documented blocker and explicit decision. |

## Execution and retirement rules

- Inspect current source, receipts, file claims and data paths before dispatch. Reuse `crab-state`, `crab-cef`, `crab-agent`, `crab-protocol` and accepted Rune modules; historical Swift files supply contracts only.
- Preserve one workspace/store owner, exact native request identity and thread/lifetime boundaries, immutable agent grants, digest-only audit and explicit approval. Keep the agent service removable without losing browsing.
- Ship one reviewable Rust journey at a time. Attach source/binary identity, relevant automated checks and actual native evidence. Keep failures, limits and unsupported states explicit.
- Keep one current development preview after acceptance. Preserve all user data and useful evidence; remove obsolete generated bundles/caches rather than maintaining parallel versions.
- Update this document as milestones land. The [plan corpus](#plan-corpus) lists which documents are contracts, research or records; none of them can reintroduce a Swift owner, live fallback, gate-first queue or Swift test dependency.

**Finished means the retained CrabScape product builds, runs, persists, serves agents, packages and releases through Rust/Rune, with accepted behavior and no active app-owned Swift path.** A working preview alone does not complete that decision.
