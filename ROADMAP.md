# crab-browser — roadmap

Companion to [`ARCHITECTURE.md`](ARCHITECTURE.md) (what to build) and
[`AGENT-SURFACE.md`](AGENT-SURFACE.md) (the agent contract). This file is the *order*.

Field evidence gathered by an external agent driving a live build over CDP — including a measured
CDP-exposure incident — is in [`FIELD-NOTES.md`](FIELD-NOTES.md). This file refers to it rather
than restating it.

## Sequencing principle

One rule drives everything: **keep the CEF decision reversible.** That means the engine seam
lands before any feature, and nothing above `EngineBridge` ever imports `CefSwiftUI`. If that
holds, switching to `WKWebView` later — the condition we wrote down in `ARCHITECTURE.md` §1 —
stays a backend swap instead of a rewrite.

Second rule: **the agent surface is designed in, not added later.** Its authorization boundary
(M0's seam + M5's policy) is structural, and structural things cannot be retrofitted onto
working code.

```
M0 EngineBridge ──► M1 Domain ──► M2 Commands ──► M3 P0 browser ──► M4 Agent T1 ──► M5 Agent T2 + L0
                        │                                                   │
                        └───────────────────────────────────────────────────┴──► M6 Arc differentiators
                                                                                └──► M7 Safety L1–L3
```

---

## M0 — EngineBridge

**Goal:** our own engine seam, with the spike's window rebuilt behind it.

**Status: done.** Built, seam-enforced, bundled, and verified — two panes render through the
seam and the dependency-free CDP driver still drives the build. See "M0 built" in
`ARCHITECTURE.md` §1 for the layout and the two findings (ad-hoc release builds are blocked by
a modal keychain prompt; that prompt survives killing the app).

**Deliverables**
- Repo skeleton per `ARCHITECTURE.md` §1: `EngineBridge/`, `Clients/`, `Foundation/`, `UI/`,
  `Features/`, `AgentSurface/` — as separate SwiftPM targets so the dependency rule is
  *compiler-enforced*, not a convention.
- `EngineBridge` protocols: `EngineApplication`, `EngineTab`, `EngineNavigation`,
  `EngineProfile`, `EngineDelegate` (`didNavigate`, `didCreateTab`, `permissionRequest`, …).
  Value types only; no CEF types in any signature.
- `CefEngine` — the single backend that wraps `CefSwift`.
- A CI check (or build rule) that **fails if any target above `EngineBridge` imports
  `CefSwiftUI`/`CefKit`**. Cheap, and it's what actually keeps the promise.

**Exit criteria:** the spike's two-pane window runs with `Features/` importing only
`EngineBridge`; `EngineDelegate` receives navigation and load events.

**Depends on:** nothing. **Unblocks:** everything.

---

## M1 — Domain model + persistence

**Goal:** the model that `ARCHITECTURE.md` §3 calls "the genuinely hard part".

**Status: done.** All three exit criteria are covered by tests in `Tests/BaseKitTests/`:
round-trip, migration, and cross-tier undo. Design decisions and their rationale are recorded
in `ARCHITECTURE.md` §3 ("As built (M1)").

Worth noting what the tests *caught*, since that is the point of them: the on-disk format for
`SidebarItemContent` was accidentally Swift's synthesised enum encoding
(`{"tab": {"_0": …}}`), with a compiler implementation detail leaking into persisted data. It is
now an explicit `{"kind": …, "value": …}` shape, and `testSidebarItemContentWireFormatIsExplicit`
pins it so it cannot silently revert.

**Deliverables**
- `SidebarItem` as an **enum** from day one (`tab | easel | document | sharedObject`) — Arc's
  `TabCellState`/`EaselCellState`/`ArcDocumentCellState` split is the lesson.
- `Space`, `Window` (`normal | incognito | little`), `Profile`, `Tab`; three sidebar tiers
  (`topApp | pinned | unpinned`, per the `Arc.sdef` evidence).
