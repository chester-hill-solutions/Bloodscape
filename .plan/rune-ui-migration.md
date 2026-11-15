# Rune UI migration and product improvement plan

> **Authority update, 2026-11-15:** [MASTER-PLAN.md](../MASTER-PLAN.md) is the sole active execution plan and its R1–R7 milestones control this specification. Rust/Rune is the primary product engineering target now, including native CEF, state/stores, agent service and CLI. Old Swift-owner/adapter/fallback architectures, Swift regression prerequisites and gate-first task dependencies below are superseded. V25 already runs on the Rust CEF host; remaining work productizes and completes that implementation. Browser/AX/store/security cases qualify the Rust product for cutover/release; they do not require rebuilding Swift.

**Status:** active migration specification; implementation is underway, while cutover/release acceptance remains open.\
**Reviewed:** 2026-11-15; current sequencing follows [MASTER-PLAN.md](../MASTER-PLAN.md).\
**Target:** the complete application in Rust using Rune, starting on macOS: UI, application/state, agent service, CEF integration and platform lifecycle. Retain Chromium/CEF; remove the app-owned Swift build/runtime dependency.\
**Companion:** [Rune framework research](rune-framework-research.md).\
**Predecessor:** [Rust headless extraction](rust-headless-extraction.md).

**Updated user direction, 2026-11-14:** fully replace Swift with Rust, including application/state ownership, agent service and CEF/platform integration. The in-process Swift-owner UI adapter described in the older architecture below is superseded as an implementation priority; new callback scaffolding was stopped. Build Rust-owned state and direct Rust CEF integration now, using existing fixtures, recorded behavior and historical Swift source for contract reference only. Complete the browser checklist for cutover/release, but do not make it a prerequisite for development. The final app must build and run without Swift targets or `libCrabRuneCEF`; CEF backend replacement is required scope. [MASTER-PLAN.md](../MASTER-PLAN.md) owns current sequencing.

**2026-11-11 feasibility update:** the isolated [live spike](../spike/rune-cef/README.md)
now builds pinned Rune and renders a real windowed CEF page under Rune's ordinary
window host. Observed passes: Rune pointer/keyboard activation, trusted page clicks
and full text entry, native select menu, page scrolling, return of focus to Rune,
and graceful CEF/app/helper shutdown. `CEFApplication` survives winit startup.
The original missing Chromium accessibility subtree is now fixed in the
single-page prototype with a native composition bridge. Matched-build off/on
tests verify both trees, native actions/values/focus, parent chains, hit testing
and clean detach. G0 remains **not passed**: full basic-browser validation,
actual VoiceOver, modal/overlay composition, multi-pane lifecycle, IME,
resize/display scaling and performance remain unproven.

## 1. Recommendation and boundaries

Build the Rust application in vertical slices: Rune UI, Rust-owned state and agent service, and direct Rust CEF/platform integration. Validate each slice against retained behavior contracts and the Rust-native checklist journeys. Retire accepted replacement families incrementally; move real stores and distribution only after the packaged Rust product passes their acceptance. The checklist governs cutover and release; it does not gate implementation.

The intended result is a quieter, adaptive browser: page content keeps useful space; navigation stays predictable; one agent panel contains chat and review; status and control ownership are visible in words; decisions remain reachable at the smallest supported window. A new renderer alone does not deliver those improvements.

The user selected Rune; the current Harbour consumer already runs on the Rust CEF host/helpers with Rust-owned state. Keep Rune pinned and extend those accepted modules. The remaining work is promoting the consumer into the product workspace and completing UI, native/store and agent journeys; do not repeat feasibility or reopen the language/framework/engine decision.

### Relationship to the existing Rust work

**Historical predecessor context (2026-11-11):** the earlier headless extraction plan scoped `crab-agentd` while the Swift app retained CEF, browser control, persistence and UI. The 2026-11-14 user direction supersedes that sequencing: Rust UI, state/application ownership, agent service, CEF and platform lifecycle are one required Rust destination. Existing fixtures, recorded behavior and historical Swift source supply contract references; no running Swift fallback is required.

* Preserve discovery formats, tool semantics, capability checks, audit formats and the agent-service failure boundary. Reuse timeout/cancellation/error contracts at Rust-owned boundaries; the old Swift browser-bridge implementation proposal is withdrawn.
* Rust UI, Rust-owned state, the Rust agent service and native Rust CEF work proceed in parallel as independently verifiable slices. Keep the public tool/store behavior compatible through fixtures and acceptance; daemon completion and the full browser checklist do not block unrelated implementation.
* Keep CEF/Chromium as the browser engine, but replace `libCrabRuneCEF`, the Swift CEF application host, helper/bootstrap and app-owned Swift lifecycle with Rust integration. This is required scope, not an optional backend follow-up.
* Rune owns views and local presentation state; Rust owns application/state and agent-service implementations. Native OS APIs remain valid behind Rust-owned platform modules. No Swift build/test or maintained-fallback dependency belongs to Rust development. Final retirement removes all active app-owned Swift paths.
* macOS is the first shipping target. Rune's platform list does not establish that CrabScape's CEF, profile encryption, menus, PTY, installer or agent transport work on another OS.

### Non-goals for the first cutover

No new browser engine, automatic off-screen CEF conversion, public protocol redesign, generic JavaScript tool, bundled model, cloud agent service, new sync system or simultaneous Windows/Linux release. Harbour and the approved Snip journey are part of this Rust program. Print/PDF belong to retained native behavior; historical missing-seam claims must be rechecked rather than treated as current blockers.

## 2. Evidence: current product and framework

### Current code and UI

The working tree contains substantial unfinished work. This plan reads that state and adds documents only; it must not be used as permission to reset or replace it. Historical screenshots are evidence of earlier layouts, not a verified rendering of today's source.

