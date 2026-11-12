# Rune UI migration and product improvement plan

**Status:** proposed implementation program; first feasibility checks started, G0 not passed.\
**Reviewed:** 2026-11-11.\
**Target:** the whole browser UI in Rust using Rune, starting on macOS; retain Chromium/CEF.\
**Companion:** [Rune framework research](rune-framework-research.md).\
**Predecessor:** [Rust headless extraction](rust-headless-extraction.md).

**User-required gate, 2026-11-11:** complete the [full basic-browser validation checklist](basic-browser-validation.md)
before further migration, redesign or new feature work. Only validation harness
work and fixes needed to pass that gate proceed. This requirement takes precedence
over the implementation sequencing below; a one-page feasibility demo is insufficient.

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

Adopt Rune through a gated migration. First prove a real windowed CEF browser inside a Rune-driven window, including editing, accessibility, menus, overlapping surfaces and shutdown. Then replace the UI in complete user journeys while keeping one browser-state owner. Move browser application state and commands into Rust after the UI adapter works. Remove the SwiftUI product surfaces only after parity and usability gates pass.

The intended result is a quieter, adaptive browser: page content keeps useful space; navigation stays predictable; one agent panel contains chat and review; status and control ownership are visible in words; decisions remain reachable at the smallest supported window. A new renderer alone does not deliver those improvements.

The user has selected Rune as the direction. The remaining decision is its integration route, not a framework popularity contest. Rune is pre-release; pin an exact revision and isolate it behind application-owned components. If integration requires framework work, budget that explicitly before broad migration.

### Relationship to the existing Rust work

The existing document is **not a CEF engine migration**. Its locked scope ports the MCP/agent service and clients to `crab-agentd`, while the Swift app retains CEF, browser control, persistence and all UI. It explicitly defers a Rust GUI/CEF rewrite. This document supplies the UI follow-on; it does not silently expand or reverse the extraction plan.

* Keep the extraction's private browser bridge, discovery formats, tool semantics, capability checks, audit formats and process failure boundary.
* Design research and a disposable Rune/CEF spike can begin before extraction finishes. Production UI integration depends on the extracted service/provider contract being stable. Do not change the public tool contract during the UI port.
* Treat browser-engine migration as a separate workstream with the same provider contract. The Rune UI can initially use the existing Swift CEF implementation. A Rust CEF backend can replace that adapter later without another UI rewrite.
* Rust UI means Rust views, interaction/presentation state and components. Native OS APIs and a small platform adapter remain valid; a complete removal of Swift additionally requires replacing SwiftTerm and the Swift CEF adapter. Mark these separate milestones honestly.
* macOS is the first shipping target. Rune's platform list does not establish that CrabScape's CEF, profile encryption, menus, PTY, installer or agent transport work on another OS.

### Non-goals for the first cutover

No new browser engine, automatic off-screen CEF conversion, public protocol redesign, generic JavaScript tool, bundled model, cloud agent service, new sync system or simultaneous Windows/Linux release. Do not combine migration with new product capabilities such as Print/PDF that the current engine seam cannot deliver.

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
Continue visual iteration on one page at a time. Approval records the destination; the
basic-browser gate and G0 remain prerequisites for implementation.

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

| Stage | Product views | Browser/application state | CEF backend | Agent service |
|---|---|---|---|---|
| Current | SwiftUI/AppKit | Swift | Swift + vendored CEF | Swift until extraction lands |
| After extraction | SwiftUI/AppKit | Swift | unchanged | Rust daemon |
| UI pilot and UI breadth | Rune; temporary legacy surfaces only where explicitly listed | Swift remains authoritative, Rust has presentation snapshots | unchanged | same Rust daemon |
| Browser-state cutover | Rune | Rust, after differential tests; Swift owner disabled | Swift adapter can remain temporarily | same daemon/provider wire |
| Rust UI complete | All product views Rune, including terminal | Rust | backend independent; may still have narrow native adapter | same daemon |
| Fully Rust application, separate milestone | Rune | Rust | Rust CEF integration + platform bindings | same daemon |