- Stable opaque IDs: `ws_`, `sp_`, `tb_`, `pf_` — the addressing scheme `AGENT-SURFACE.md` §3
  needs, decided now rather than after the MCP tools exist.
- `Storable*` persistence with a schema version and a migration entry point. Arc needed
  `WindowsData+Migration` and `SiteSearchMigrations`; assume we will too.
- Undo as a core subsystem, not a per-view hack (Arc: `ArcUndoManager`).

**Exit criteria:** state round-trips to disk; a migration test exists; reordering an item
across containers is undoable.

**Depends on:** M0 (weakly). **Unblocks:** M2, M3, M4.

---

## M2 — Command registry

**Goal:** the single source of truth that becomes menu bar, shortcuts, ⌘K **and** MCP tools.

**Status: done.** Verified: the menu bar is generated from the registry (adding a command needs
no change to `CommandMenuBar`), and the ⌘K palette searches title + keywords + id with
deterministic ranking. Two bugs were found and fixed by actually looking at the running app
rather than trusting the code:

1. **A duplicate `View` menu.** Our category titles collided with SwiftUI's own View/Window
   menus, so the menu bar read `… Edit, View, View, Tab, Space, Window, …, Window, Help`. The
   categories are now `Page` and `Sidebar` — no collision, and a better description of the
   contents (reload/zoom are page operations; reveal/folders are sidebar operations).
2. **The window collapsed to 320×144.** `.frame(minWidth:)` sets a *minimum*, but macOS sizes a
   window to its content's *ideal* size — and a stack of CEF views reports almost none. Fixed
   with an explicit `.defaultSize`.

Also corrected while here: **the two-pane limit was removed.** Two panes was the engine spike's
proof of concept, and hardcoding it made split view a special case rather than the ordinary
case of n > 1. `BrowserModel` now owns an ordered `[PaneSpec]` and the view is a projection of
it; `supportsSplitView` is now the honest `specs.count > 1`. Verified by adding a pane through
the menu and confirming three CDP page targets.

**Known debt (M3):** `BrowserModel` is not unit-testable because its `init` reaches
`Engine.application`. The pane-layout logic is therefore covered only by hand-verification.
Injecting the engine (or a protocol) behind it should happen in M3, before the logic grows.

**Deliverables**
- `Command { id, title, symbol, keywords, shortcut, args }`.
- Seed from the 210 recovered commands in `re/raw/arc-menu-commands.txt` — that's a ready-made
  inventory of what a browser's command surface actually contains.
- Menu bar + keyboard shortcut wiring; a ⌘K palette with keyword search.

**Exit criteria:** adding a command makes it appear in the menu, the palette and the shortcut
editor with no per-surface code.

**Depends on:** M1. **Unblocks:** M3, M4 (tool schemas derive from here).

---

## M3 — P0: a browser that works

**Goal:** daily-drivable.

**Status: the M3 feature surface is done.** The core slice landed first; the final row — settings,
context menus and ad/tracker blocking — landed after it, with the known gaps below recorded rather
than implied away. What landed, verified in the running app:

