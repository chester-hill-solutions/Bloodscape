# crab-browser — roadmap

**Authority update, 2026-11-14:** [MASTER-PLAN.md](MASTER-PLAN.md) is the sole active execution plan. This file is milestone history and architectural intent. Its “current,” “next three actions,” blockers and ordering are dated snapshots, not an active queue. [PIPELINE.md](PIPELINE.md) retains historical slice specifications; [HANDOVER.md](HANDOVER.md) retains subsystem reference.

Field evidence gathered by an external agent driving a live build over CDP — including a measured
CDP-exposure incident — is in [`FIELD-NOTES.md`](FIELD-NOTES.md). This file refers to it rather
than restating it.

## Current browser work — pane focus and equalization

The pane workspace and cursor/header milestones are implemented in separate local previews.
The implemented focus preview adds temporary pane focus, exact arrangement restoration, and one undoable
Equalize Panes action. It keeps live native browser hosts and the existing configured tree;
transient focus is also available as additive read-only app metadata. All 1,448 tests and the final
packaged real-page focus/equalize/cooperation/quit/restart checks pass.
The acceptance checklist and packaged/native evidence are in [`.plan/pane-focus.md`](.plan/pane-focus.md).
An intermittent delay inside final CEF shutdown remains open in both focus modes; the evidence and
next investigation are in [`.plan/cef-shutdown-latency.md`](.plan/cef-shutdown-latency.md).
The locked Mac blocks physical interaction QA.
Layout presets, keyboard resizing, release identity and endurance work remain later slices.

## Daily-driver chrome — suggestions and the error page (2026-11-10)

Two of the three "get out of the browser's way" gaps are closed:

- **Omnibox suggestions** — typing in the address bar ranks the person's *own* open tabs and history
  using the same `BrowserQuickSearch` ranking the ⌘K palette uses (`BaseKit.Omnibox.suggest` →
  `BrowserController.omniboxSuggestions`). Arrow keys move the highlight, Enter commits it, and a tab
  that is already open is switched to instead of duplicated. Incognito offers open tabs but never
  durable history. The dropdown floats under the field rather than resizing the chrome
  (`Sources/Features/OmniboxBar.swift`).
- **Designed error page** — a failed load replaces the engine's raw display with a readable surface:
  headline, address, a secondary engine code, Try Again, and Go Back where history exists
  (`Sources/Features/ErrorPageView.swift`, copy/classification in `BaseKit.LoadFailureCopy`).

- **Bookmarks** — a first-class store (`BaseKit.Bookmark`/`BookmarkStore`, `bookmarks.json`) distinct
  from the Favourites tier, saved with ⌘D or the address-bar star, listed in a searchable **Bookmarks**
  panel (`BookmarksView`), and ranked alongside tabs and history in both the omnibox and the palette
  (`BrowserController.suggestionCandidates`). A saved link survives the tab navigating away.

Tests: `OmniboxTests.testSuggest*`, `OmniboxSuggestionTests`, `LoadFailureCopyTests`,
`BookmarkStoreTests`, `BookmarkControllerTests`.
With the trio closed, the next open work is the agent `list_bookmarks`/`add_bookmark` tools and then
signing A1 (blocked on the certificate + notary profile).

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
                        └───────────────────────────────────────────────────┴──► M6 Differentiators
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
- `SidebarItem` as an **enum** from day one (`tab | easel | document | sharedObject`) — modeling
  an item as a union from the start avoids rewriting the sidebar later.
- `Space`, `Window` (`normal | incognito | little`), `Profile`, `Tab`; three sidebar tiers
  (`topApp | pinned | unpinned`).
- Stable opaque IDs: `ws_`, `sp_`, `tb_`, `pf_` — the addressing scheme `AGENT-SURFACE.md` §3
  needs, decided now rather than after the MCP tools exist.
- `Storable*` persistence with a schema version and a migration entry point; assume migrations
  will be needed.