The pilot's Swift↔Rust UI adapter is **in-process and UI-only**, unlike the daemon's socket. Export owned serialized snapshots and typed intents through a small C ABI with explicit length/ownership/version rules; deliver them through queues. Do not expose `BrowserController`, CEF objects, actor references or Rust references across the boundary. The host owns native surfaces and gives Rune opaque IDs and geometry notifications. Document allocation/free, string encoding, shutdown and callback ordering; prevent Rust panics from unwinding across FFI.

This temporary adapter does not reverse the extraction's rejection of an in-process Rust **agent service**: no shared agent policy/registry moves across FFI and `crab-agentd` remains isolated. Retire the snapshot adapter when Rust takes application ownership. A remaining Swift CEF adapter uses a separate, minimal engine ABI and has its own removal milestone.

## 5. First gate: prove Rune and windowed CEF together

### Route A — ordinary Rune shell, first experiment

Try the standard Rune app so existing focus, AccessKit and native facilities are available. Prove CEF bootstrap can coexist with Rune/winit's `NSApplication`, delegate and event-loop behavior. Obtain any native handle only in its documented scope. The native adapter must establish a supported lifetime mechanism; do not store a borrowed raw pointer after the callback merely because it happens to work.

One loop owns dispatch. Integrate CEF work scheduling as required by the selected CEF API; do not nest two blocking run loops or poll at an arbitrary high-frequency timer. Demonstrate nested native menu/dialog loops, idle sleep and quit. A background Tokio runtime handles sockets/I/O and posts bounded events; no `block_on` on the UI thread.

### Route B — AppKit host with Rune `LayerHost`, fallback experiment

Keep CEF's existing application/bootstrap and an AppKit-owned window. Render Rune chrome into hosted Metal layer/view regions; retain real CEF child views in stable sibling hosts. Rust still builds and renders all migrated controls.

Embedding bypasses parts of Rune's normal shell. Budget native menu/dialog requests, pointer/keyboard/IME translation, clipboard, cursor, drag/drop, scale/theme changes, accessibility adapter and frame scheduling. Prefer adapting Rune's existing host behavior in a narrow integration layer over reimplementing controls. Capture the added maintenance surface in an ADR.