| Piece | State |
|---|---|
| Sidebar with the three tiers (`Favourites` / `Pinned` / `Tabs`) | ✅ driven by `Space`'s ordered lists |
| Omnibox (address vs search resolution) | ✅ logic in `BaseKit.Omnibox`, 15 tests |
| **n** panes from `Window.content` | ✅ no two-pane special case |
| Archive ("close ≠ quit") + restore | ✅ with a test proving a restored item drops its stale engine handle |
| Pin / unpin | ✅ |
| Spaces (create, cycle) | ✅ |
| Session persistence | ✅ atomic save; verified by CDP-navigating a tab and reading the file back |
| Restore on relaunch | ✅ verified: quit, relaunch, both panes and the Wikipedia URL came back |
| Favicons | ✅ carried across the seam (`EngineNavigationState.faviconURL`), shown in the sidebar with the kind symbol as fallback |
| History | ✅ bounded, deduplicating store in `BaseKit` (16 tests) + searchable overlay |
| Downloads | ✅ **verified end to end**: a 1 MB fetch recorded as `completed` with our chosen destination. Policy lives above the seam (CEF's own default silently writes into `~/Downloads`); sanitised + non-clobbering destinations, both tested |
| Undo / redo | ✅ `OpenTabEdit`, `ClosePaneEdit`, `MoveSidebarItemEdit`; ⌘Z / ⇧⌘Z, availability data-driven like every other command |
| Settings | ✅ `⌘,` opens an in-window overlay (`BrowserSettings` + `SettingsStore` → `settings.json`); homepage, new-tab URL, search engine and restore-session are wired to real behaviour, not merely stored |
| Context menus | ✅ on sidebar rows, acting on the **right-clicked** item through a new `perform(_:target:)` overload |
| Ad / tracker blocking | ✅ **navigation-level** — a top-level navigation *or* an ad iframe to a blocked host is cancelled and reported; **not** subresource-level (see the note below) |
| Tab addressing (drive without active status) | ✅ verified on three axes — the app **not frontmost**, the tab **not the active pane**, and the tab **with no pane at all**; `navigate(itemID:to:)` / `reload(itemID:ignoringCache:)` / `ensureTab(for:)` name an item rather than the active pane. Addressing substrate for M4, not agent tools |

**On "ad blocking", being precise:** the block is applied at *navigation* time. The seam's
`EngineNavigationDecision` is consulted before anything is fetched, and CEF raises the underlying
callback for top-level *and* sub-frame navigations, so a tracker redirect and an ad iframe are both
cancelled. An inline `<img>` or `<script>` inside a page that is already loaded is **not** blocked:
that needs `get_resource_request_handler`, which `CefSwift` deliberately leaves unset, and we do not
patch the vendored dependency. It is a host blocklist, not uBlock Origin.

The M2 testability debt is **paid**: the engine is injected rather than reached through the
global, so layout and workspace logic is now covered by tests. The suite is **151 tests** across
`Tests/BaseKitTests/` — up from 56 at the core slice, itself up from 28 — with this slice adding
`SettingsTests` (15) and `FilterListTests` (38).

**Known gaps in this slice, recorded so they don't get mistaken for done:**

- **The window can disappear while the app keeps running — losing the window is the bug; the app
  staying fully driveable without it is the *desired* property. Do not conflate the two.** Observed
  twice: the `crab` window vanishes (`System Events` reports `0 windows` and activating the app does
  not bring it back) while the process stays alive and fully functional — CDP still answers on
  `[::1]:9222` and still lists all four page targets, and navigation over CDP still works. The
  *loss* of the window is unresolved and the most important thing on this page; that CDP still drives
  it is exactly the independence-of-active-status property recorded in `AGENT-SURFACE.md` §1, and it
  is why the fix for the loss is small (the browsers were never coupled to the window's lifetime —
  see `ARCHITECTURE.md` §1). The log around each occurrence shows CEF's own helpers being
  terminated: `network_service_instance_impl.cc:703 Network service crashed or was terminated,
  restarting service`, then `gpu_process_host.cc:998 GPU process exited unexpectedly:
  exit_code=15` (SIGTERM), roughly 20 s after launch. It did **not** reproduce on a launch left
  idle, and one session survived a full round of settings editing, an omnibox search and CDP
  navigation — so it is intermittent. Two candidate causes to eliminate before assuming a
  window-management bug: a stray `pkill -f "CrabApp"` from *any* shell also matches the helpers
  (`CrabApp Helper` carries the app path in its argv), so an outside kill can take a running
  instance's network service and renderer with it; and the known CefSwift main-thread races
  (`BrowserClient.swift:404-405`) print continuously, which is exactly the shape of a lock
  inversion. Relaunch without any `pkill` in play, and with the GPU disabled, to separate them.
- **⌘W does nothing, and fixing it is a menu-group change rather than a one-liner.** The File menu
  declares "Close Window" (`cmd.closeWindow`, inert) and it precedes SwiftUI's own "Close", so the
  dead item wins the key equivalent. Implementing it as *close the window* would be worse than
  leaving it dead: with `cmd.newWindow` also unimplemented, ⌘W would appear to quit the browser and
  leave no way back except the Dock. The right fix is the Arc behaviour — claim the group and bind
  ⌘W to `cmd.archiveTab`, which already exists and is precisely what the Archive subsystem is for —
  together with a decision for `cmd.newWindow`. ⌘M and ⌃⌘F *have* been implemented
  (`miniaturize`, `toggleFullScreen`), because those were shadowing working SwiftUI items with
  inert ones and both are trivially reversible.
- **Eight more shortcut-bound commands are unimplemented** — ⌘N, ⌘S, ⌘P, ⌘F, ⌘G, ⇧⌘G, ⌃Tab and
  ⌃⇧Tab (⌘W and ⌘Q are accounted for above). Clicking one says so honestly in the status bar;
  pressing the key silently does nothing. A command that cannot honour its shortcut should not
  advertise one, and that invariant is worth encoding as a gate once `Features` has a test target.
- **`FilterList.parse` is public API with no caller, and two rule shapes in it are inert.**
  `||host^$third-party` becomes a host-suffix rule whose host includes the option text, and
  `||example.com/ads/*` becomes a literal substring rule containing `*`. Both match nothing, which
  under-blocks rather than over-blocks. Left alone on purpose: nothing calls `parse` in v1 (only
  `bundled()` and the settings host lists are live), and changing it would invalidate the
  verifier's pinned observations for no user-visible gain. Revisit in M4+ when real filter lists
  arrive.
- **Undo covers the structural edits only** — new tab, close tab, pin/unpin. Restoring from the
  archive and space creation are still direct mutations, so they are not undoable.
- **Downloads has no cancel/pause**, and the progress path is only exercised end to end once.
- **Favicons are fetched by the UI** (`AsyncImage`) rather than cached, so a sidebar of twenty
  tabs issues twenty requests on every redraw.
- **Blocking is navigation-level only, and we say so rather than implying otherwise.** A navigation
  to a blocked host — whole-page or iframe, including a tracker redirect — is cancelled. A
  subresource inside an already-loaded document is not: `CefSwift` leaves
  `get_resource_request_handler` unset (`CefKit/BrowserClient.swift:740-742` in the vendored
  package), and patching `.build/checkouts` would be re-resolved away. So this is a host blocklist,
  not a general content blocker, and users should expect some ads to survive.
- **No filter subscriptions or updates.** `FilterList.bundled()` is 43 hand-picked ad/tracker hosts
  compiled into the binary; there is no download, no auto-update and no subscription format. Adding
  hosts from settings is the only way to extend it.
- **No per-site exceptions or per-site settings.** The blocked/allowed host lists are global: an
  allowed host is allowed everywhere, not scoped to the site that needed it, and there is no
  "allow this site" affordance on a blocked page beyond editing the list.
- **Panes and sidebar tabs are 1:1 today, so the "no pane" axis of the addressing property is not
  yet routine.** `openTab` always adds a pane and `restoreArchived` calls `addPane`, so no ordinary
  command leaves a tab without one. The state is reachable only because the model *permits* it (an
  item in a space with no pane), which is exactly how axis 3 was verified. It becomes routine when
  panes stop being 1:1 with sidebar tabs — the Arc-style split already planned for M6.

Two real bugs the new tests caught, neither visible in the UI:

1. **`localhost:3000` was parsed as scheme `localhost`.** The guard I wrote — "a scheme is short
   and alphabetic" — does not actually exclude it, despite the comment claiming it did. Fixed by
   requiring `://`, or a *known* scheme (which is what `about:blank` and `mailto:` need).
2. **A CDP navigation did not update the stored address**, so session restore would have brought
   back the page you *started* on. Now persisted on change, guarded so progress ticks do not
   rewrite the file.

Also learned the hard way: **a CEF app ignores SIGTERM**, so repeated `pkill` + relaunch stacked
stale instances that kept the CDP port. Kill with `-9` when iterating.

**An observation that turned out to be a human.** At one launch the app came up with its two
panes on `google.com` and `reddit.com`, which I had not navigated to. Rather than invent an
explanation, it was recorded as unexplained — because for a browser, "something navigated
without being asked" is exactly the class of bug that matters. **It was the user, browsing
manually.** So the resolution is a *positive* result: real human-driven navigation was recorded
correctly by both the workspace and history, and survived a relaunch. That is better evidence
for M3's exit criterion than any amount of scripted CDP driving.

The same session did reveal a definite bug in my own tooling: `cdp-drive.mjs` silently skipped
navigation when invoked without `--out` (an index comparison against `0`), which made earlier
"navigations" no-ops that still reported success.

Original scope for the remainder:

Tab strip · sidebar (pinned/unpinned) · omnibox (`URLInputter`) · content panel + toolbar ·
context menus · favicons · downloads · history · settings · archive (close ≠ quit) · session
restore · basic ad blocking.

**Exit criteria:** use it as a browser for a day without reaching for Chrome.

**Depends on:** M0–M2. **Unblocks:** M4.

---

## M4 — Agent surface, tier 1

**Goal:** an agent can see and drive the browser, with no network surface at all.

**Status: step 2 landed (read-only).** `AGENT-SURFACE.md` §10 step 2 — a stdio MCP server with
read-only, browser-model tools — is built and verified end to end. A real MCP client spawned
`crab-mcp`, completed `initialize` (serverInfo `crab-browser 0.1`, protocolVersion `2024-11-05`,
tools capability), sent `notifications/initialized` (no response — correct for a notification),
listed nine tools, and `list_tabs` returned the tab the browser actually had open, with
`provenance: pageContent`. Error paths behaved as designed: an unknown tool came back as
`isError` with **no** protocol error, an unknown method as `-32601`, and `ping` still answered
afterwards. The suite is now **315 tests** (`grep -c "func test" Tests/BaseKitTests/*.swift
Tests/AgentSurfaceTests/*.swift`, summed — 181 in `BaseKitTests`, 134 in `AgentSurfaceTests`),
and `scripts/check.sh` reaches `ALL GATES PASSED`.

**The tool set: nine read-only tools, no page content.** `list_windows`, `list_spaces`,
`list_tabs`, `get_tab`, `get_active_context`, `list_profiles`, `search_history`,
`list_downloads`, `capabilities`. Every result is the envelope `{tool, provenance, data, note}`,
where `provenance` is `appState` or `pageContent` and reports the *most* untrusted value present —
six of the nine report `pageContent`, because a stored history row is still a page-written title
and a download carries a page-chosen URL and `Content-Disposition` filename
(`AGENT-SURFACE.md` §11 rule 2; §10, "Step 2, as built").

**Still to come (steps 3–7).** Tier-2 HTTP transport + token auth and the visible listening
indicator; the first mutating tools (`open_tab`/`navigate`/`close_tab`) and event notifications;
accessibility-tree addressing + `click`/`type_text`; distilled DOM + `get_page_text`; and L0
policy, grants, audit and undo integration.

**CDP exposure — resolved (M4): off by default, opt-in, fail-closed.** The published CDP port was
closed at the only boundary it actually has — *whether it is switched on* — after a measured
incident: with CDP on, an uninvited local process read the published port from
`DevToolsActivePort`, read a logged-in Google session and wrote to a live document, with no grant
and no profile escalation ([`FIELD-NOTES.md`](FIELD-NOTES.md) §3). `RemoteDebugging.optedIn` now
resolves `.disabled | .ephemeral | .fixed(port)` and **fails closed** on anything unrecognised;
`BrowserSettings.remoteDebuggingEnabled` is off by default with an **Advanced** toggle that states
the cost; `EngineConfiguration.development` takes `remoteDebugging:` with no default; ten tests
pin the fail-closed sweep and the save round-trip (`AGENT-SURFACE.md` §7, "CDP is opt-in and off
by default"). Two candidate fixes from the notes are recorded as **not possible in-process** and
not adopted: an agent-scoped `CefRequestContext` (the port is process-wide and targets span every
context; real isolation needs a separate process with its own data directory) and a token in
`DevToolsActivePort` (CEF owns the file and the protocol has no auth; a token means our own proxy
in front of CEF).

**Re-discovery — resolved, and now documented (M4).** The ephemeral port re-mints on every launch
(observed `50294 → 51482 → 51896 → 52448 → 54779` in one hour; [`FIELD-NOTES.md`](FIELD-NOTES.md)
§2.1), so a client must re-discover rather than read once. The fix already existed and was
undocumented — `agent-surface.json` carries both endpoints plus `pid` and `startedAt` — so the
guidance now reads: read `agent-surface.json` (not `DevToolsActivePort`) and key reconnection on
`pid` or `startedAt` (`AGENT-SURFACE.md` §7, "What a CDP client should read").

**Known gaps in this slice, recorded so they don't get mistaken for done:**

- **The tools are hand-written descriptors, not generated from the M2 command registry.** The
  deliverable below said "generated from the M2 registry"; what shipped is `ToolCatalog.readOnly`,
  a fixed list of read-only descriptors with hand-written JSON schemas and typed argument
  validation. That registry generation is still owed, and it is the thing that will keep a
  mutating command and its tool schema from drifting apart.
- **No page content from any tool.** Deliberate — distilled DOM is step 6 — so this slice adds no
  new injection surface. `get_page_text` and `get_accessibility_tree` do not exist yet.
- **No authentication, and no *per-session* grants.** Tier 1 needs no auth because its boundary is
  the process and the socket's `0600` permissions; tier 2 (which does need a token) is not built, so
  the grant is **fixed** at the least it can be — `read:sidebar` on the default profile — rather than
  minted on approval. What is missing is the approval flow that would let it vary, not the enforcement.
- **L0 policy and the L4 audit log are now enforced, not merely written.** Verified on the stdio path:
  a call naming a profile other than the session's is **denied** (the rule that protects the user's
  identity) and recorded as `denied`, which is the point of an audit log. §12 calls L0 *the* boundary,
  so this is the layer that matters most landing first.
- **The audit log grows without rotation.** The in-memory ring is bounded at 2,000 entries; the file is
  deliberately append-only and unbounded, which is correct for an audit log and wrong for a file sitting
  in Application Support forever. Rotation is owed before this is used in anger.
- **No mutating tool**, and therefore no undo integration.
- **The surface is not visible.** There is no UI indication that a socket is listening — that
  belongs with tier 2's controls (`AGENT-SURFACE.md` §7).
- **AppleScript parity is not started.**
- **Playwright over CDP is now verified — by the field session.** `chromium.connectOverCDP`
  connected on the first try and drove an authenticated SPA end to end, and persistent cookies
  survived five app restarts ([`FIELD-NOTES.md`](FIELD-NOTES.md) §1); the earlier "CDP reachable
  but Playwright not tested" gap is closed on that half. The stdio-MCP half of the exit criterion
  was already verified.
- **`browserContext.newPage()` throws when the browser has zero page targets** — reproduced 6/6
  shortly after a restart ([`FIELD-NOTES.md`](FIELD-NOTES.md) §2.2); the workaround is
  `browser.newContext()` then `context.newPage()`. Not fixed: windowed CEF creates a browser only
  once a view is in a window, so a cold launch has a real zero-target window, and the notes'
  "keep one target" suggestion would mint a transient second target that the retire-on-display
  rule then closes under a client that anchored on it. The retry is the honest answer
  (`AGENT-SURFACE.md` §7, "What a CDP client should read").
- **`browser.close()` on a `connectOverCDP` connection leaves the navigated target behind**
  ([`FIELD-NOTES.md`](FIELD-NOTES.md) §2.3), so every agent run leaves a tab on the user's screen.
  A **session-scoped target**, reclaimed when the transport closes, is the designed fix — not
  built (`AGENT-SURFACE.md` §7 and §8).
- **The discovery file's address field was wrong, and is fixed.** An earlier M4 build hard-coded
  `cdpAddress: "[::1]"` while the listener was on IPv4, so a client that followed the file — the
  whole instruction — connected to nothing. It now measures which loopback family answers before
  publishing, and records `cdpPort: 0` when neither does (`LoopbackProbe`, 9 tests). The lesson is
  why it is written down rather than deleted: the *port* had been verified and the *file* had not,
  and the wrong field was the unchecked one (`ARCHITECTURE.md` §1, "As built (M4, read-only)";
  blocker 2 below).

**Deliverables**
- stdio MCP server; tools generated from the M2 registry.
- Read-only first: `list_windows`/`list_spaces`/`list_tabs`/`get_tab`/`get_page_text`.
- Event notifications from the reducer stream (`tab_created`, `navigation_finished`, …;
  `AGENT-SURFACE.md` §5).
- **CDP on loopback**, with the two spike findings handled up front: **configurable port** and
  **conflict detection** (CEF binds *a* loopback address whose family varies between runs; a Chrome
  instance on `127.0.0.1:9222` will otherwise swallow clients silently).

**Exit criteria:** Playwright connects over CDP; an agent enumerates tabs over stdio MCP.

**Depends on:** M1–M3.

---

## M5 — Agent surface, tier 2 + the authorization boundary

**Goal:** loopback HTTP, and **L0 policy** in place *before* the first mutating tool exists.

**Deliverables**
- MCP streamable HTTP on `127.0.0.1`; bearer token (Keychain, revocable per client);
  `Host` + `Origin` validation; `Content-Type` enforcement; no CORS — the four non-negotiables
  in `AGENT-SURFACE.md` §7.
- Session IDs, rate limit, max sessions, listening indicator, kill switch.
- Audit log (L4) and L0 deterministic policy on every tool call.
- Mutating tools: `open_tab`, `navigate`, `close_tab`, `move_tab`, `pin_tab`.

**Exit criteria:** a security review signs off that the four non-negotiables hold; a hostile
page cannot reach the listener (DNS-rebinding and CSRF tests both fail closed).

**Depends on:** M4. **Never do this after the mutating tools exist.**

---

## M6 — Arc differentiators

Split view · Spaces + `SpaceStyleEditor`/`WindowThemeUI` theming · Little Arc · Library
(Easels/Notes/Documents) · Import from another browser · accessibility-tree addressing +
`click`/`type_text` · distilled DOM · Boosts · Command Bar ranking · shortcuts education.

This is where the Arc deep-dive pays off — see `re/DECOMPILE-TARGETS.md`. The three
decompilations feed: command-bar ranking, the Boost execution contract, and space-theme colour
derivation.

**Depends on:** M3 (M4/M5 for the a11y + distilled-DOM tools).

---

## M7 — Safety layer L1–L3

L1 plan/execute separation (CaMeL-style), L2 local detection (Prompt Guard 2 / LLM Guard), L3
confirmation for irreversible verbs, plus the **eval harness in CI** (promptfoo/garak/PyRIT)
with the rule that every payload that ever works becomes a permanent test.

**Depends on:** M5. **Gate:** `execute_javascript` and file downloads do not ship before L1+L3.

---

## Cross-cutting (continuous, not milestones)

- **CEF update cadence.** We own engine security patches now — the cost we accepted in
  `ARCHITECTURE.md` §1. Define a rebase cadence and a way to see how far behind `CEF_VERSION` we
  are. This is a standing obligation, not a task.
- **Design system.** Semantic tokens (own values, Arc's naming), SF Symbols throughout.
- **Tests.** The `Storable*` migrations and the agent policy both need real test coverage;
  both are things that silently rot.

## Blockers to clear now

1. **Generate + install the CHS signing certificate.** Team confirmed:
   **Chester Hill Solutions Inc. (`CGS99Q64W8`)**, and the account role is **Account Holder**,
   so nothing is blocked organizationally — this is a two-minute Xcode step, not a dependency
   on anyone else. This machine still reports **0 valid codesigning identities** (the only cert
   present is expired *and* belongs to a different, personal team). Required before the App
   Sandbox works, before Keychain grants persist across rebuilds, and before distribution.
   **Steps: [`SIGNING.md`](SIGNING.md).**
2. **Decide the CDP port policy — RESOLVED (M4, decision D1).** Chosen: an **ephemeral port**,
   selected with the `remote-debugging-port=0` command-line switch, with the port read from the
   file **CEF publishes itself**, `<cache-dir>/DevToolsActivePort`. The spike showed 9222 is
   contended on a normal dev machine — and it happened for real during the M3 build, which is why
   this was no longer hypothetical. Launched on this machine, a real Chrome was listening on
   `127.0.0.1:9222` (IPv4) while crab-browser bound `[::1]:9222` (IPv6). Both binds succeeded, CEF
   logged `bind() failed: Address already in use` for the IPv4 attempt, and every client pointed at
   `127.0.0.1:9222` would have silently driven **Chrome**, not crab-browser. Because IPv4 and IPv6
   loopback are independently occupiable, "fixed port + conflict detection" cannot be made safe:
   the two listeners do not even see each other. Ephemeral plus a discovery file was the proposed
   resolution, and it is **better than the two options on the table** — CEF's own header documents
   the `=0` switch and CEF writes the file, so we invent no format and there is no probe-to-bind
   race. Verified live: the file held a five-digit port and `/json/version` on it returned a
   User-Agent containing `crab-browser/0.1`. And the early assumption that CEF's listener is
   IPv6-only was the origin of a real bug: it never held (the same build bound IPv6 in one run and
   IPv4 in another), an early M4 build hard-coded the address from it, and the published file then
   named a family nothing was listening on. The address is now **measured** before the file is
   written, and `cdpPort: 0` is written when nothing answers (`LoopbackProbe`). The reusable
   lesson: the *port* had been verified and the *file* had not, so the one wrong field was the one
   nobody checked — verifying a published port is not the same as verifying the published file.
3. **Pick the L0 policy engine — DECIDED (M4, decision D2): in-house.** Deterministic and typed,
   in Swift, over a typed request → typed decision. No evaluable OPA/Rego or Cedar implementation
   exists for Swift; either would mean a sidecar process or a Rust FFI build — a new shipping
   failure mode for a desktop browser. The policy surface is small and typed (verb × target ×
   session grant), and this project's established pattern is deterministic, typed, tested logic.
   This is a lock on the **engine choice**, not the implementation — the evaluator itself is
   `AGENT-SURFACE.md` §10 step 7. **Revisit if** policy must be authored by a third party or
   audited externally, so the decision shape is kept serializable from the start.
4. **Bundle identifier + App Sandbox decision** — both feed the entitlement set, and a lazy
   bundle-ID change invalidates keychain groups and passkeys. See [`SIGNING.md`](SIGNING.md).

## Next three actions

1. **Clear blocker 1** (Team ID) — external lead time, so start it now.
2. **Build M0**: target split + `EngineBridge` protocols + `CefEngine`, with the spike rebuilt
   behind the seam and the import guard in CI.
3. **Then M1** (`SidebarItem` enum + stable IDs + `Storable*`), which is the real foundation —
   the earlier the enum exists, the less gets rewritten.

## Explicitly not now

WKWebView (revisit only if extensions/CDP drop off — `ARCHITECTURE.md` §1) · remote MCP
transport (deferred by locked decision 3) · Electron/Tauri · a Chromium fork · Arc's telemetry
stack · Ask Arc / LLM features.