- Undo as a core subsystem, not a per-view hack.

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
- A command inventory covering what a browser's command surface actually contains.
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

  **Two window-loss mechanisms, both measured — and neither was the original report.** The report that
  started this ("it keeps closing") turned out to be a misattributed keystroke: the person had tabbed to
  another application, so the ⌘W they pressed went to *that* window. Normal macOS behaviour, and worth
  recording precisely because it is the kind of report that sends an investigation somewhere wrong. What
  the investigation then found, by measurement rather than inference, is two real faults:

  1. **⌃⌘F (`cmd.toggleFullScreen`) destroys the window and it never comes back.** Sampled per second:
     `count of windows` goes `1 → 2 → 0`, and `CGWindowList` — independent of the accessibility tree, so
     this is not an a11y artefact — reports *no windows owned by the pid*, while `NSRunningApplication`
     says `hidden=false, active=true, activationPolicy=regular`. A live app that cannot be seen, and
     unrecoverable by relaunching because ⌘N is unimplemented. Worse, macOS *saves* that state
     (`~/Library/Saved Application State/…savedState`, timestamped to the second of the test), so every
     later launch restores a windowless app. Recovery: delete that directory.

     **Fixed — by removing the capability rather than guarding the keystroke.** There are two menu routes
     into full screen on this window and we own only one of them: our `File > Enter Full Screen`, and
     SwiftUI's own View-menu item, which we cannot edit. So the fix has two halves, and neither is enough
     alone. Our command is `unimplemented` and — following the `cmd.closeWindow` precedent — **no longer
     claims ⌃⌘F**, because a command that cannot honour its shortcut must not advertise one (the
     shortcut-bearing-unimplemented set is asserted by name in `CommandRegistryTests`, and it caught the
     first attempt at this, which had left a dead key behind). Then `FullScreenGuard` (`Sources/UI/`)
     takes the *capability* off the window: `collectionBehavior` loses `.fullScreenPrimary` and gains
     `.fullScreenNone`. AppKit validates full-screen menu items against exactly that property, so both
     routes close at once — including the one we do not own, and including whatever anybody adds next.

     Measured after the change, not inferred: our File item reads `(off)`; SwiftUI's View item is **gone
     from the menu entirely**; six ⌃⌘F presses left `count of windows` at 1 with the geometry unchanged
     (`0,44,1800,1125` throughout); and a clean relaunch restores exactly one window. The door is shut,
     not merely watched.

     **Reopened and fixed at the target, 2026-10-28.** The stopgap was removed when the target became
     deterministic: `WindowAccessor` binds the controller's `hostWindow`, and `toggleFullScreen` never
     reads `NSApp.keyWindow` (a panel or the status item can be key). `FullScreenSmoke` measures the
     round trip: `before/during/after = 1/1/1`, the same window visible, entered and exited.
     `FullScreenGuard` is deleted.
  2. **Closing a tab destroyed the window — root-caused and fixed.** `CefEngineTab.close()` called
     `browser.close(force: true)` → CEF's `close_browser`, which tears down the window hosting its view —
     and that window is **ours**. Localised by instrumenting the dispatch: the model was right every time
     (`panes` 2 → 1, the tab reached the archive, `workspace.windows` stayed 1) while `count of windows`
     went to 0. Isolated by bypassing one call: with `tab.close()` skipped, the window survives. Fixed by
     detaching first — `browser.nativeView?.removeFromSuperview()` — so CEF's teardown has no window to
     reach. Verified over four consecutive closes: `1 window | 3 → 2 → 1 → 1 → 1 panes`, window intact
     throughout. This one is why an earlier session's `close_tab` verification passed a broken build: it
     checked tab counts and never the window count.

  What the first mechanism **eliminates** for the *other* observation: the network-service/GPU crash story
  this entry originally proposed. The log's last write was 49 minutes before that window went, with no
  crash, GPU or network-service lines near it, and a stray `pkill` would have taken the process too rather
  than leaving it active. A *separate, still-unexplained* occurrence was seen once — 35 s with no window,
  then the window returned on its own — so a third mechanism may exist; the two above are the ones that
  reproduce on demand.
- **Clicking into a pane's page now activates that pane — and the gesture for it never worked.**
  `.onTapGesture { controller.activate(pane:) }` was already in the pane view, and it *never fired*:
  each pane hosts a CEF `NSView`, which consumes mouse events, so SwiftUI was never consulted. The
  visible effect was that the sidebar highlight, the omnibox and every keyboard command kept pointing
  at whichever pane had been active before, while the person clicked somewhere else. Fixed by moving the
  decision above AppKit's dispatch — `ActivatePaneOnClick`, a local event monitor that **returns the
  event** so the page still gets the click (the opposite of `EscapeToDismiss`, deliberately). Verified
  with real HID clicks: activates the clicked pane, no-ops on the pane already active, and ignores
  clicks that land in no pane. Four tests in `FeaturesTests` cover the hit test; the monitor itself is
  only verifiable live, which is why the live check above matters.
