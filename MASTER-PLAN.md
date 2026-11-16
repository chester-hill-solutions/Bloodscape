# CrabScape — canonical Rust execution plan

**Updated:** 2026-11-15, America/Toronto. **Decision:** the complete application moves to Rust, with Rune and the Harbour redesign. **Current implementation:** V29 extends the primary Rust/Rune product with Harbour tab organization and the current-space address picker. R1/R2 and bounded R3.1 are accepted below; full product replacement remains open.

This is the **only active execution plan**. It owns priorities, dependencies, completion criteria and the next dispatch. Supporting specifications supply contracts and design detail; their older queues, Swift ownership diagrams and gate-first schedules are superseded here. Earlier execution commentary remains in Git history at `66db8f09` and in the immutable receipts; [PLAN-HISTORY.md](PLAN-HISTORY.md) preserves the earlier program history.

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

The current product implementation is commit `5aaa44e7` on `codex/rust-rune-native-services`. The [V29 Harbour receipt](spike/rune-cef/rust-harbour-validation.json) binds 86 compile inputs and their complete source archive to the packaged binaries, native tab/picker journeys, mixed-profile agent check and two audited exits. The earlier [V26 product receipt](spike/rune-cef/rust-product-validation.json) records R1/R2 and its clean-export build with identical browser/helper bytes; that clean-export result applies to V26. Unrelated modified/untracked work remains outside these commits.

| Area | Existing Rust implementation | Remaining scope |
|---|---|---|
| Application and Rune UI | [crab-app](rust/crab-app): primary `crabscape` Cargo target, [Harbour materials](rust/crab-app/src/harbour.rs), configuration/help/version, profiles, Find, native review, drafts, windowed CEF pages, live tab titles, rename/pin/reorder and the current-space open-tab address picker | Complete normal browser organization, screens, windows/panes and adaptive interaction through R3. |
| Domain and persistence | [crab-state](rust/crab-state): typed v7 topology/transitions, unknown-field preservation, atomic save/recovery/refusal, private projection and one writer | Complete retained application stores, schema migrations and full topology; qualify backed-up real-store migration. Disposable preview acceptance is not real-profile acceptance. |
| Native engine and platform | [crab-cef](rust/crab-cef): pinned loader/bindings, helper/pump, native views/input/accessibility, dialogs/close, Find, permissions, downloads, profile contexts and Basic auth | Extend remaining native families and failure coverage, real authentication/keychain, renderer/crash/sleep resilience, IME and VoiceOver. The native Rust host already exists; do not restart that foundation. |
| Agent authority and provider | [crab-agent](rust/crab-agent), [crab-protocol](rust/crab-protocol): policy/grants/sessions, digest audit, all 69 descriptors, local endpoint, eleven executable read/owned-tab journey tools; personal A/B, session-only Private and dedicated Agent profile under one document/writer | Complete retained tool backends, daemon/provider IPC, production transports, CLI/discovery/supervision and cooperation delivery. |
| Build and validation | [Product build/package](rust/README.md) uses pinned Cargo Git Rune/wgpu-hal and independently acquired CEF. V29 fmt/check, **201 distinct Rust + 13 packaging/SDK tests**, build and packaging pass. V26 additionally has the recorded clean-export check with matching browser/helper hashes. [Rust CI](.github/workflows/rust.yml) includes these paths. | Remote CI has not been observed. Release-profile, signing/distribution, clean-Mac and real-store/keychain qualification remain open. |
| Legacy footprint | SwiftPM targets, Swift UI/state/agent/native/terminal code and old release paths still exist | They are retirement work, not architectural authority. Historical Swift test totals do not validate Rust or gate its progress. |

Accepted work carries forward through its source/binary evidence. The [browsing](spike/rune-cef/rust-native-browser-validation.json), [store/dialog](spike/rune-cef/rust-native-flows-validation.json), [agent read](spike/rune-cef/rust-agent-read-validation.json), [owned-tab/Find](spike/rune-cef/rust-agent-journey-validation.json), [permission/download](spike/rune-cef/rust-native-services-validation.json), [keyboard](spike/rune-cef/rust-keyboard-validation.json), [persistent-profile](spike/rune-cef/rust-profile-validation.json) and [auth/private](spike/rune-cef/rust-auth-private-validation.json) receipts describe bounded, capture-time acceptance. V25 supersedes V23’s unqualified private-context and Basic-auth gaps; real providers, keychain and broader privacy remain open.