At the inspected revision, `LayerHost::frame` cancels native popup requests and refuses native file dialogs; the native accessibility adapter is internal and tied to winit windows. Completing this route may require exposing/patching host-service boundaries in Rune. Calling the embedding API alone will not restore those facilities. See the [embedding implementation](https://github.com/anomalyco/rune/blob/cfd4340f700f4534bfd56af4923cde925a512682/crates/rune/src/platform/embed.rs) and companion assessment before estimating this as a thin wrapper.

**Decision rule:** timebox A to 5 engineer-days. If it cannot meet bootstrap/lifetime requirements without broad undocumented hooks, spend up to 10 further days proving B. At the end, select one production route and delete the rejected experiment. If neither route passes, stop breadth work and write a bounded framework-integration work package; keep the working Swift UI available. Do not substitute off-screen rendering as an incidental workaround.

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

Reuse the command catalog for menus, palette, shortcuts and buttons, including enablement and displayed key equivalents. Port the catalog as data rather than maintain parallel Swift and Rust definitions. During transition, export it from the existing owner. Agent-triggered effects preserve their initiator and capability context; they never become person commands merely by crossing an adapter.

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

### U0 — baseline, contracts and framework decision

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U0.1 | Current feature/command/OS-integration parity checklist and current light/dark captures | UI + QA / M | — | Every mounted surface and catalog command mapped to a journey; current captures at 900×650, 1280×800, 1600×1000 plus little window; record unavailable capture environments honestly. |
| U0.2 | Pin Rune/toolchain/dependencies and root `wgpu-hal` patch; build hello/settings and an app-owned component gallery | UI / M | — | Reproducible clean macOS consumer build; patched sources vendored/pinned with notices; reconcile Rust 1.99.1 with daemon CI; representative fields/buttons/list/dialog render and accept scripts; no dependency on moving `dev`. |
| U0.3 | Route A CEF host experiment | Platform / M | U0.2 | First five-day decision with evidence for bootstrap, native host lifetime, loop ownership, overlay and trusted input. |
| U0.4 | Route B experiment if A fails; route ADR | Platform / L | U0.3 | Chosen host passes §5; list required host patches, especially AX/IME; stop if neither viable. |
| U0.5 | Freeze migration fixtures and capture/performance protocol | Application + QA / M | U0.1 | Swift produces sanitized representative snapshots/intents/store fixtures; accepted commands, IDs, authority and event semantics have a baseline. |

Gate G0: exact framework revision, one chosen integration route, real browser evidence, quantified remaining host work, and the user-required [basic-browser validation gate](basic-browser-validation.md) passed. A successful settings screenshot or one-page demo does not pass G0.

### U1 — integration foundation and reusable behavior

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U1.1 | UI-only snapshot/intent adapter and feature-selected composition | Application / M | G0, extraction bridge stable | Rune pilot reads current owner; commands affect that owner; version mismatch refuses cleanly; cancellation/shutdown safe. |
| U1.2 | Selected platform host, native surface registry and geometry contract | Platform / L | G0 | Stable two-pane CEF hosts, scale/clip/input tests; no retained borrowed raw handles. |
| U1.3 | Shared components, theme/density/text-scale tokens | UI / L | G0, U0.2 | HAR-1 approved materials and tactile control states implemented; gallery covers keyboard, disabled/loading/error, light/dark and reduced motion; full outlines and text statuses. |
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

Gate G2: launch → browse → organize → split → recover → relaunch works in Rune using the existing authoritative stores. Enable this pilot for disposable/internal profiles; no general-user cutover yet.

### U3 — person/agent cooperation journey

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U3.1 | Agent status, setup sheet, connection/reclaim and native status item | UI + Platform / M | G2, Rust daemon extraction complete | Connect/disconnect/pause/unavailable are distinct and visibly labeled; daemon death leaves browsing usable. |
| U3.2 | Chat/composer, excerpt consent, recipient, sources and saved conversation recovery | UI / L | U3.1 | Draft/send/reply/follow-up/revise/copy/save/restore; long Unicode/code replies selectable; changing page never silently changes sent context. |
| U3.3 | Pending request decisions, tab sharing/takeover/handback and authority labels | UI + Application / L | U3.2 | Keyboard and pointer decisions revalidate generation; revocation races fail closed; page editing focus not stolen; native person prompts handled safely. |
| U3.4 | Review inbox/work observation, activity and Details | UI / M | U3.2–U3.3 | Review evidence and keep/dismiss/restore paths match model; all unique trace/source/stop-reason information discoverable. |

Gate G3: connect → ask with excerpt → receive decision → act/take over/hand back → review → disconnect. Existing agent contract and policy tests remain green; no new tool reaches presentation or terminal controls.

**Approved new capability, separately gated:** Snip is tracked as HAR-3–HAR-5 in the
[Harbour target](harbour-design-target.md#planned-slices-and-acceptance). It is not existing
person-turn parity and does not pass G0 or G3. After the basic-browser gate, prove native pixel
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

Gate G4: all product views are Rune, including a real terminal, with measured UI gains and complete platform behavior. Temporary Swift CEF backend is allowed; hidden legacy SwiftUI fallback panels are not. Terminal replacement is a critical-path item, not post-launch polish.

### U5 — move application ownership to Rust

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U5.1 | Pure model, IDs, pane geometry, omnibox ranking, catalog and transitions | Application / L | U0.5; can start after G1 | Differential fixtures match Swift; no Rune/CEF types in portable model; one catalog in use at any stage. |
| U5.2 | Store codecs/migrations, single writer, atomic saves/recovery | Application / L | U5.1 | Existing schema/store fixtures round-trip; corrupt/newer refusal and private omission; rollback safety demonstrated. |
| U5.3 | Window/application coordinator and typed effect adapters | Application + Platform / L | U5.1–U5.2, G3 | Browser bridge provider behavior matches legacy; authority/session/navigation races tested; no recursive callback writes. |
| U5.4 | Read-only shadow comparison, ownership cutover and UI-adapter deletion | Application + QA / L | U5.3, G4 | Equivalent normalized state/effects over replayed/live fixtures; exactly one writer; Rust owns production state; transitional snapshot ABI deleted. |

Gate G5: browser UI and application logic Rust-owned. CEF implementation remains substitutable behind its seam. Keep agentd policy/service separate.

### U6 — release and cleanup

| ID | Deliverable | Owner / size | Depends on | Acceptance |
|---|---|---|---|---|
| U6.1 | Package/sign/notarize selected host and Rust libraries/binaries; update threat model and notices | Release / M | G4–G5 | Fresh signed install, daemon discovery, credentials access, updater, helper sandbox/signatures and release smoke pass. |
| U6.2 | Internal default, limited opt-in, then general default | Release + QA / M | U6.1 | All §8 gates, soak evidence and explicit rollback bundle; visible failure reports; no automatic retry of uncertain page actions. |
| U6.3 | Remove legacy UI/controller/SwiftTerm paths and obsolete checks | Application / M | U6.2 validated | Delete `UI`/`Features`/terminal UI implementations only after replacement mapping reviewed; keep backend/native pieces needed by selected architecture. Update docs/checks and label remaining Swift precisely. |
| U6.4 | Integration maintenance guide and Rune upgrade lane | Platform / S | U6.3 | Reproduce host test, locate patches, bump one pinned revision, run compatibility suite and revert without schema damage. |

Further milestones, explicitly separate: replace Swift CEF backend with Rust CEF integration; then validate Windows and Linux in their own packaged runtime lanes. They reuse the Rune UI/application model; they are not prerequisites to the macOS UI win.

## 8. Verification and release gates

### Four layers, each answers a different question

1. **Pure Rust and cross-language fixtures:** models, store migrations, command context, geometry, authority transitions, deterministic event replay and protocol/provider equivalence. Port meaningful existing tests instead of writing snapshot tests that only repeat the implementation.
2. **Rune headless:** actual component actions, focused element, accessible tree, content, selection and geometry plus visual captures. Script keyboard flows, not just direct handler invocation. Use a mock engine/fixture data; a Rune PNG is not a Chromium rendering test.
3. **Live native integration:** real CEF pages, trusted input, IME, VoiceOver, dialogs/menu loops, scale changes, overlapping layers, PTY and multiwindow lifetime. Run both host application and helper processes in a disposable support directory.
4. **Packaged application:** stable signing, credential access, app reopen, update/rollback, permissions, daemon crash/restart, fresh install and quit. Retain current browser/agent smokes and release boundaries.

During coexistence run existing `./scripts/check.sh` and the appropriate current smoke scripts. Extend checks for Cargo and new architectural boundaries; proposed future entry points are `scripts/check-rust-ui.sh` (pure + Rune headless) and `scripts/rune-native-smoke.sh` (real host/CEF). They do not exist as a result of this planning work. Preserve the current `check-engine-seam`, log-hygiene, no-ambush, eval static and release-threat gates; adapt their scopes as Swift modules are retired.

### Capture and state matrix

Freeze fixture data, fonts, scale, clock, cursor/animation state, host route and Rune revision for each comparison. Use current Swift build as baseline, then Rune at 900×650, 1280×800, 1600×1000 and little-window 360×420; 1×/2×, light/dark, reduced motion and 200% UI text scale in selected critical cases. Test boundary widths for each adaptive layout mode.

Required states: first run; ordinary browsing; empty space; many tabs/folders; long URL; omnibox composition/suggestions; split/fixed-width page; hidden sidebar; empty/draft/reply/long/restored/disconnected chat; task running; multiple pending requests; review waiting; native prompt; paused/revoked/unavailable agent; download; save failure; corrupt-store recovery; terminal; renderer failure.

Use the existing rubric weights as the starting point (clarity 20, hierarchy/density/states/accessibility 15 each, consistency/polish 10 each), with a **new frozen run** for the Rune redesign. Reusing old scores across different fixtures is invalid. Have independent reviewers score randomized before/after captures without implementation context. Target mean improvement ≥2/100 and no viewport regression, with all hard gates met. Visual scores never waive authority, focus, accessibility or data preservation.

### Initial performance and usability budgets

These are proposed acceptance budgets to measure against U0; they are not claims about current performance:

| Measure | Gate |
|---|---|
| Primary UI action feedback | p95 ≤100 ms on the reference machine; progress visible ≤400 ms if still running. |
| Active resize/scroll/chrome interaction | Aim p95 frame time ≤16.7 ms at 60 Hz; record stalls and CEF workloads separately. No sustained regression relative to Swift baseline. |
| Quiet idle | Event-driven sleep; no permanent redraw/poll loop. Same-fixture application/helper idle CPU no worse than baseline beyond measurement noise. |
| Memory | Record app + CEF/helper RSS/footprint separately. Initial gate ≤10% aggregate regression on identical tab/trace fixtures; justify any exception explicitly before release. |
| Large lists/transcripts | Fixture with 1,000 tabs/history results and long chat; keyboard selection and scrolling stay responsive. Rune virtual rows still construct views for rows, so measure CPU before assuming virtualization solves it. |
| Startup/tab switching | No >10% regression to baseline on same signed configuration and profile; record warm/cold separately. |
| Essential tasks | Keyboard-only complete browsing/cooperation/recovery journeys; live VoiceOver traversal; no consent hidden or page control granted accidentally. |
| Data/lifecycle | No lost durable work, private-data persistence, cross-window drift, leaked shells/helpers or deadlock on quit. |

### Agent contract and trust invariants

Run golden protocol fixtures and the current policy, scope, cooperation, provenance, no-ambush, session, actionability and timeout tests against both UI configurations. Keep CDP off by default, dedicated agent profile isolation, person-owned surface rules, fresh-read/authority generation rules, typed refusals and digest-only production logging. The Rune inspector/tree/script facilities must not become a bypass around `crab-agentd` or a newly advertised agent capability.

## 9. Rollout, persistence and rollback

* Add a development/opt-in selector such as `CRAB_UI_BACKEND=swift|rune`; it is a proposed flag, independent from `CRAB_AGENT_BACKEND`. Select at startup, not halfway through a window lifetime. Both UIs use the same owner until U5.
* Before general use, use disposable profiles and copied sanitized stores. Never run two app instances that write the same real support directory. Scope daemon discovery/socket paths consistently to the selected support root.
* Keep the same durable formats through UI cutover if possible. When a schema change is necessary, separate it into a reviewed migration, keep a verified pre-upgrade backup and define an explicit backward-compatible rollback/export strategy. Do not tell users to restore an old backup over newly created work.
* Rollback means close the new app gracefully, quiesce writers/engine/daemon, launch the last known-good signed bundle, and verify it reads the current files. Same-schema rollback preserves work made during the pilot. If older code cannot read a new schema, offer a validated export/restore choice before writing anything.
* Daemon loss disables agent actions and shows Unavailable; browsing remains usable. Rust UI failure may terminate the app: do not promise process isolation that does not exist. Save/recovery and restart are the recovery path. Do not silently switch engines/UI inside a crashed native view tree.
* Keep the Swift selector until G5 and release soak pass; remove it deliberately in U6.3 rather than maintaining two production UIs forever. A proposed soak is five full daily-driver days plus repeated restart/update/rollback cycles with no critical data, authority, input or lifecycle defect.

## 10. Risks and decisions

| Risk | Severity | Mitigation / decision point |
|---|---|---|
| winit conflicts with CEF application/bootstrap | Critical | U0 route spike before any broad UI work; bounded LayerHost fallback. |
| Native view overlays/clipping fail despite a working page | Critical | Test live suggestions/drawers/modal/native select early, not just a blank CEF rectangle. |
| Embedded Rune loses AX/IME/menus/file dialogs/drag behavior | High | Explicit U1.5 host completion; real assistive tech and native prompt gates. |
| Focus shortcut routing changes trusted page typing | High | Preserve historical regression scenarios and real DOM event evidence; no duplicate dispatch. |
| Dual state/store ownership during transition | Critical | Stage table, read-only shadow, single writer and atomic ownership switch. |
| “Rust engine already planned” becomes an unsupported assumption | High | Existing document is agent extraction; new engine port separately scoped. UI adapter can use Swift backend. |
| Framework API churn and external contribution limits | High | Exact pin, narrow adapter/fork, recorded patches, compatibility gate per revision. |
| New renderer consumes more battery/memory | Medium/high | Browser-specific performance budgets; no upstream benchmark extrapolation. |
| Terminal work underestimated | High | Compatibility spike and separate parser/PTY/rendering/lifecycle slices before calling UI complete. |
| Native integration disrupts signing/keychain/update trust | High | Packaged build tests throughout U1/U4/U6; stable app identity and existing release threat gate. |
| Visual cleanup hides important authority/source/recovery states | High | Visible text status, request/review fixtures, preserved Details actions, independent review. |
| Premature cross-platform promise | Medium/high | Platform-by-platform engine/OS/packaging gates; macOS release first. |

Defaults resolved by this plan: macOS first; windowed CEF retained; Rust agentd separate; current formats retained; no new public automation API; no web UI bridge; first try ordinary Rune shell, then bounded embedded route; UI state Rust immediately, browser state moved deliberately after parity. The user can revise these product defaults without requiring a framework rewrite.

Decisions requiring measured evidence: selected host route at G0; acceptable maintenance fork at G0/U1; terminal backend after U4.4 spike; schema change only if a demonstrated requirement cannot fit current formats; Rust CEF and Windows/Linux estimates only after their separate integration evidence.

## 11. Effort and sequencing

Planning estimate for **one experienced engineer**, excluding the predecessor's already estimated ~13-week agent-service extraction and excluding a complete Rust CEF port:

| Work | Calendar estimate | Primary uncertainty |
|---|---|---|
| U0 feasibility/baseline | 2–4 weeks | Rune/CEF application and native-view compatibility. |
| U1 foundation | 3–6 weeks | Embedded host parity versus ordinary-shell integration. |
| U2 browsing | 3–4 weeks | Native pane/focus/geometry tail. |
| U3 cooperation | 3–5 weeks | Authority/consent/state coverage, not drawing. |
| U4 full UI + terminal + adaptive design | 5–8 weeks | Terminal and platform integrations. |
| U5 Rust browser/application owner | 4–7 weeks | Store/effect parity and concurrency. |
| U6 package/rollout/cleanup | 2–3 weeks | Signed runtime and rollback evidence. |
| **Total follow-on program** | **22–37 engineer-weeks** | Re-estimate after G0 and G2; upstream blockers can extend this. |

These are planning ranges, not a delivery promise. U5 pure models can proceed alongside UI slices once contracts are frozen; a UI/platform pair can reduce elapsed time, but the host → browsing → cooperation → parity → ownership → release gates remain serial. Do not equate automation throughput with validated native integration throughput.

The first useful milestone is G1/G2: a real browser with Rune navigation, stable CEF panes and the existing tested owner behind it. The complete migration is G5/U6, not that first window. A full Rust CEF application and additional OS releases require separate estimates and acceptance matrices.

## 12. Definition of done

The program is complete when all current user journeys and OS integrations have a reviewed Rune replacement; the adaptive design demonstrably improves the baseline; keyboard, IME and native accessibility work across page/chrome/terminal; browser state has one Rust owner with safe store migrations; the existing Rust agent service contract and trust boundaries pass unchanged; the packaged macOS app can install/update/rollback and quit cleanly; and obsolete SwiftUI/SwiftTerm product paths and transitional UI adapters are deleted.

Record any remaining Swift CEF/native adapter explicitly. Do not label a Rust-driven UI milestone as a fully Rust browser engine. This plan delivers the UI migration while preserving a clean path to that later backend replacement.