- **Spaces are a sidebar filter, not an instance — and there is no switcher.** Reported as "spaces are
  not treated as separate instances, it just opens a tab inline", and confirmed by measurement rather
  than by reading: with the window showing two panes (Facebook, `about:blank`), invoking *Next Space*
  changed the sidebar's space name (`Space 2` → `Personal`) while the **panes did not change** — so the
  content stays pointed at the previous space's tabs. The cause is the model as documented: *"a window
  owns spaces; **the window's content area** shows some of them"* — panes live on `Window`, not on
  `Space`, so nothing swaps them when the active space moves. Compounding it, the sidebar's space header
  is a **label** (`activeSpace.title` plus "N spaces"), not a control, and the only interactive space
  affordance is `cmd.newSpace` — whose `newSpace()` **also opens a blank tab**, which is the "opens a tab
  inline" being reported.

  **Fixed — both halves, as one change, and the second half was the non-obvious one.** The panes moved
  from `Window` onto `Space` (**schema v3**): `WorkspaceMigration.migrateV2` takes a v2 file's window-level
  `content`/`activePaneID` and puts them on the space that was active, which is the one the person was
  looking at and the only answer that keeps what was on screen on screen. `Window.panes`/`activePane` are
  now *derived* from the active space, so the content cannot drift from the sidebar. `newSpace()` no
  longer opens a tab and selects the new space instead; `BrowserController.select(space:)` is the switch;
  the sidebar header is a `Menu` listing every space with a checkmark plus *New Space…*; and because a
  space with nothing open is now a legitimate state, the pane area renders an explicit empty state rather
  than a blank rectangle (which also covers a workspace migrated from v1, where panes did not exist).
  Shipping the switcher alone would have been **worse than the label**: it would look like it worked while
  the content refused to follow.

  Verified live, and the readings are the point: *New Space* → the status bar says `empty space` and the
  pane area says "“Space 3” has nothing open" (**no tab opened inline** — the reported symptom); switching
  back to `Personal` → `1 pane | about:blank`; and the switcher's own menu lists `Personal / Space 2 /
  Space 3 / New Space…`, with picking `Personal` from it performing the switch. Four controller-level
  tests drive the same path (`Tests/FeaturesTests/SpaceSwitchingTests.swift`), plus the model-level
  property — *the panes follow the active space* — in `BaseKitTests`.
- **Per-profile isolation: fixed, and verified with the only test that can verify it.** The question
  ("is profile isolation actually in force?") had the answer **no**, and the fix is in: an **Agent**
  profile and space are created at launch, tabs get their **space's** profile (which nothing consulted
  before — a silent gap of its own), the agent's `open_tab` refuses a space belonging to another profile,
  and an agent tab is born in the offscreen host so it can be read and driven. Verified live with the
  same origin in both profiles: neither page could read the other's `localStorage` in either direction,
  the agent's storage left **nothing on disk** (its context is in-memory), the user's profile is
  unchanged, and the `Cannot create profile` line is gone because the impossible persistent path is no
  longer attempted. **Still open, and named in `AGENT-SURFACE.md` §6:** the *tools* are not scoped to the
  agent's profile, so a session given a tab id can still address the user's tabs. That is the next
  boundary slice, and the lookup it needs already exists.
- **The original finding, as measured, for the record.** Reported as a
  question rather than a bug ("is profile isolation actually in force?"), and the answer is **no** —
  measured four ways (CEF's `Cannot create profile` line, an instrumented `makeTab … known=true` showing
  the context *is* attached, a page's storage not surviving a relaunch, and an in-memory context creating
  cleanly). Two causes: **a real bug in our code** — profile ids are minted per launch while the workspace
  persists them, so from the second launch every persisted id names nothing and `makeTab(profile:)` finds
  `nil`, silently falling back to the *global* context (fixed: `BrowserController.alignProfiles`, three
  regression tests, plus one profile instead of two per launch) — and a **CEF-level failure to create a
  persistent profile** that no name avoids, which is what actually leaves the page in the global context.
  The consequence is a **security** one, not a storage one: §6's "dedicated agent profile" does not exist
  in the running app, so an agent's isolation rests on the capability layer alone. Full record, including
  the wrong turn (the rename that looked like a fix and was read before anything had tried), in
  `ARCHITECTURE.md` §1. Next step is a feature: an in-memory context for the agent, verified with **two**
  profiles.
- **One test in the gate is flaky, and a gate that lies is worse than no gate.** `UnixSocketChannelTests`
  `testBindingTheSamePathTwiceReplacesTheStaleSocketFile` failed once in five runs of `./scripts/check.sh`
  this session and passed the next. Timing-based, pre-existing, and recorded rather than dismissed,
  because the failure mode of a flaky gate is that people stop believing it — which costs more than the
  test is worth.
- **A pane's width is per-pane and toggleable — contain (default) or a fixed 1024 / 1280 / 1440 px
  viewport.** Asked for as "contain (default) or full 1280pxw with scrollbar". Three decisions came out of
  it: the mode lives on the **pane** (`ContentPane.widthMode`), because *how wide a page is rendered is
  placement, not content* — the same split that keeps the item owning the address; the fixed width is a
  short preset list rather than one number; and it is reachable from two surfaces, the registry
  (`cmd.cyclePaneWidth`, sat next to the zoom commands in the Page menu so ⌘K finds "width" and "zoom"
  together) and the pane's own rendering. `BrowserRootView` puts the engine view inside a
  **horizontal-only** scroll view at that width — an outer vertical scroll view would fight the page's
  own, so only the axis the fixed width creates moves out.

  Verified by measurement rather than by eye: the page's own `window.innerWidth` is exactly **1024 / 1280 /
  1440**, and returns to the pane's natural width on `contain`. With the window squeezed to 900 px the
  viewport *stays* 1280 — the screenshot shows the text clipped mid-word at the right edge and a
  horizontal scrollbar underneath — which is the case that separates "scrolling" from "squeezing". The
  mode is named in the status bar beside the pane's title, and it survives a relaunch (the v3 file carries
  `"widthMode": "1280"`). It is deliberately **not** an undo entry: a resize on the undo stack would mean
  ⌘Z undid a view change before it undid the thing you actually did.
- **The blank-pane hint is unreachable for the exact state it was written for.** Its own comment says
  *"A brand-new tab renders `about:blank` — … the only state in the app that looks broken while working
  exactly as designed"*, and its condition is `url == nil`. But CEF reports `about:blank` as soon as the
  pane's browser loads, and `engineTab(_:didUpdate:)` writes that straight into the model through
  `setURL` — so a fresh workspace's tab reads `url = about:blank` (**measured**: `workspace.json` after a
  reset), the hint never appears, and the blank page it exists to explain is exactly what you get.
  Found while verifying the spaces change, because a fresh workspace is the easiest way to see it, and
  **left unfixed on purpose**: it is a pre-existing one-line condition
  (`url == nil || url == about:blank`), unrelated to that change, and folding an unrelated UX edit into a
  1,000-line diff makes the diff harder to review — which is the thing this repo's habit of recording
  gaps instead of opportunistically fixing them buys. Needs its own verification: the hint appears on a
  new tab and goes away on the first real navigation.
- **⌘W now closes the active tab. (Resolved — and how it got there is the interesting part.)** A
  `.file` command carrying `cmd.archiveTab`'s implementation holds ⌘W, titled "Close Tab": it archives
  (recoverable with ⌘Z) and refuses on the last pane via `Workspace.canClosePane`. `cmd.closeWindow` —
  which previously held ⌘W while doing nothing — is now in `unimplemented`, so that set finally has **no
  exceptions**. Two wrong turns are recorded rather than deleted, because both were *plausible*: the first
  fix blamed **key precedence** and moved the command's menu placement, which was wrong (measured
  afterwards — plain ⌘W reaches the item wherever it sits; SwiftUI contributes a "Close" with **no** key
  equivalent, and "Close All" is ⌥⌘W); and ⌘W appeared to "close the window" for a while, which was not a
  key problem at all but the `tab.close()` fault recorded above. **A keystroke that did nothing, a
  plausible explanation that fit, and a real bug underneath — separated only by measurement.**
  `cmd.newWindow` is still unimplemented, and it is now the more valuable of the two: it is what would
  make a *lost* window recoverable from inside the app. ⌘M *is* implemented (`miniaturize`); ⌃⌘F is
  implemented again as **Toggle Full Screen**, bound to the controller's own window rather than
  `NSApp.keyWindow`; see the entry above and `FullScreenSmoke`.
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
  panes stop being 1:1 with sidebar tabs — the split already planned for M6.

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

> This section records that milestone, not the current surface. What a client receives today — 68
> tools, a negotiated protocol revision, capability-derived annotations, and a read-only connection
> offered the non-mutating subset — is stated in `AGENT-SURFACE.md` §4, "the catalogue on the wire".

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
- **No page content from any tool.** Deliberate at M4 — distilled DOM is step 6 — so that slice added
  no injection surface. `get_page_text` has since landed (M5b) with `provenance: pageContent`; the
  accessibility tree still does not exist.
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
- **No mutating tool**, and therefore no undo integration. (M5b.)
- **The surface *is* visible now — on tier 2, which is where it matters.** This entry previously read
  "there is no UI indication that a socket is listening". That is still true of **tier 1** and
  deliberate: its boundary is the process and the socket's `0600` permissions, so §7 requires no
  consent and no chrome. The indication §7 *does* require applies where a **port** makes the surface
  reachable by something other than a process the user started, and that landed with M5a: a status-bar
  indicator carrying the port and the live client count, a settings panel that states the condition and
  reveals the token **once**, and a switch that ends every session and revokes the token.
- **AppleScript parity: first slice landed** — read model + `open URL` (sdef, handlers via Sources/Features/AppleScriptBridge.swift, plist keys via scripts/bundle.sh).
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
  A **session-scoped target**, reclaimed when the transport closes, is the designed fix — **built** for
  `open_tab` (attribution at birth, reclaim on disconnect, archived so recoverable); a raw
  `Target.createTarget` still bypasses it, which is the remaining enforcement point.
- **The discovery file's address field was wrong, and is fixed.** An earlier M4 build hard-coded
  `cdpAddress: "[::1]"` while the listener was on IPv4, so a client that followed the file — the
  whole instruction — connected to nothing. It now measures which loopback family answers before
  publishing, and records `cdpPort: 0` when neither does (`LoopbackProbe`, 9 tests). The lesson is
  why it is written down rather than deleted: the *port* had been verified and the *file* had not,
  and the wrong field was the unchecked one (`ARCHITECTURE.md` §1, "As built (M4, read-only)";
  blocker 2 below).
- **A CDP-created target lands in a CEF-owned top-level window, in the foreground — and bypasses the
  offscreen host.** Observed while an external agent captured a dozen pages over CDP: calling
  `Target.createTarget` (the *page-level* surface) produced separate top-level windows rather than
  sidebar tabs, and each came to the front. Three windows were present at once — the user's `crab`
  window plus windows CEF had minted for the agent's targets. The mechanism is CEF's, not a defect in
  the model: a browser created with no `parent_view` gets **its own `NSWindow`** (`CefKit`, "parent_view
  stays nil so CEF creates its own NSWindow"), and `Target.createTarget` defaults `background: false`
  (foreground). It matters because CrabApp's entire focus-safety design lives in
  `BrowserController.ensureBackgroundHost()` — an invisible window (`alphaValue = 0`,
  `ignoresMouseEvents`, `.ignoresCycle`, deliberately never ordered front and *cannot become key*) —
  which only the app's `ensureTab(for:)` path reaches; raw CDP never touches it. This is §1's "two
  surfaces" mismatch in one observation: **creating tabs is a browser-level act performed over the
  page-level surface.** A client-side mitigation exists (`background: true`, or drive tabs that already
  exist), but the product fix is `AGENT-SURFACE.md` §8, "Agent tabs" — agent tabs born in the hidden
  host and reclaimed with the session — not a client convention. Not fixed. Reproduction: call
  `Target.createTarget` against a running build (one CDP connection is enough — no page script
  required) and read `/json/list`; the new target appears with no `SidebarItem` behind it.
- **An agent asked to *read the web* cannot do it on the authorized surface, so it must use CDP.**
  The strongest finding of the second field session, and it is about **ordering** rather than a
  missing feature. Every shipped tool is a read-only browser-model query, so there is **no navigate
  and no read-a-page verb** (distilled DOM is step 6 per §10, and the accessibility tree is step 5).
  An agent given "read these twelve pages" therefore has no authorized way to do it and no way to
  avoid the unauthorized one — the surface `AGENT-SURFACE.md` §7 itself documents as having no grant,
  no capability check and no audit. The blast radius today is small (a read can only talk the agent
  into another read), but it means **the only channel for the product's main task is the one with no
  boundary**: M5a's boundary governs a surface that cannot perform the task it exists for.
  [`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) F2. **Implication for M5b's ordering:** a coarse
  `get_page_text` is not an afterthought to the mutating verbs — until it exists, every real agent task
  runs outside the boundary. It should land *with* the first mutating verb, not after it.