V29 is the only current Rust preview, at `dist/CrabScape-Harbour-V29.app`, left open in a third review session. Its two audited clean exits were separate runs. Superseded V26/V27/V28 generated bundles and their dist receipts were removed after process checks and signed-binary/receipt preservation. Profile data, historical evidence/source archives, legacy release/baseline artifacts, pinned dependencies and the active Rust cache remain preserved. V27 is diagnostic only and lacks a complete source snapshot; V28 has a complete compile-source archive. Older preview paths or “left open” statements are historical. New product packaging uses the pinned SDK directly.

## Target ownership

| Responsibility | Rust destination and rule |
|---|---|
| Composition, windows, effects and Rune presentation | Product application target in the Cargo workspace, promoted from the current consumer. UI-local edits remain presentation state; domain transitions and persistence use the shared Rust owner. |
| Workspace and application stores | Extend `crab-state` and the existing store boundary. Exactly one authoritative workspace and one writer; no parallel preview store or Swift projection owner. |
| Browser/native lifecycle | Extend `crab-cef` and Rust platform modules. Keep native handles, CEF callbacks and thread/lifetime management inside this boundary. |
| Agent execution | Extend `crab-agent`/`crab-protocol` and the existing browser provider. The service consumes snapshots and approved commands; it does not own a competing workspace or CEF pointers. |
| Shipping toolchain | Cargo builds/tests, pinned native artifacts, Rust product packaging/signing/CI and Rust CLI/service executables. No active SwiftPM, CefSwift, SwiftTerm or `libCrabRuneCEF` dependency at completion. |

## Ordered delivery milestones

These are the active work IDs. Existing T/U/HAR/WS IDs remain traceability to detailed contracts, not competing schedules. R1 and R2 are accepted as the bounded V26 development milestone; V29 accepts R3.1 below. R3 continues; native/store work can progress when its owner and shared-file boundaries are ready. Daemon completion is not a prerequisite for usable Rune UI.

| ID / priority | Deliverable | Observable exit |
|---|---|---|
| **R1 — complete: primary Rust development application** (`U5.3–U5.4`, early `U6.1`) | Promote the accepted consumer into a product application target under `rust/`; reuse its state, CEF and UI modules. Establish normal launch/configuration, pinned Rune/CEF acquisition, build/package commands and app tests in Rust CI. Keep spike code as fixture/history support rather than a second implementation. | A clean checkout builds, launches, tests and packages the real Rust/Rune app without Swift commands, cached Swift bundles or a Swift host. Normal development instructions lead to this target. This establishes development authority; distribution qualification remains R6. |
| **R2 — complete: bounded person/agent/profile integration; R2.1 profile parity accepted** (`T1b–T1d`, `U3.1`, `HAR-3`) | Combine the existing agent journey and persistent/private profile UI through the same workspace owner/writer. Resolve immutable grants to the exact dedicated agent profile and extend existing provider paths. R2.1 replaces the disposable A/B preview with the shipped person-profile feature: durable first-run identity, create, switch, rename, one session-only private space, restart projection. | One build supports ordinary browsing, profile switching and a connected agent; foreign/private refusal, private/ephemeral persistence projection, background focus/draft preservation, cancellation and disconnect retention pass. The 69 descriptors and eleven existing executable tools remain compatible. Profile acceptance: [receipt](spike/rune-cef/profile-slice-validation.json), [design](.plan/profile-parity.md). Profile deletion, per-profile stores and Swift-workspace migration remain open. |
| **R3 — in progress: Harbour browser journeys** (`U1–U4`, `HAR-1–HAR-6`) | Complete the approved Rune browsing shell: omnibox/suggestions, tabs/spaces/folders, panes/windows, command and settings/recovery surfaces, one agent panel, visible ownership/status and adaptive layouts. Connect real chat/decision/review delivery and rendered-pixel Snip as the corresponding backend contracts become available. | Launch → browse → organize/split → connect/review → recover → relaunch works in the Rust app at supported sizes with keyboard and accessibility checks. Snip follows capture → review → attach → explicit Send. No simulated Send, implicit grant or page-content logging. |
| **R4 — open: retained state and native families** (`U5.1–U5.2`, `RUST-CEF-1..4` remainder, store/native IDs below) | Extend existing codecs, transitions and stores for the full retained product: settings, history, bookmarks/archive, undo/import and recovery. Complete remaining navigation/popup/file/print/PDF/media/native behaviors and the terminal/PTY replacement. Use the existing Rust CEF owner, not another host. | Required stores migrate safely, preserve supported IDs/fields, refuse unsupported/corrupt data and restore the supported topology under one writer. Native journeys prove success, refusal, cancellation and process cleanup. Terminal is functional without SwiftTerm. No placeholder store or hidden Swift call remains. |
| **R5 — open: Rust agent service and CLI** (`T1c–T1d`, interaction/cooperation contracts) | Finish retained tool families, approval/lease/document-identity backends, typed provider IPC, `crab-agentd`, CLI/MCP clients, stdio/loopback transports, discovery and supervision. Reuse current catalogue/policy/audit/provider logic. | Retained agent behavior executes through Rust backends with compatible wire/error/refusal semantics, exact session/profile authority and digest-only audit. Service failure/disconnect leaves browsing and user work intact. Unsupported states are explicit; no fabricated success or Swift relay. |
| **R6 — open: integrated Rust product qualification** (`U6.2–U6.4`, `REL/AX/STORE/MAC`, `WS-A/F`) | Run applicable browser, store, accessibility, lifecycle, security and performance acceptance on the packaged Rust app. Qualify signed helpers/framework, real-profile/keychain migration, clean-Mac installation/update/recovery and release operations. | Current evidence for the same Rust candidate satisfies required release cases, including repeated clean lifecycle, no lost work/owned-process leaks, boundary checks and tested data recovery. Preserve the exact AUTH-05 exception. |
| **R7 — open: finish Swift retirement** (`T1d.6–T1d.7`, `U6`) | Remove replaced Swift targets/source, Swift CEF/NSApplication host, Swift CLI/service code, SwiftTerm/CefSwift dependencies, SwiftPM build/release/check paths and obsolete CI instructions. Delete unused development bundles/caches after accepted replacements; retain evidence and user data. | Default development, test, package, launch, update and release paths use the Rust product. Dependency/linkage audits find no app-owned Swift host/runtime or active SwiftPM/CefSwift/SwiftTerm requirement. No required product capability routes to Swift. Relevant Rust and packaged acceptance remain green. |