| Evidence | What it implies for migration |
|---|---|
| [`Package.swift`](../Package.swift), [`ARCHITECTURE.md`](../ARCHITECTURE.md) | Keep the engine seam, composition root, and removable agent surface. CEF imports stay in the backend. |
| [`BrowserController.swift`](../Sources/Features/BrowserController.swift), 7,451 lines at review | State, effects, OS windows, shortcuts and presentation are intertwined. Do not translate this into one giant Rust `State` or mutex. |
| [`BrowserRootView.swift`](../Sources/Features/BrowserRootView.swift) | A 192 pt sidebar and 380 pt agent panel are fixed; ordinary windows have a 900 pt minimum. Before dividers, an open panel leaves about 328 pt for content at that minimum. Many independent overlay booleans complicate focus and Escape. |
| [`simplify-chrome.md`](simplify-chrome.md) and current root/sidebar/omnibox source | The simplification is already implemented in source: unified tabs, overflow menus, one agent panel and no bottom status strip. Preserve that work; do not reintroduce the old controls. The note says fresh capture evidence is pending. |
| [`PaneWorkspaceView.swift`](../Sources/Features/PaneWorkspaceView.swift), [`EngineWebView.swift`](../Sources/UI/EngineWebView.swift) | Stable native browser hosts are deliberate. Layout changes must not recreate/reparent CEF views. Create a browser only after its parent joins a window. |
| [`CrabMain.swift`](../Sources/CrabApp/CrabMain.swift) | CEF installs a special `NSApplication` before `NSApp` is touched. Application bootstrap is a hard integration requirement. |
| [`OmniboxBar.swift`](../Sources/Features/OmniboxBar.swift), [`ShortcutDispatcher.swift`](../Sources/UI/ShortcutDispatcher.swift) | Select-all, Escape, editing focus and shortcut interception encode real bug fixes. Screenshot parity cannot establish behavioral parity. |
| [`TabAuthority.swift`](../Sources/Features/TabAuthority.swift), cooperation and person-turn models | Preserve distinct sharing, controlling, taking over, handing back, keeping, consent and session lifetime transitions. |
| [`WorkspaceStore.swift`](../Sources/BaseKit/WorkspaceStore.swift), [`WindowRegistry.swift`](../Sources/Features/WindowRegistry.swift) | Current workspace schema is v7. Windows share one workspace and common stores; one persistence owner must remain. |
| [`TerminalPanelView.swift`](../Sources/TerminalKit/TerminalPanelView.swift), [`TERMINAL-PANEL.md`](../TERMINAL-PANEL.md) | SwiftTerm owns a real login shell. Port lifecycle, key routing and process cleanup, not just terminal appearance. |
| [`workspace-simple-ledger.md`](../hillclimb/workspace-simple-ledger.md), other hillclimb records | Prior work found duplicate instructions, cramped small windows and weak accessibility. Moving unique diagnostics into undiscoverable hover-only UI was rejected. Retain visible Details entry points. |

Inspected historical captures include `hillclimb/runs/workspace9-i2/task-needs-person@900x650.png` and `chat-reply@1280x800.png`. They demonstrate the earlier width/duplication problem, but contain UI since removed by the simplification. Phase U0 must recapture the current build before judging improvements.

### Rune findings that shape this plan