- **`--auto-connect` does not find crab, and the reason is in the client.** `chrome-devtools-mcp` with
  `--auto-connect` fails naming a *Chrome* path (`…/Google/Chrome/DevToolsActivePort`): it resolves the
  Chrome channel's user-data dir, while crab publishes to its own support dir, so the two never meet.
  Pointing the client at crab explicitly (`--browser-url http://127.0.0.1:<cdpPort>`, or bridging the
  discovery file) attaches immediately. Not our bug, but a usability fact worth a client-facing line: a
  client's default assumption is Chrome, not "whatever is publishing a port"
  ([`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) F3; guidance added to `AGENT-SURFACE.md` §7).
- **Puppeteer's `newPage()` fails with a page target *present* — a second, distinct failure.** Not the
  zero-target case above: here `about:blank` exists and the call still returns
  `Failed to create a page for context (id = undefined)`. Same workaround (do not depend on `newPage`),
  different trigger — and worth separating, because the "keep one target alive" idea that was rejected
  for the zero-target case would not have helped here ([`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) F5).
- **A rebuild resets the whole drivable surface, not just the port.** Mid-session relaunch: `pid`
  `65940 → 98256`, `cdpPort` `57896 → 63313`, and **every tab and window the agent had opened was
  gone**. The port re-minting is documented above; this adds that a rebuild also discards what the agent
  was driving, so a long agent run must tolerate "reconnect *and* lose your tabs", not only
  "reconnect" ([`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) F6).
- **A client-side hook was used to make CDP discovery work, and it was a local misdirection.**
  To work around the `--auto-connect` mismatch, the field session replaced
  `~/Library/Application Support/Google/Chrome/DevToolsActivePort` with crab's port, keeping Chrome's
  own file beside it as a backup. The effect: anything resolving *Chrome's* discovery file would attach
  to crab's **unauthenticated** port instead — the same class of failure as §7's "second port nobody
  remembers", reached from the other direction. **Reverted** — Chrome's own file is restored and nothing
  points at crab. Recorded because the workaround a client *needs* is a client the app should be able to
  point at itself, which is F3 ([`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) F7).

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