R7 cleanup starts per replacement family once its Rust behavior and dependent call sites are accepted; it does not wait as a single giant deletion at the end. Completion still requires the integrated product and data-migration acceptance. Do not delete unported behavior, live profiles or another owner’s unfinished work to manufacture a Swift-free result.

## Next dispatch

**Accepted slice — R3.1 (V29):** native tab rename/pin/reorder, live page titles, blank New Tab address focus and a keyboard-operable current-space open-tab address picker. Actual CEF input survived organization/tab switching; captured identity, person drafts, private/agent boundaries, explicit native review focus, restart of names/pins/order and two clean exits passed. The mixed-profile verifier passed 62 request summaries with 59 captured digest-only audit entries; all 69 descriptors and eleven executable tools remain compatible. Suggestions cover open tabs in the current space, with the existing address/search action; history/bookmark suggestions are not implemented.

**Accepted slice — R2.1 person profiles:** the Rust product now runs real profiles instead of the disposable `Profile A`/`Profile B` preview. First run mints one durable "Personal" profile; the always-visible `Profile · <name>` control (or ⌘⇧P) opens a switcher that lists person profiles, creates one with the shipped name/duplicate rules, renames the current one, and opens one session-only private space (⌘⇧N). Switching selects or creates a space in the target profile and never relabels the current space. The saved workspace projects private identity out; profiles, storage identities and the active space survive restart. Evidence: 225 Rust tests and the packaged native create → rename → private → switch → restart journey with clean exit ([receipt](spike/rune-cef/profile-slice-validation.json)). Deliberately not included: delete, per-profile history/bookmarks/downloads, native Profile menu items, Swift workspace import.

**Parked, not current work — R5.1 agent page interaction:** the branch `wip/rust-agent-interaction-parked` holds an uncommitted batch that does not build (`crab-cef/src/runtime_interaction.rs` calls helpers absent from `runtime.rs`). It is preserved for its owner, not part of the product or this plan; do not treat it as a starting point without repairing it first.