Research revision: [`cfd4340f700f4534bfd56af4923cde925a512682`](https://github.com/anomalyco/rune/tree/cfd4340f700f4534bfd56af4923cde925a512682), `dev`, inspected 2026-11-11. See the companion research for source-level detail and limitations.

| Finding | Planning consequence |
|---|---|
| Native GPU-rendered Rust views; owned layout, text and motion; pre-release dependency pinned by git revision. [README](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/README.md) | This is a Rust UI port, rather than an HTML wrapper. Plan for framework maintenance and controlled upgrades. |
| Current macOS default uses Rune's own Metal backend through wgpu's custom backend; ordinary window hosting remains winit. The workspace pins Rust 1.99.1 and requires consumers to repeat its patched `wgpu-hal` setup. [Crate manifest](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/Cargo.toml), [workspace manifest](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/Cargo.toml), [toolchain](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/rust-toolchain.toml) | U0 must prove a reproducible consumer build with the pinned patch sources. A git dependency alone is insufficient; reconcile the toolchain with extraction's workspace and CI. |
| `view(&State, &mut Cx<State>) -> El`, keyed nodes, queued state handlers; app handles wake the UI loop. [Core docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md) | Render from snapshots; keep CEF/I/O work off view construction. Stable application IDs become stable element keys. |
| Components, text editing/IME, selectable text, focus/modals, horizontal scrolling, virtual rows, native popup menus, file-dialog support and multiwindow APIs exist. [Components](https://github.com/anomalyco/rune/tree/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune-kit), [core docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md) | Reuse Rune primitives and verify behavior in the chosen host. Existence does not prove browser-specific composition. Virtualization still visits rows during view construction. |
| Default AccessKit support provides native accessibility in the ordinary shell. [Accessibility docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md#accessibility) | Retain it and test actual VoiceOver traversal across Rune chrome and CEF. An embedded host needs its own adapter integration. |
| Headless snapshots, scripted inputs, element trees and accessibility actions are available. [Core docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md) | Use for fast deterministic UI tests; retain live native/browser tests for OS behavior. These tools are development facilities, not additions to the public agent API. |
| Ordinary apps own a winit event loop. `WindowHandle::with_raw_handle` is a scoped native-handle hook. | Native pointers are not a ready-made CEF host. Bootstrap, lifetime and loop compatibility must be demonstrated. |
| Apple-only `LayerHost` can draw Rune into an externally owned `CAMetalLayer`. Current embed path does not supply all ordinary-shell menus/dialogs/drag/accessibility behavior. | This is the fallback for an AppKit-owned CEF app, with explicit host work rather than assumed parity. |
| `NativeSurface` is a video/shared-pixel surface, not a native child-view container. [NativeSurface docs](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/README.md#nativesurface-video) | Do not use its name as evidence that `NSView`/CEF embedding is solved. No demonstrated turnkey Rune + windowed CEF integration was established by this review. |
| MIT license; upstream currently directs external contributions through issues rather than PRs. [README/license](https://github.com/anomalyco/rune/tree/cfd4340f700f4534bfd56af4923cde925a512682) | Carry notices, audit transitive/assets licenses, and budget a narrow maintained fork if a blocker cannot be resolved upstream. Opening issues is separate work, not performed by this plan. |

Some older README footer statements contradict newer source/sections (notably AccessKit and horizontal scrolling). Treat the pinned implementation and tests as authority. Avoid promising performance from upstream's small settings example; measure the actual browser.

## 3. Product design to build

**User-selected target, 2026-11-11:** [Harbour](harbour-design-target.md), with the exact
[approved dark mockup](design/harbour/approved-dark.html) stored in this repository. Its
dual-sidebar composition, neutral-and-blue palette, compact tactile controls, restrained
corner radii, Crab placement below window controls and claw-based Snip journey are the visual
goal. Earlier screen galleries and single-sidebar diagrams do not override that selection.
Continue visual iteration on one page at a time. Approval records the destination; G0 and
the basic-browser checklist remain acceptance evidence for cutover/release, not prerequisites
for implementation.

### 3.1 Information hierarchy

Keep three places with distinct jobs:

1. **Navigation:** a slim browser-wide rail and a separate contextual space/tab sidebar, plus the omnibox. Reserve native window controls at the top left and put the small Crab mark below them. The page leads the window.
2. **Page workspace:** stable panes, clear active pane, minimal headers, visible authority when relevant.
3. **Agent:** one panel with **Chat** and **Review**, one composer, one setup/control sheet. Activity and diagnostics have discoverable Details, not another permanent dashboard.

No persistent status footer. No duplicate chat/composer in the sidebar. Preserve menu-bar attention and rare workspace-recovery banners. Agent background activity must not open a panel, switch the person's page or overwrite their draft/address.

**User preference, 2026-11-11:** browser-controlled alerts and unsolicited overlays
surface as quiet, persistent attention requests, with polite accessibility
announcements and optional non-activating notifications where supported. Arrival
never steals focus or switches tabs/windows; the person deliberately opens the
request. Native OS prompts and page-authored DOM overlays have explicit limits.
See the [focus-preserving prompt policy](basic-browser-validation.md#focus-preserving-prompt-policy--user-preference-2026-11-11)
for callback, page-blocking, native-dialog and validation requirements. This is
part of the basic-browser gate; no new presentation behavior is claimed implemented.

Wide-window arrangement:

```text
+------+----------------+--------------------------------+--------------------+
| native window controls| Back / address / claw Snip     | Agent: Connected   |
|      |                +--------------------------------+                    |
| Crab | Space / tabs   |                                | conversation       |
| Rail | or selected    |          Chromium page         | source / Details   |
|      | section        |                                |                    |
|      |                |                                | snip + composer    |
+------+----------------+--------------------------------+--------------------+
```

The diagram is a structural proposal, not a pixel specification. A relevant authority label can use “You control” / “Agent controls”; an ordinary personal tab needs no extra badge. Agent connectivity is visibly “Not connected”, “Connected”, “Paused”, “Needs you” or “Unavailable”; do not encode it only as a colored dot.

### 3.2 Adaptive layout, with explicit space budgets

Use **available content width in logical points**, excluding the OS frame. The following are proposed defaults to validate in U0/U4, not Rune constraints:

| Available width | Layout when agent panel is requested |
|---|---|
| ≥1,240 pt | Outer rail about 44, contextual sidebar about 154 (resizable 140–220), agent panel default 320 (296–440), page minimum 640. Follow the approved dual-sidebar proportions; clamp to the page budget before applying saved widths. |
| 1,000–1,239 pt | Retain the outer rail; collapse/restore the contextual sidebar as needed to retain page ≥600 and agent panel ≥320. Validate whether the denser reference proportions can keep both sidebars usable before freezing a breakpoint. Do not hide the person's active editor. |
| 900–999 pt | Agent panel is a trailing 320–360 pt drawer over content; do not shrink the page. Opening it is a person action; it traps focus and blocks pointer/keyboard delivery to the covered page until dismissed. |
| Little windows, minimum 360×420 | Single page. Navigation and agent work use full-content sheets; long forms scroll and keep essential actions reachable. |

A drawer's blocked-background semantics are deliberate. Do not leave invisible page controls clickable underneath it. At larger sizes the docked agent panel remains modeless. Preserve drafts, selection and scroll position when switching modes. Announce a mode transition if it changes keyboard context.

Default sidebar width remains compact. Remember dimensions per window mode, clamp stale saved values, and never auto-hide the person's active editor. If they explicitly reveal the full sidebar with a docked panel, move the panel to drawer mode when the page budget would be violated.

Multiple panes preserve the existing layout tree and user-chosen viewport widths. Do not silently reflow or close panes. Minimum pane dimensions may require scrolling the workspace; an explicit Focus Pane command offers a readable single-pane view. The host clips fixed-width page content correctly while vertical scrolling remains in CEF.

### 3.3 Surface specifications and improvements

| Surface | Target behavior and improvement | Required states / guardrails |
|---|---|---|
| Omnibox | Back/forward/reload, address/search, bookmark, overflow; preserve current ranking and six-result default. Keep typed draft separate from committed page URL. | Select-all on person focus; arrows/Enter choose suggestions; Escape first cancels composition, then suggestions/editing. Agent navigation never overwrites the person's edit. Show actual origin and connection status without implying HTTPS is a site endorsement. |
| Dual sidebar | Slim global navigation rail plus a separate contextual space/tab or section list. Small Crab mark below the native window controls; deliberate collapse/restore. Preserve space/New Tab/favorites/folder/tab commands and one home for agent controls. | Keyboard tree navigation, explicit selected and active states, drag reorder with keyboard alternatives, pin/mute/close/private states, truncation with full accessible name. No hover-only indispensable actions or duplicated chat. |
| Pane header | Title, active treatment, menu, close, contextual Take over / Hand back. Relevant control state visible in words. | Keep drag and double-click focus behaviors; avoid browser host recreation. Losing authority disables queued page actions before more input is sent. |
| Agent entry/header | One short status label plus request/review count; named session/recipient when it matters. | Distinguish service unavailable from no client, paused from disconnected, and working from waiting. Counts do not expose hidden agent tab titles. |
| Chat | Conversation leads; one sticky composer; sources and actions have stable placement; Follow up primary, other turn actions in menu. | Empty/draft/sending/working/reply/long/error/disconnected/restored/stale-revision states. New messages don't steal scroll while reading history; explicit jump to newest. Selectable/copyable Unicode and code; links treated as untrusted content. |
| Page context | One removable excerpt chip, expandable preview and explicit recipient/consent. | Consent to send excerpt+address is distinct from sharing or granting page control. Switching page/recipient cannot quietly retarget an existing draft or approval. |
| Snip (new follow-on) | Page-toolbar **claw** button; select region → preview → attach/remove → explicit Send. Compact thumbnail in the page's composer. See HAR-3–HAR-5 in the [approved target](harbour-design-target.md). | Real page pixels, correct viewport/scale/source identity, keyboard capture/cancel, temporary/private handling and bounded image delivery. Capture or attachment does not send context or grant live page control. The mockup is not the implementation. |
| Pending requests | A compact priority area above chat; actions name the actual decision. Long requests can expand and scroll. | Display session, relevant page/origin, requested action/scope. Approve/deny/expired/cancelled/disconnected are distinct. Revalidate request identity/generation at activation. Never make Return approve by default. |
| Review | Work list + detail with clear source and next action. Use responsive detail sheet on small windows. | Pending/observed/accepted/kept/dismissed/error states according to existing model; don't equate an agent's claim with verified page completion. Keep undone work recoverable. |
| Activity and diagnostics | Labeled Details disclosure and a bounded history view. | Preserve source evidence, trace steps, stop reason and uncertainty. Do not turn optional details into hover-only text or let a long trace consume chat. |
| Settings | Categorized navigation/search within one settings surface; preserve autosave for valid values and drafts for URL fields. | Existing settings and restart-required states, invalid input, save failures, privacy/private-profile distinctions. General, Search, Privacy, Downloads, Agents, Advanced and About all mapped. |
| History/bookmarks/archive/downloads/import | Shared searchable list/detail primitives with keyboard selection; download progress and file actions. | Empty/loading/error/offline/partial/success; scope/privacy rules; restore/undo; filename collisions, import partial failures, cancelled downloads and unavailable files. |
| Find, palette, quick switch | Reusable anchored overlay/sheet framework with one focus/escape coordinator. Keep separate user jobs and existing commands. | First match/no match/unsupported results stated honestly; command enablement from current context; focus restored to the opener if still valid. |
| Setup/first run | Browsing immediately available; optional Connect an agent flow with a tested connection result and configuration copy. | No client installed, connecting, ready, failed, revoked, multiple clients. Plain explanation of personal/agent profile separation; no protocol internals in normal copy. |
| Errors/permissions/native surfaces | Recoverable error page; rare persistent save/recovery banner; person-owned site permission, auth and file decisions. | Show truthful origin/permission, retry/cancel/reveal routes, renderer failure and update failure. Sensitive prompts remain native/platform-owned where required. No new authority from an attractive button. |
| Terminal | Rune terminal view with matching PTY, selection, IME, key handling and close semantics. | Login shell, expected PATH/home directory, resize, Unicode/ANSI, copy/paste, foreground jobs; teardown on close/quit/crash. Agent cannot open or drive it through the public API. |
| OS integration | Native menu bar, status item, Dock/reopen, window controls, fullscreen, open URL/AppleScript, clipboard/file dialogs, updater and diagnostics. | Key-window routing; last-window behavior; standard editing menus; stable signing and credential access. Preserve existing supported AppleScript surface. |

### 3.4 Visual and interaction system

Build `crab-ui-kit` as a small application layer over Rune and `rune-kit`: buttons/icon buttons, fields/search, menus, list/tree rows, tab switcher, dialog/sheet/drawer, banners, tooltips, progress and source blocks. Inspect existing shared UI-kit behavior as a reference; its React components cannot run inside Rune. Do not import a web runtime to reuse them. Record that stack adaptation in the implementation ADR.

Use the [approved Harbour materials and dimensions](harbour-design-target.md#visual-language): neutral surfaces, visible blue selection/action accents, tight spacing, roughly 4–5 px control radii and subtle tactile button edges/pressed states. Glass-like separation is restrained; do not reintroduce large pills, heavy bevels, glossy stripes or raised keycap pedestals. Express these through semantic color/spacing/radius/depth tokens and UI/body/mono type roles. Start at 13 pt UI and 14 pt conversation body; validate actual text at 1×/2× and scaling rather than copying the mockup's compact text blindly. Avoid repeated nested cards and repeated instructions. Use a complete uniform outline or straight divider; never a colored single-sided rail around a rounded card.

Status always has visible text. Minimum contrast is 4.5:1 for ordinary text and 3:1 for UI boundaries/large text. Focus must remain visible. Reserve 44 pt targets for primary actions and an accessible density mode; ordinary desktop controls should have at least 28–32 pt usable bounds without overlap. Any compact 24 pt exception needs demonstrated pointer/keyboard usability. Do not enlarge every control indiscriminately and recreate the previous clipping problem.

Respect reduced motion and OS theme/contrast preferences. Animate UI chrome only when it communicates a transition; never spring CEF viewport bounds during typing or a drag. Acknowledgment target: ≤100 ms; meaningful progress ≤400 ms for a continuing operation. Keep browser page zoom independent from UI text scaling; verify the chrome at 200% text scale with scrolling where necessary.

## 4. Target architecture and staged ownership

### 4.1 End-state ownership

```mermaid
flowchart LR
    Clients[Local agent clients] --> Daemon[crab-agentd: MCP, policy, audit]
    Daemon <-->|Existing private browser bridge| Browser[Browser application: Rust state and commands]
    UI[Rune views and presentation state] -->|Person intents| Browser
    Browser -->|Read-only UI snapshots| UI
    Browser --> Engine[Engine interface]
    Engine --> CEF[CEF backend]
    Browser --> Stores[Single persistence owner]
    Browser --> Platform[Native windows, menus, dialogs, PTY, credentials]
```

This is a logical ownership diagram. Rune, browser state and CEF may share the macOS UI thread within one application process; it does not imply separate UI/engine processes or shared memory across `crab-agentd`.

* `crab-agentd` retains agent policy, protocol, audit and transport/session responsibilities from the extraction plan.
* The browser application owns workspace/history/bookmarks/downloads/settings/conversations, effective tab authority and actual engine operations. Checks at the browser effect boundary still reject stale/revoked work. A daemon grant is necessary but not a replacement for current tab ownership.
* Rune owns local draft/focus/selection/scroll/open-overlay state. It does not own a second durable workspace or policy engine.
* The engine implementation owns browser handles, contexts, CEF callbacks and page scripts. No Rune types or `NSView` types enter portable domain contracts.
* Platform code owns OS APIs. Keeping an AppKit call behind Rust/Objective-C FFI is compatible with Rust-driven UI; leaving a SwiftUI product panel indefinitely is not the final milestone.

### 4.2 Proposed workspace boundaries

Use the Cargo workspace established by extraction; reuse its protocol/types crates where they already own the relevant contract. Names below describe responsibilities and are provisional, not instructions to create duplicate crates:

| Boundary | Responsibility | Forbidden dependency |
|---|---|---|
| Browser model/application | IDs, workspace transitions, command catalog, per-window context, effect requests, UI projections | Rune, CEF and platform window types |
| Engine interface + backend | Typed tab/page operations and observations; CEF implementation isolated | Product views and MCP transport |
| UI kit | App-owned components/tokens built from Rune primitives | Persistence, agent daemon, CEF |
| Browser UI | View composition, presentation state, intent dispatch, accessibility labels | Direct store writes or backend calls |
| Platform host | App/window loop, host surfaces, OS menus/dialogs, native input/AX adapters, PTY | Agent policy decisions |
| Composition root | Selects host/backend, supervises daemon, wires queues | Business behavior hidden in bootstrap |

Do not split every feature into its own crate. Enforce dependency rules with checks corresponding to the existing engine-seam gate.

### 4.3 Migration stages: one owner at a time

| Stage | Product views | Browser/application state | CEF/platform | Agent service |
|---|---|---|---|---|
| Historical Swift reference | Recorded SwiftUI/AppKit behavior | Historical schema and transition contracts | Historical Swift host evidence | Historical service/tool semantics |
| Active Rust product | Accepted Rune consumer, promoted under R1; Harbour journeys advance | Rust owns accepted v7 transitions/persistence; complete remaining stores under one writer | Rust host/helpers, browser lifecycle, profiles/auth/native slices already run; complete remaining acceptance | Rust owned-tab/read provider exists; combine profiles and complete service/CLI under R2/R5 |
| Cutover candidate | Rune product surfaces | Rust application owns state and stores after differential/one-writer acceptance | Rust CEF and platform lifecycle; no app-owned Swift host | Rust agent service |
| Final application | Rune, including terminal and remaining native surfaces | Rust | Rust CEF/platform integration; CEF/Chromium retained | Rust |

Historical sources and fixtures supply contract reference. A maintained or running Swift app is not required. Protect data migration with a verified, schema-compatible recovery artifact; never run two writers against the same store.

**Historical adapter proposal, superseded 2026-11-14:** an earlier pilot proposed an in-process, UI-only Swift↔Rust snapshot/intent C ABI. Do not implement or resume that Swift-owner callback bridge. Its old ownership/length/version guidance is retained only as historical context; the current UI consumes Rust-owned state directly. The target Rust agent service is a separate process (`crab-agentd`); today’s accepted provider runs in-process, and daemon completion remains open. Neither arrangement introduces a Swift FFI projection.

## 5. First gate: prove Rune and windowed CEF together

**Historical feasibility work, 2026-11-11:** Route A proved a real CEF page in an ordinary Rune/winit window using the transitional Swift host. Route B was a fallback experiment, not the selected direction. The first Harbour page and live Find also run through that Swift native host. These results establish useful behavior and geometry evidence, but do not satisfy the Swift-free Rust CEF milestone or G0 cutover acceptance. Keep the technical acceptance below for the Rust host implementation.

### Selected shell — ordinary Rune/winit window

Use the standard Rune app so existing focus, AccessKit and native facilities are available. The Swift-host feasibility test established the shell route; the Rust CEF implementation must preserve compatibility with Rune/winit's `NSApplication`, delegate and event-loop behavior. Obtain any native handle only in its documented scope. The native host must establish a supported lifetime mechanism; do not store a borrowed raw pointer after the callback merely because it happens to work.

One loop owns dispatch. Integrate CEF work scheduling as required by the selected CEF API; do not nest two blocking run loops or poll at an arbitrary high-frequency timer. Demonstrate nested native menu/dialog loops, idle sleep and quit. A background Tokio runtime handles sockets/I/O and posts bounded events; no `block_on` on the UI thread.

### Historical fallback route — AppKit host with Rune `LayerHost`

Keep CEF's existing application/bootstrap and an AppKit-owned window. Render Rune chrome into hosted Metal layer/view regions; retain real CEF child views in stable sibling hosts. Rust still builds and renders all migrated controls.

Embedding bypasses parts of Rune's normal shell. Budget native menu/dialog requests, pointer/keyboard/IME translation, clipboard, cursor, drag/drop, scale/theme changes, accessibility adapter and frame scheduling. Prefer adapting Rune's existing host behavior in a narrow integration layer over reimplementing controls. Capture the added maintenance surface in an ADR.

At the inspected revision, `LayerHost::frame` cancels native popup requests and refuses native file dialogs; the native accessibility adapter is internal and tied to winit windows. Completing this route may require exposing/patching host-service boundaries in Rune. Calling the embedding API alone will not restore those facilities. See the [embedding implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/platform/embed.rs) and companion assessment before estimating this as a thin wrapper.

**Historical decision rule:** the earlier five-day Route A / ten-day Route B exploration is complete as an integration-path selection; ordinary Rune/winit is the selected shell. Do not restart the Swift-host route decision. Remaining blockers belong to direct Rust CEF/platform integration and the still-open browser acceptance matrix. No maintained Swift fallback is required; do not substitute off-screen rendering as an incidental workaround.

### Mandatory integration tests for either route

* Real CEF page paints, navigates, scrolls and edits after parent attachment. Two panes can resize, reorder, focus and rotate without browser recreation, cookie loss, lost focus or stale native handles.
* Layout uses logical points; convert once at native boundaries. Validate flipped AppKit Y, device pixels, page CSS pixels, zoom, fixed viewport horizontal offset and moving a window between 1×/2× displays. Pointer hit tests, screenshot crops, element boxes and agent click coordinates must agree.
* Rune suggestions, palette, find bar, drawer, toast and modal appear above CEF where intended. An opaque child view cannot be covered by drawing into a layer behind it. Prove a native overlay/sibling-layer solution, clipping and event exclusion. Hiding a browser during a modal is acceptable only if transitions, restoration and accessibility remain coherent; it is not a substitute for live suggestions over a page.
* Treat native CEF text fields, select popups, file/auth/site prompts and context menus as distinct surfaces. Correct parent window, z-order, focus, cancel and close behavior; no click-through under modal UI.
* Exactly one recipient receives each key. Test app shortcuts while CEF, Rune field and terminal are focused; copy/paste/undo, dead keys, non-US layouts, CJK IME, emoji, multi-line selection and trusted page input. CEF synthetic test success is insufficient if DOM `isTrusted` changes.
* VoiceOver traverses chrome → page → chrome without duplicate/broken roots or hidden views in the tree. Modal focus stays trapped and returns correctly. Also exercise external accessibility activation after the window already exists.
* Fullscreen/minimize/hide/reopen, last-window close, multiple windows, daemon death, renderer death and repeated quit work. CEF receives its proper close completion before host teardown; no shell/renderer/helper leaks.
* Measure idle CPU/frame wakes, resize frame time and long-task input latency with CEF active. Reject a host integration that burns a permanent polling core or blocks input during page reads.

Keep a small reproducible integration app and fixtures in `spike/rune-cef/` during the experiment, then retain only the selected route as a regression harness. All paths and commands in this paragraph are **planned additions**, not existing verified tooling.

## 6. State, input and effects contracts

### UI intents and asynchronous effects

An intent contains command/intent ID, target window/space/tab/pane IDs, source, request ID and expected state/authority generation where applicable. The application validates it against current state, updates the model, emits effects and projects a new UI snapshot. Async engine replies include target identity and navigation generation; stale replies cannot update a new page or wrong window.

Reuse the command catalog for menus, palette, shortcuts and buttons, including enablement and displayed key equivalents. Port the catalog as data rather than maintain parallel Swift and Rust definitions. Use Swift behavior as a migration reference; do not add a runtime Swift projection bridge. Agent-triggered effects preserve their initiator and capability context and remain distinct from person commands throughout the typed Rust application contract.

Use one UI/main-thread mutation queue for browser window state and CEF calls. Background I/O sends results through bounded channels and a Rune waker. Coalesce cosmetic progress/title updates; never drop a permission request, authority revocation, close completion or action result. On overflow request a fresh state snapshot rather than silently applying an incomplete delta history.

Do not hold a mutex across an await/CEF callback. Native callbacks enqueue observations instead of recursively mutating state during a view commit. Preserve cancellation and timeout behavior; a timed-out page action has an uncertain outcome and must not be automatically retried.

### Focus and overlay ownership

Replace independent overlay booleans with a presentation coordinator: active sheet/modal stack, modeless panels, anchored popovers and per-pane find state. It stores opener IDs and validates them before focus restoration. Only one pointer/keyboard owner is active at each point; native CEF surfaces participate in the same coordinator.

Order: active OS/IME composition → person-owned native modal → top application modal/popover → editing control → application command → page/terminal fallback, with exact routing adapted to the selected host and tested against Rune's default-menu behavior. No global Return shortcut approves a request. Escape cancels an active drag/composition first, then dismisses the top eligible surface; never close an unrelated panel behind the active editor.

### Durable and transient data

* Keep existing stable IDs and current file formats initially. Cross-language fixtures cover actual workspace versions 1–7 and all current settings/history/bookmark/download/conversation/page-session stores; identify every format before porting it.
* Do not persist live engine handles, focus tokens, grants or private-mode tabs/context. Consent and authority lifetimes follow the existing contracts rather than being inferred from restored UI.
* Exactly one writer owns each store. A read-only Rust shadow can compare normalized state while Swift writes, but it cannot save. At cutover close/quiesce the prior writer before enabling the new one.
* Atomic writes, recovery-file behavior, corrupt/newer-version refusal and private-data omission remain required. Do not opportunistically switch storage to a new database during this migration.
* UI caches and new preference files must be listed in the release threat model. Headless test trees can contain page titles, excerpts and field values: use disposable fixtures and keep production snapshots/logging disabled by default.

## 7. Implementation backlog

Sizes: **S** ≈1–2 engineer-days, **M** ≈3–5, **L** ≈6–10; discovery/blocked upstream work can exceed these. Roles describe responsibilities, not staffing commitments. Every slice must be runnable and reviewable; split an L task further before starting it. Task IDs are stable.

### U0 — baseline, contracts and framework decision (historical tasks; acceptance remains)

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U0.1 | Current feature/command/OS-integration parity checklist and current light/dark captures | UI + QA / M | — | Every mounted surface and catalog command mapped to a journey; current captures at 900×650, 1280×800, 1600×1000 plus little window; record unavailable capture environments honestly. |
| U0.2 | Pin Rune/toolchain/dependencies and root `wgpu-hal` patch; build hello/settings and an app-owned component gallery | UI / M | — | Reproducible clean macOS consumer build; patched sources vendored/pinned with notices; reconcile Rust 1.99.1 with daemon CI; representative fields/buttons/list/dialog render and accept scripts; no dependency on moving `dev`. |
| U0.3 | Ordinary Rune/winit CEF host feasibility (historical Swift-host proof) | Platform / M | U0.2 | Existing evidence covers a real page, trusted input and shutdown in the transitional host; it does not pass the Rust CEF or Swift-free cutover requirement. |
| U0.4 | Route B fallback / route ADR (not selected) | Platform / L | U0.3 | Historical fallback only. Ordinary Rune/winit is selected; no new LayerHost migration is planned absent a concrete blocker. |
| U0.5 | Freeze migration fixtures and capture/performance protocol | Application + QA / M | U0.1 | Existing sanitized snapshots/intents/store fixtures and recorded behavior anchor Rust compatibility; extend fixtures for new requirements without requiring a live Swift build. |

Gate G0 records the pinned framework/CEF revisions, selected ordinary Rune/winit shell, real-browser evidence and remaining Rust host work. The full [basic-browser checklist](basic-browser-validation.md) remains cutover/release acceptance; current Swift-host evidence does not count as Swift-free Rust host evidence. Under the 2026-11-14 priority decision, incomplete G0 does not prevent scoped Rust/Rune development; satisfy each slice's technical prerequisites and keep unproven behavior visible.

### U1 — integration foundation and reusable behavior

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U1.1 | Rust-owned UI state/intent composition | Application / M | Typed Rust state/reducer fixtures and native engine contract | Rune reads the Rust owner; commands mutate that owner through typed transitions, without duplicate stores or a new Swift callback bridge; cancellation/shutdown safe. |
| U1.2 | Selected platform host, native surface registry and geometry contract | Platform / L | Selected host and per-journey geometry contract | Stable two-pane CEF hosts, scale/clip/input tests; no retained borrowed raw handles. |
| U1.3 | Shared components, theme/density/text-scale tokens | UI / L | U0.2; approved one-page target | HAR-1 approved materials and tactile control states implemented; gallery covers keyboard, disabled/loading/error, light/dark and reduced motion; full outlines and text statuses. |
| U1.4 | Focus/overlay coordinator and command/shortcut adapter | UI + Platform / L | U1.1–U1.3 | One active overlay stack; IME-safe Escape/Return; menu/palette/button enablement agree across native page and Rune fields. |
| U1.5 | Native accessibility and dialog/menu integration | Platform / L | U1.2–U1.4 | Live VoiceOver across page/chrome, native prompt parenting and standard editing menus; embedded route's missing facilities explicitly completed. |
| U1.6 | Rust headless UI harness plus live native capture harness | QA / M | U1.3–U1.5 | Deterministic seeded scripts/tree/snapshot output; host tests separately exercise CEF and OS APIs. |

Gate G1: a real editable page with usable, accessible Rune navigation and overlays, through the same commands as legacy UI. No save-format changes.

### U2 — first complete browsing journey

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U2.1 | Omnibox, suggestions, new tab and navigation toolbar | UI / M | G1 | Open page → edit/search → select suggestion → back/forward/reload; focus/escape/current-address semantics match existing tests. |
| U2.2 | Dual navigation rail and contextual spaces/favorites/folders/tabs with keyboard and drag actions | UI / L | U2.1 | HAR-2 composition and native-window-control clearance; create/switch/move/pin/mute/close/restore; private and agent entries remain correctly scoped; stable IDs. |
| U2.3 | Pane layout, header actions, resizing and fixed viewports | UI + Platform / L | U2.2 | Split/reorder/rotate/focus/close at every size without recreating CEF browser; clicks and screenshot geometry agree. |
| U2.4 | Find, palette, quick switch and recoverable load-error page | UI / M | U2.1, U1.4 | Search page and switch tabs using keyboard only; no-match/unsupported/error states truthful; stale overlays restore valid focus. |

Gate G2: launch → browse → organize → split → recover → relaunch works in Rune with Rust-owned application state and the selected Rust browser host. Validate stores with disposable/internal profiles; production-store ownership moves only after U5 differential, atomic-write and one-writer acceptance. No general-user cutover yet.

### U3 — person/agent cooperation journey

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U3.1 | Agent status, setup sheet, connection/reclaim and native status item | UI + Platform / M | G2 and the Rust service connection slice | Connect/disconnect/pause/unavailable are distinct and visibly labeled; daemon death leaves browsing usable. |
| U3.2 | Chat/composer, excerpt consent, recipient, sources and saved conversation recovery | UI / L | U3.1 and Rust conversation/authority contracts | Draft/send/reply/follow-up/revise/copy/save/restore; long Unicode/code replies selectable; changing page never silently changes sent context. |
| U3.3 | Pending request decisions, tab sharing/takeover/handback and authority labels | UI + Application / L | U3.2 | Keyboard and pointer decisions revalidate generation; revocation races fail closed; page editing focus not stolen; native person prompts handled safely. |
| U3.4 | Review inbox/work observation, activity and Details | UI / M | U3.2–U3.3 | Review evidence and keep/dismiss/restore paths match model; all unique trace/source/stop-reason information discoverable. |

Gate G3: connect → ask with excerpt → receive decision → act/take over/hand back → review → disconnect. Existing agent contract and policy tests remain green; no new tool reaches presentation or terminal controls.

**Approved new capability, separately gated:** Snip is tracked as HAR-3–HAR-5 in the
[Harbour target](harbour-design-target.md#planned-slices-and-acceptance). It is not existing
person-turn parity and does not pass G0 or G3. As part of the active migration program, prove native pixel
capture and the bounded image-attachment contract, then build the claw selection/review UI
and explicit delivery on the U3.2–U3.3 foundation. Keep implementation status separate from
the accepted mockup.

### U4 — full UI coverage and adaptive improvement

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U4.1 | Width-budget layout, drawer/sheet transitions and persistent dimensions | UI / M | G2–G3 | §3.2 budgets verified at boundary widths ±1 pt; page not unintentionally crushed; drafts/focus preserved. |
| U4.2 | Settings, first run, profile/space management and shortcut reference | UI / L | U1.3, G3 | Every current setting/command represented; autosave/draft/restart and private-profile behavior preserved. |
| U4.3 | History/bookmarks/archive/downloads/import | UI / L | G2, U4.2 | Cross-window consistency; search/undo/restore/import partial failures/file reveal/cancel; list load targets met. |
| U4.4 | Terminal backend selection and Rune terminal renderer | Platform + UI / L+ | U1.2, U1.4 | Select a maintained VT engine + PTY abstraction after a focused compatibility spike; prove existing terminal semantics and trusted key routing. Split parser/PTY, rendering and lifecycle into independently tested slices. |
| U4.5 | Update/diagnostics/recovery, native permissions/dialogs, URL/AppleScript, fullscreen/Dock/window lifecycle parity | Platform + UI / L | G3, U4.2 | Matrix of current native behaviors passes in packaged build; no missing “small” surface hidden behind the migration flag. |
| U4.6 | Usability validation and visual refinement using frozen state fixtures | UI + QA / M | U4.1–U4.5 | New layout improves scored clarity/density; no state, authority, keyboard or viewport regression; dark/light and text scaling checked. |

Gate G4: all product views are Rune, including a real terminal, with measured UI gains and complete platform behavior through the Rust CEF/platform host. A build using the Swift CEF backend is transitional evidence only and cannot pass G4. Hidden legacy SwiftUI fallback panels are not allowed. Terminal replacement remains a critical-path item, not post-launch polish.

### U5 — Rust application/state ownership (active in slices)

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U5.1 | Pure model, IDs, pane geometry, omnibox ranking, catalog and transitions | Application / L | U0.5; active now | Differential fixtures match Swift; no Rune/CEF types in portable model; one catalog in use at any stage. |
| U5.2 | Store codecs/migrations, single writer, atomic saves/recovery | Application / L | U5.1 | Existing schema/store fixtures round-trip; corrupt/newer refusal and private omission; rollback safety demonstrated. |
| U5.3 | Window/application coordinator and typed effect adapters | Application + Platform / L | U5.1–U5.2; implement in slices alongside UI, daemon and CEF work | Browser contract behavior matches legacy; authority/session/navigation races tested; no recursive callback writes. |
| U5.4 | Differential comparison and single-writer ownership cutover | Application + QA / L | U5.3 plus store/rollback acceptance | Equivalent normalized state/effects over replayed/live fixtures; exactly one writer; Rust owns production state and stores. No transitional Swift snapshot ABI is part of the current plan. |

Gate G5: browser UI, application/state, agent service and CEF/platform implementation are Rust-owned. CEF remains behind a typed engine seam; `crab-agentd` retains policy/service boundaries as a separate process.

### U6 — release and cleanup

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U6.1 | Package/sign/notarize selected host and Rust libraries/binaries; update threat model and notices | Release / M | G4–G5 | Fresh signed install, daemon discovery, credentials access, updater, helper sandbox/signatures and release smoke pass. |
| U6.2 | Internal default, limited opt-in, then general default | Release + QA / M | U6.1 | All §8 gates, soak evidence and explicit rollback bundle; visible failure reports; no automatic retry of uncertain page actions. |
| U6.3 | Remove Swift product, controller, SwiftTerm and CEF-host paths and obsolete checks | Application / M | U6.2 validated | Delete replaced Swift UI/state/agent/terminal/CEF host and Swift build/runtime paths after mapping and acceptance review. Retain CEF/Chromium assets and Rust-owned native platform integration. Update docs/checks; no Swift runtime dependency remains in the shipped app. |
| U6.4 | Integration maintenance guide and Rune upgrade lane | Platform / S | U6.3 | Reproduce host test, locate patches, bump one pinned revision, run compatibility suite and revert without schema damage. |

Required final milestone under the 2026-11-14 user clarification: replace the Swift CEF backend and platform lifecycle with Rust integration, remove the Swift build/runtime dependency, and delete obsolete Swift paths after acceptance. Windows/Linux packaged runtime lanes remain separate; removing Swift on macOS is part of this program.

## 8. Verification and release gates

### Four layers, each answers a different question

1. **Pure Rust and cross-language fixtures:** models, store migrations, command context, geometry, authority transitions, deterministic event replay and protocol/provider equivalence. Port meaningful existing tests instead of writing snapshot tests that only repeat the implementation.
2. **Rune headless:** actual component actions, focused element, accessible tree, content, selection and geometry plus visual captures. Script keyboard flows, not just direct handler invocation. Use a mock engine/fixture data; a Rune PNG is not a Chromium rendering test.
3. **Live native integration:** real CEF pages, trusted input, IME, VoiceOver, dialogs/menu loops, scale changes, overlapping layers, PTY and multiwindow lifetime. Run both host application and helper processes in a disposable support directory.
4. **Packaged application:** stable signing, credential access, app reopen, update/rollback, permissions, daemon crash/restart, fresh install and quit. Retain current browser/agent smokes and release boundaries.

Run Cargo/core/application checks and the affected Rust-native smoke journeys. The legacy `./scripts/check.sh` is not a Rust prerequisite. Extend Rust architectural checks; proposed future entry points are `scripts/check-rust-ui.sh` (pure + Rune headless) and `scripts/rune-native-smoke.sh` (real host/CEF). They do not exist as a result of this planning work. Preserve the current `check-engine-seam`, log-hygiene, no-ambush, eval static and release-threat gates; adapt their scopes as Swift modules are retired.

### Capture and state matrix

Freeze fixture data, fonts, scale, clock, cursor/animation state, host route and Rune revision for each comparison. Use the pinned current Rust build and approved design captures as the baseline; a live Swift comparison is optional only for a concrete question. Exercise Rune at 900×650, 1280×800, 1600×1000 and little-window 360×420; 1×/2×, light/dark, reduced motion and 200% UI text scale in selected critical cases. Test boundary widths for each adaptive layout mode.

Required states: first run; ordinary browsing; empty space; many tabs/folders; long URL; omnibox composition/suggestions; split/fixed-width page; hidden sidebar; empty/draft/reply/long/restored/disconnected chat; task running; multiple pending requests; review waiting; native prompt; paused/revoked/unavailable agent; download; save failure; corrupt-store recovery; terminal; renderer failure.

Use the existing rubric weights as the starting point (clarity 20, hierarchy/density/states/accessibility 15 each, consistency/polish 10 each), with a **new frozen run** for the Rune redesign. Reusing old scores across different fixtures is invalid. Have independent reviewers score randomized before/after captures without implementation context. Target mean improvement ≥2/100 and no viewport regression, with all hard gates met. Visual scores never waive authority, focus, accessibility or data preservation.

### Initial performance and usability budgets

These are proposed acceptance budgets to measure against U0; they are not claims about current performance:

| Measure | Gate |
|---|---|
| Primary UI action feedback | p95 ≤100 ms on the reference machine; progress visible ≤400 ms if still running. |
| Active resize/scroll/chrome interaction | Aim p95 frame time ≤16.7 ms at 60 Hz; record stalls and CEF workloads separately. Compare against pinned Rust measurements and explicit budgets; a refreshed Swift build is not required. |
| Quiet idle | Event-driven sleep; no permanent redraw/poll loop. Same-fixture application/helper idle CPU no worse than baseline beyond measurement noise. |
| Memory | Record app + CEF/helper RSS/footprint separately. Initial gate ≤10% aggregate regression on identical tab/trace fixtures; justify any exception explicitly before release. |
| Large lists/transcripts | Fixture with 1,000 tabs/history results and long chat; keyboard selection and scrolling stay responsive. Rune virtual rows still construct views for rows, so measure CPU before assuming virtualization solves it. |
| Startup/tab switching | No >10% regression to baseline on same signed configuration and profile; record warm/cold separately. |
| Essential tasks | Keyboard-only complete browsing/cooperation/recovery journeys; live VoiceOver traversal; no consent hidden or page control granted accidentally. |
| Data/lifecycle | No lost durable work, private-data persistence, cross-window drift, leaked shells/helpers or deadlock on quit. |

### Agent contract and trust invariants

Run golden protocol fixtures and the current policy, scope, cooperation, provenance, no-ambush, session, actionability and timeout tests against the Rust product/provider and relevant presentation states; legacy UI execution is not required. Keep CDP off by default, dedicated agent profile isolation, person-owned surface rules, fresh-read/authority generation rules, typed refusals and digest-only production logging. The Rune inspector/tree/script facilities must not become a bypass around `crab-agentd` or a newly advertised agent capability.

## 9. Rollout, persistence and rollback

* Rust is the primary development target. Do not introduce a Swift/Rune runtime selector or Swift backend dependency. Use disposable/copied stores until real-store migration is qualified, and scope provider/discovery paths to the Rust support root. One store has exactly one writer.
* Before general use, use disposable profiles and copied sanitized stores. Never run two app instances that write the same real support directory. Scope daemon discovery/socket paths consistently to the selected support root.
* Keep the same durable formats through UI cutover if possible. When a schema change is necessary, separate it into a reviewed migration, keep a verified pre-upgrade backup and define an explicit backward-compatible rollback/export strategy. Do not tell users to restore an old backup over newly created work.
* Rollback means close the new app gracefully, quiesce writers/engine/daemon, launch the last known-good signed bundle, and verify it reads the current files. Same-schema rollback preserves work made during the pilot. If older code cannot read a new schema, offer a validated export/restore choice before writing anything.
* Daemon loss disables agent actions and shows Unavailable; browsing remains usable. Rust UI failure may terminate the app: do not promise process isolation that does not exist. Save/recovery and restart are the recovery path. Do not silently switch engines/UI inside a crashed native view tree.
* Retire obsolete Swift paths per accepted replacement family under R7; retain a tested, offline recovery artifact where data migration needs it. Release soak and repeated restart/update/rollback cycles qualify the Rust product, not a maintained Swift fallback. The historical five-day proposal is not evidence of completed soak.

## 10. Risks and decisions

| Risk | Severity | Mitigation / decision point |
|---|---|---|
| winit conflicts with CEF application/bootstrap | Critical | Preserve the selected ordinary Rune/winit shell contract in Rust; bounded LayerHost fallback is historical and not the active route. |
| Native view overlays/clipping fail despite a working page | Critical | Test live suggestions/drawers/modal/native select early, not just a blank CEF rectangle. |
| Embedded Rune loses AX/IME/menus/file dialogs/drag behavior | High | Explicit U1.5 host completion; real assistive tech and native prompt gates. |
| Focus shortcut routing changes trusted page typing | High | Preserve historical regression scenarios and real DOM event evidence; no duplicate dispatch. |
| Dual state/store ownership during transition | Critical | Stage table, read-only shadow, single writer and atomic ownership switch. |
| Bounded Rust acceptance is mistaken for full product completion | High | V25 already includes real Rust browser/helper lifecycle and native journeys. Preserve that evidence while completing remaining store/native/AX/IME/release scope; a preview or historical Swift receipt does not satisfy full product acceptance. |
| Framework API churn and external contribution limits | High | Exact pin, narrow adapter/fork, recorded patches, compatibility gate per revision. |
| New renderer consumes more battery/memory | Medium/high | Browser-specific performance budgets; no upstream benchmark extrapolation. |
| Terminal work underestimated | High | Compatibility spike and separate parser/PTY/rendering/lifecycle slices before calling UI complete. |
| Native integration disrupts signing/keychain/update trust | High | Packaged build tests throughout U1/U4/U6; stable app identity and existing release threat gate. |
| Visual cleanup hides important authority/source/recovery states | High | Visible text status, request/review fixtures, preserved Details actions, independent review. |
| Premature cross-platform promise | Medium/high | Platform-by-platform engine/OS/packaging gates; macOS release first. |

Defaults resolved by this plan: macOS first; windowed CEF retained; Rust agentd remains a separate process; current formats retained; no new public automation API or web UI bridge; ordinary Rune/winit shell selected; UI and typed Rust-owned state are active now; production store writes transfer only after differential, atomicity and one-writer acceptance. The user can revise these product decisions without requiring a framework rewrite.

Decisions requiring measured evidence: remaining Rust host work at G0; acceptable maintenance fork at G0/U1; terminal backend after U4.4 spike; schema change only if a demonstrated requirement cannot fit current formats; Windows/Linux estimates after their separate integration evidence. Rust CEF replacement is required scope; it is not a decision to make optional.

## 11. Effort and sequencing

Historical planning estimate for **one experienced engineer**, excluding the predecessor's already estimated ~13-week agent-service extraction and excluding a complete Rust CEF port. It does not estimate the now-required Swift-free application and must not be used as its delivery estimate:

| Work | Calendar estimate | Primary uncertainty |
|---|---|---|
| U0 feasibility/baseline | 2–4 weeks | Rune/CEF application and native-view compatibility. |
| U1 foundation | 3–6 weeks | Embedded host parity versus ordinary-shell integration. |
| U2 browsing | 3–4 weeks | Native pane/focus/geometry tail. |
| U3 cooperation | 3–5 weeks | Authority/consent/state coverage, not drawing. |
| U4 full UI + terminal + adaptive design | 5–8 weeks | Terminal and platform integrations. |
| U5 Rust browser/application owner | 4–7 weeks | Store/effect parity and concurrency. |
| U6 package/rollout/cleanup | 2–3 weeks | Signed runtime and rollback evidence. |
| **Historical UI follow-on estimate** | **22–37 engineer-weeks** | Excludes the complete Rust CEF/native host now required. Re-estimate the full program before making delivery commitments. |

These historical ranges are not a delivery promise. Rust state, agent service and CEF integration now proceed alongside UI work in verified slices; acceptance gates remain for production ownership and release. Do not equate automation throughput with validated native integration throughput.

Rust helper startup, browser initialization/pump, real page input and clean shutdown are already accepted in bounded builds. The next integrated milestone is R1/R2: product application promotion and combined agent/profile journeys, with Harbour work in parallel. Complete the remaining product/store/service/native/release scope under MASTER-PLAN.md; additional OS releases need separate acceptance.

## 12. Definition of done

The program is complete when all current user journeys and OS integrations have a reviewed Rune replacement; the adaptive design demonstrably improves the baseline; keyboard, IME and native accessibility work across page/chrome/terminal; browser state and stores have one Rust owner with safe migrations; the Rust agent service preserves trust boundaries; the packaged macOS app uses Rust CEF/platform integration and can install/update/rollback and quit cleanly; and obsolete Swift product/build/runtime paths are deleted.

V25 already runs real browsing and accepted native/auth/profile journeys through Rust CEF host/helpers and Rust state. That bounded acceptance is not complete product replacement. Finish the remaining product/store/service/native/release milestones and delete obsolete Swift ownership under MASTER-PLAN.md; do not restart host feasibility or retain Swift as a dependency.