**Status: the safety half has landed; the mutating half has not. The ordering is the point — see the
note at the end.**

**Landed (M5a) — the boundary first, on the *existing* stdio transport, then the port:**

- **L0 deterministic policy on every tool call**, enforced in the broker rather than in a harness
  (§12.1 — a harness is a *client*, and authorization in a client is bypassed by any other client).
  `PolicyRequest` **has no field capable of holding page content**, so a decision cannot be influenced
  by whatever the agent just read. That is structural, not conventional.
- **L4 audit log**: append-only JSONL, the arguments' **digest** rather than their values, and the
  **transport** on every line, so a call can be attributed to the path it arrived on.
- **MCP streamable HTTP on `127.0.0.1`** — loopback only, on an ephemeral port read back from the
  kernel with `getsockname`, never assumed. Bearer token (256-bit, constant-time comparison, **in
  memory only**: §7 forbids persisting it, and the Keychain is unusable unsigned, so the *shipping*
  credential path is blocked on blocker 1 below). `Host` + `Origin` validation, `Content-Type`
  enforcement, no CORS ever — the four non-negotiables of `AGENT-SURFACE.md` §7.
- **Sessions and controls**: `Mcp-Session-Id`, max 4 concurrent sessions, a per-session rate limit, a
  listening indicator in the status bar carrying the live client count, and a kill switch that ends
  every session and revokes the token. `POST /mcp`, `GET /healthz`, `DELETE /mcp`; `GET /mcp` answered
  `405` in this slice, because SSE was deferred to M5b — **it now opens the event stream** (see the M5b
  entry below).