**Next slice — R3.2:** extend ordinary space/folder organization through the existing document and Rune context column. Start with one coherent create/rename/select/move journey and its persistence, focus and profile-boundary checks. Keep unsupported topology explicit; qualify compact layouts before claiming adaptive acceptance. Additional windows/panes, settings/recovery surfaces, history/bookmarks, real chat/Snip and the rest of R3 remain open. The V29 native window was 1280 × 860 points; compact layout, IME composition and full VoiceOver behavior remain unqualified.

1. **Rune/application owner — R3:** extend R3.2 space/folder organization and adaptive Harbour presentation after the accepted R3.1 tab/picker slice. Reuse existing reducers and native/browser owners; preserve drafts, focus and profile boundaries. Do not restart the host or replace the shared document.
2. **State/native owner — R4:** take one retained store/native family with an agreed contract and observable success/refusal/cancellation cases. Respect active file claims and extend existing modules; real-store migration and unsupported topology stay explicit.
3. **Agent owner — R5:** implement the next retained provider/tool family through the existing grant/session/audit boundary. Keep all 69 descriptors and the eleven current executable tools compatible. Service/transport work can advance independently of usable Rune UI.
4. **Parent integration:** serialize shared composition/Cargo/lockfile edits, verify the affected Rust and native journey, then update this plan and its receipt. R6/R7 remain open; no Swift comparison or maintained fallback is introduced.

Use the smallest useful swarm with explicit file ownership. Model availability and staffing are rediscovered at dispatch; old named model assignments and PIDs are not current instructions.

## Validation policy

**Rust work is gated by Rust checks and actual Rust behavior.** Use workspace formatting, all-feature/all-target checks, core tests and application/consumer tests, plus the affected fixture and native journeys. The application and its tests now run in the same Cargo workspace; a separate spike Cargo invocation is unnecessary for product validation. Run only existing, relevant commands; planned benchmark/lifecycle helpers are not evidence that those checks ran. Source-export validation uses a separate Cargo target directory: reused test binaries can embed the previous checkout’s `CARGO_MANIFEST_DIR` and point fixture reads at a retired path. V29 removed only the affected workspace artifacts after reproducing that cache issue; pinned dependencies were retained.

`./scripts/check.sh` and the old Swift suites describe the legacy implementation. They are not required for a Rust-only slice. A Swift compiler, SwiftUI macro, XCTest or SwiftPM failure cannot block Rust development, Rust productization or Rune work. Use existing sanitized fixtures, contracts and recorded evidence for compatibility; a live Swift comparison is optional investigation only when it changes a concrete decision.

The current agent contract is **69 descriptors**, with **eleven executable tools** in the bounded Rust provider. Preserve catalogue, capability/refusal and data-format semantics as implementation moves. Any intentional API change updates [AGENT-SURFACE.md](AGENT-SURFACE.md), fixtures, policy and tests together. Do not turn a declared-but-unimplemented tool into a passing result.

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
| Deferred/rejected | No engine fork/second engine/WebMCP, generic eval/JS, remote page principal, bundled model, new sync service or simultaneous Windows/Linux/App Store release. Reopen the engine only for a documented blocker and explicit engine decision. |

## Execution and retirement rules

- Inspect current source, receipts, file claims and data paths before dispatch. Reuse `crab-state`, `crab-cef`, `crab-agent`, `crab-protocol` and accepted Rune modules; historical Swift files supply contracts only.
- Preserve one workspace/store owner, exact native request identity and thread/lifetime boundaries, immutable agent grants, digest-only audit and explicit approval. Keep the agent service removable without losing browsing.
- Ship one reviewable Rust journey at a time. Attach source/binary identity, relevant automated checks and actual native evidence. Keep failures, limits and unsupported states explicit.
- Keep one current development preview after acceptance. Preserve all user data and useful evidence; remove obsolete generated bundles/caches rather than maintaining parallel versions.
- Update this document as milestones land. [Rune migration](.plan/rune-ui-migration.md), [agent extraction reference](.plan/rust-headless-extraction.md), [Harbour design](.plan/harbour-design-target.md), [ARCHITECTURE.md](ARCHITECTURE.md), [PIPELINE.md](PIPELINE.md), [ROADMAP.md](ROADMAP.md) and [HANDOVER.md](HANDOVER.md) cannot reintroduce a Swift owner, live fallback, gate-first queue or Swift test dependency.

**Finished means the retained CrabScape product builds, runs, persists, serves agents, packages and releases through Rust/Rune, with accepted behavior and no active app-owned Swift path.** A working preview alone does not complete that decision.