**Landed since (M5b):** the mutating verbs — `open_tab`, `navigate`, `close_tab`, `move_tab`,
`pin_tab` — **and the read verb**, `get_page_text`, which is the sequencing decision
[`FIELD-NOTES-2.md`](FIELD-NOTES-2.md) F2 argued for.

**Landed: the events/SSE channel — the last piece of M5b, and the act loop is now closed.** `GET /mcp`
opens a server-to-client `text/event-stream` instead of answering `405`, so an agent that opens or
navigates a tab no longer has to *poll* to find out whether the page arrived. §10 step 4 calls this half
"the first useful act loop", and it is the one that makes `navigate` + wait a single instruction.

The three pieces, and what each turned out to be:

1. **The transport — the risk, and it was reconciled rather than removed.** `LoopbackHTTPServer` is
   deliberately "one request per connection" (the strongest form of "no pipelining"), which a stream
   cannot be. The reconciliation keeps that property intact: the connection writes the response head,
   `dup`s its descriptor, closes its own end, and hands the **duplicate** to `HTTPEventStream`. The
   connection still served exactly one request and then went away — the socket simply lives on in a
   second owner that no request handler is responsible for. The stream is bounded three ways (a
   heartbeat, a hard maximum lifetime, and an immediate close on the kill switch or the session's
   `DELETE`), and the other four non-negotiables survive unchanged: loopback only, token required, **no
   CORS header** (asserted *on the stream*, not just on short responses), and no chunked *requests*.
2. **The framing.** One JSON-RPC **notification** per `data:` line —
   `{"jsonrpc":"2.0","method":"notifications/crab/<event>","params":{"provenance":…,"data":{…}}}` — tied
   to the `POST` session it belongs to, so a client with no session is refused exactly as `DELETE` is.
   Ids go out as **strings**, written out by hand in `AgentSurface` rather than encoded from the payload
   types, whose synthesised `Codable` exists for *workspace persistence* and emits `{"rawValue": …}`.
3. **Which notifications — the act loop.** `tab_created`, `tab_closed`, `navigation_started`,
   `navigation_finished`, `load_failed` and `space_changed` ship; `title_changed`, `download_started` and
   `agent_action_completed` still wait for the surfaces that give them meaning. `load_failed` carries
   `blocked` explicitly, for §5's reason: a navigation the *product* refused must not look like a load
   that broke. And **the channel is scoped to the agent's profile** — a change in the user's tabs is not
   published to an agent that may not read them, because an event stream would otherwise be the hole in
   exactly the boundary SR-1/SR-2/SR-7 closed.

   *(All three have since landed: `agent_action_completed` with the acting verbs, and `title_changed` and
   `download_started` with the surfaces that give them meaning — so §5's vocabulary is now complete.)*

**Deliberately not in this slice:** `navigation_started` is emitted from *our* navigation intent
(`navigate`), so a navigation a **page** starts reports its `navigation_finished` but not its start —
the honest boundary of what that hook knows. And the blocking helpers (`wait_for_navigation`, …) are a
convenience *over* the stream, not a substitute for it, so they wait for a caller who wants them.

**Exit criteria:** a security review signs off that the four non-negotiables hold; a hostile page
cannot reach the listener (DNS-rebinding and CSRF tests both fail closed). The refusals themselves are
**verified against the running app over a real socket**, not argued from the code — a foreign `Host`
(421), a missing and a wrong token (401), a hostile `Origin` (403), a form content-type (415), and no
`Access-Control-*` header on any response.

**A review has now been done, and it is in [`SECURITY-REVIEW.md`](SECURITY-REVIEW.md).** The transport
held under it; the *boundary it carries* did not, and the review is the reason that is now a fact
rather than a suspicion. Two High findings: **SR-1**, the broker bound the session grant to the
**user's** profile, inverting L0's per-profile rule — the engine is correct, the wiring is not, and the
engine's own tests could not see it because they build the grant themselves; and **SR-2**,
`act:tabs(own)`'s `(own)` was not enforced, which §6 had recorded in prose. Doing SR-2's fix without
SR-1 would have left the user's profile as the *only* one the policy permits, so the two were one
change.

**Both are now fixed, in that one change.** The grant is bound to the agent's profile; the target
profile is resolved from the model for any call naming a `tab_id`/`space_id` (so rule 3 actually runs);
the acting verbs and the page read refuse a tab outside the agent's own space; and `list_tabs`
defaults to the agent's profile. The regression tests are
`Tests/FeaturesTests/AgentScopeTests.swift` (which began as three `withKnownIssue` cases and went red —
as designed — the moment the boundary landed) and `Tests/AgentSurfaceTests/AgentScopeWiringTests.swift`
(which asserts the broker's *inputs*, the thing the engine's own tests could not see).

**A follow-up pass closed the rest of the review's findings, and one it did not set out to find.** An
idle-session TTL (**SR-3**) so a crashed client's slot comes back; page-authored titles no longer
projected from a window or space outside the session's profile (**SR-7**, `list_windows` and
`get_active_context`); and a tier-1 socket-path race (**SR-8**) where a stopped listener could `unlink`
a *newer* listener's socket — found by chasing a flaky gate instead of re-running it. **SR-4** (the
page-read relay matching by nonce alone) was the one left open then, with its reason: its fix looked like
it belonged inside `CefEngine`, which has no test target, and it is not exploitable as written. It has
since been fixed — the matching moved above the CEF boundary into `EngineBridge`, where a test target
reaches it, and it now takes the delivering tab as a second factor.

This review was written by an **AI agent**, not the author — a genuinely different pair of eyes, and
not the same as the human review the criterion means. **A human review is still owed**; this narrows
what it has to look at, it does not replace it.

**Depends on:** M4. **Never do this after the mutating tools exist** — upheld: the boundary landed
before the first mutating tool exists, which is the whole reason the work was split 3a/3b.

---

## M6 — Differentiators

**Completed: pane workspace (2026-10-26).** Move and swap live panes by dragging within a space/window,
drop tabs beside a page to create a split, and orient each split group independently. One large
pane on the left with two stacked on the right is verified against real Chromium. Destination
previews, menu alternatives, constrained resizing, undo/redo and restart restoration preserve live
page state. The local preview is `dist/CrabScape-Panes.app`; 1,411 tests, packaged probes and actual
native gestures pass. Execution and evidence: [`.plan/pane-workspace.md`](.plan/pane-workspace.md).

Split view · **Space theming** (`SpaceStyleEditor`/`WindowThemeUI` — spaces themselves, with their own
tabs and panes and a switcher, landed early with schema v3, above) · Little quick-peek window · Library
(Easels/Notes/Documents) · Import from another browser · accessibility-tree addressing +
`click`/`type_text` · distilled DOM · Boosts · Command Bar ranking · shortcuts education.

**Planned: video fullscreen with two selectable scopes.**

- **Fill pane/tab:** expand the video to fill its current pane (or the tab's content area
  when unsplit), keeping neighbouring panes and browser navigation usable.
- **Fill screen:** expand the video to the entire screen, hiding browser chrome and other
  panes for immersive playback.
- Make both choices discoverable from video/fullscreen controls, and allow switching between
  them during playback. Note that video fullscreen is a *separate* thing from whole-window
  fullscreen. Whole-window full screen works again (⌃⌘F, bound to the controller's own window), but
  video fullscreen remains a web-content concern and does not depend on it.
- **Acceptance:** verify both scopes in a single tab and in split view; switching scopes and
  exiting with Escape or an exit control preserves playback position, the prior pane layout,
  and the window's previous fullscreen state.

**Planned: Picture-in-Picture for any tab and any content.**

- Float any live tab — video, a webpage, or an interactive web app — in a movable, resizable,
  always-on-top window. Keep the content interactive and running while using other tabs or apps.
- Keep it above other windows and apps across desktop Spaces, including fullscreen apps, even
  when Crab is in the background or its main window is minimised.
- Preserve the same live tab, session, page state, and playback position when entering PiP or
  returning to the browser. Closing the floating view returns the tab without closing or reloading it.
- **Acceptance:** verify video and non-video tabs, interaction and resizing, switching tabs/apps
  and Spaces, floating over fullscreen apps, and returning to the prior tab/pane layout without
  losing state.

Three areas drive M6: command-bar ranking, the Boost execution contract, and space-theme colour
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

- **Visual verification is solved, and it should stop being a caveat.** Every milestone has carried
  some version of "`screencapture` will not composite the window on this machine, so verify through
  the a11y tree or the JSON on disk". That is no longer necessary: `spike/tools/cdp-drive.mjs` already
  captures the rendered page with `Page.captureScreenshot`, dependency-free, and the renderer hands
  out its own pixels — so the macOS compositing problem simply does not apply. Verified against a
  running build: a real page was navigated, distilled (`title`/`lang`/headings/text/links), its AX
  tree depth-limited to 38 nodes with 18 clickable handles, and the screenshot read back **as an
  image**. Use it instead of inferring a UI state from a tree. Two limits worth knowing: it captures
  the *page* viewport, not crab's own chrome (sidebar/omnibox/status bar still need the a11y tree),
  and it needs CDP on, so it is a development and verification tool rather than a shipped feature.
- **A synthesized click is not a click, and believing otherwise cost a false negative.**
  `System Events`' `click at {x,y}` performs an **accessibility press** — it hit-tests the element at
  that point and invokes its action. It does **not** generate a mouse event, so
  `NSEvent.addLocalMonitorForEvents` never sees it, and a working click handler looked broken. Posting
  a real HID event does (`CGEventCreateMouseEvent` + `CGEventPost(kCGHIDEventTap, …)` — the helper is
  `real-click.sh` in the session scratch dir). The general rule worth keeping: **when the thing under
  test is an event handler, the harness has to produce the event, not an equivalent-looking side
  effect.** The false negative was indistinguishable from a real failure until the monitor was
  instrumented and reported that it had never fired at all.
- **CEF update cadence.** We own engine security patches now — the cost we accepted in
  `ARCHITECTURE.md` §1. Define a rebase cadence and a way to see how far behind `CEF_VERSION` we
  are. This is a standing obligation, not a task.
- **Design system.** Semantic tokens (own values), SF Symbols throughout.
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

1. **Signing — and the bundle identifier before it.** Decided: pick a real reverse-DNS id (the default is
   still the plugin's `com.cefswift.crabapp`) and *then* start the Xcode step, because a lazy id change
   invalidates keychain groups and passkeys. It is on the agent surface's critical path too: the tier-2
   token is in-memory in these builds precisely because the Keychain is unusable unsigned.
2. **Events/SSE — landed, and the first blocking helper with it.** `GET /mcp` now opens the event stream
   and M5b is complete (see the M5 entry above and §5 of the agent contract); `wait_for_navigation` gives
   a **stdio** client the same act loop, since tier 1 had no event channel then. What
   remains on the observation side is `wait_for_selector` / `wait_for_load_state` — which need the
   accessibility tree and a load-state vocabulary §10 step 5 has not built — and the three events that
   need their own surfaces (`title_changed`, `download_started`, `agent_action_completed`).

   *(Since this was written: `wait_for_selector` and `wait_for_load_state` landed with only the two states
   the engine reports, and all three events landed — so the observation side is complete except where it is
   blocked by the kit. Delivery was then revised so a stdio session is subscribed at `initialize`: the
   socket is an event channel too, events are routed per session by profile, and "listening" is the
   connection rather than a recent pull. `wait_for_navigation` remains for waiting inside one call.)*
3. **The security review — done, and it found two High issues; both are now fixed**, along with the
   Medium and both Lows. See [SECURITY-REVIEW.md](SECURITY-REVIEW.md) and the M5 entry above. **A
   *human* review is still owed** — the one performed was by a different agent, not a person — and it
   should start from the register (now with no open findings) and the event channel rather than from scratch.

(Completed since this list was written: M0 EngineBridge, M1 domain + persistence, M2 command registry,
M3 P0 browser, M4 tier-1 agent surface, M5a tier-2 transport + the L0/L4 boundary, M5b the acting verbs
**and the read verb** `get_page_text`.
Also landed since, each verified live: **schema v3** — spaces own their panes, so switching a space swaps
the content rather than only the sidebar; **per-pane width** (contain or 1024/1280/1440 px, with a real
horizontal scrollbar); ⌘W closes the active tab; clicking a pane activates it; and the **fullscreen
window-loss** bug is closed by removing the capability instead of guarding the key.)

## Explicitly not now

WKWebView (revisit only if extensions/CDP drop off — `ARCHITECTURE.md` §1) · remote MCP
transport (deferred by locked decision 3) · Electron/Tauri · a Chromium fork · the full telemetry
stack · LLM features.
